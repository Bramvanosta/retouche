import AppKit
import Observation
import os
import RetoucheCore
import ScreenCaptureKit

/// The last seconds of a window, and what the user did in it, ready to go with its capture.
struct RecordedClip: @unchecked Sendable {
    struct Frame {
        /// Seconds from the capture: negative.
        var at: Double
        var jpeg: Data
        var signature: [UInt8]
    }

    var frames: [Frame]
    var steps: [ReproStep]

    var duration: Double { -(frames.first?.at ?? 0) }
}

/// Keeps the last 30 seconds of the window in front, when the user turned it on in Settings.
///
/// In memory only: nothing is written unless the user saves a remark with its clip. It follows the
/// window in front and forgets the previous one; it never records Retouche or a password manager.
@MainActor
@Observable
final class WindowRecorder {
    static let shared = WindowRecorder()

    static let seconds = 30.0
    static let framesPerSecond = 5
    private static let enabledKey = "recordsLastSeconds"
    private static let excluded: Set<String> = [
        "com.1password.1password", "com.agilebits.onepassword7", "com.apple.Passwords", "com.apple.keychainaccess",
        "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal", "org.keepassxc.keepassxc",
    ]
    private static let logger = Logger(subsystem: "Retouche", category: "recording")

    private(set) var isEnabled = UserDefaults.standard.bool(forKey: enabledKey)
    private(set) var problem: String?

    @ObservationIgnored private var recording: Recording?
    @ObservationIgnored private var starting = false
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var monitor: Any?

    /// A window being recorded.
    private final class Recording {
        let window: WindowInfo
        let stream: SCStream
        let frames: FrameBuffer
        var bounds: WindowBounds
        var log = StepLog()

        init(window: WindowInfo, stream: SCStream, frames: FrameBuffer) {
            self.window = window
            self.stream = stream
            self.frames = frames
            bounds = window.bounds
        }
    }

    func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
        enabled ? start() : stop()
    }

    /// Starts when the user turned it on. Without the Screen Recording permission, waits for it.
    func start() {
        guard isEnabled, timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow() }
        }
        // Mouse events need no permission; the keyboard's come only with Accessibility.
        monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]
        ) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        follow()
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        forget()
        problem = nil
    }

    private func forget() {
        guard let recording else { return }
        self.recording = nil
        Task { try? await recording.stream.stopCapture() }
    }

    /// The clip of this window up to now, when it is the one recorded.
    func clip(ofWindow id: CGWindowID, before date: Date) -> RecordedClip? {
        guard let recording, recording.window.id == id else { return nil }
        let now = date.timeIntervalSinceReferenceDate
        let frames = recording.frames.frames(before: now, within: Self.seconds)
        guard frames.count > 1 else { return nil }
        return RecordedClip(frames: frames, steps: recording.log.steps(before: now, within: Self.seconds))
    }

    // MARK: - Following the window in front

    private func follow() {
        guard ScreenRecordingPermission.isGranted, !starting else { return }
        let app = NSWorkspace.shared.frontmostApplication
        // Retouche in front: the user is writing a remark. The window recorded before stays.
        guard let app, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        if let bundleId = app.bundleIdentifier, Self.excluded.contains(bundleId) {
            forget()
            return
        }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        guard let window = try? WindowPicker.pick(
            from: list.compactMap(WindowInfo.init(dictionary:)),
            frontmostPID: app.processIdentifier, ownPID: ProcessInfo.processInfo.processIdentifier
        ) else { return }
        if let recording, recording.window.id == window.id {
            recording.bounds = window.bounds
            let start = Date.timeIntervalSinceReferenceDate - Self.seconds
            recording.log.drop(before: start)
            recording.frames.drop(before: start)
            let size = recording.window.bounds
            guard size.width != window.bounds.width || size.height != window.bounds.height else { return }
            // Resized: frames of another shape would be squeezed. Start again.
        }
        forget()
        record(window)
    }

    private func record(_ window: WindowInfo) {
        starting = true
        Task {
            defer { starting = false }
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let target = content.windows.first(where: { $0.windowID == window.id }) else { return }
                let configuration = SCStreamConfiguration()
                // Points, not pixels: readable, and light enough to keep.
                let factor = min(1, 1600 / max(window.bounds.width, window.bounds.height, 1))
                configuration.width = max(2, Int(window.bounds.width * factor) / 2 * 2)
                configuration.height = max(2, Int(window.bounds.height * factor) / 2 * 2)
                configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(Self.framesPerSecond))
                configuration.showsCursor = true
                configuration.ignoreShadowsSingleWindow = true
                configuration.queueDepth = 3
                let frames = FrameBuffer()
                let stream = SCStream(
                    filter: SCContentFilter(desktopIndependentWindow: target), configuration: configuration, delegate: nil
                )
                try stream.addStreamOutput(frames, type: .screen, sampleHandlerQueue: frames.queue)
                try await stream.startCapture()
                guard isEnabled else {
                    try? await stream.stopCapture()
                    return
                }
                recording = Recording(window: window, stream: stream, frames: frames)
                problem = nil
            } catch {
                Self.logger.error("Recording failed: \(error, privacy: .public)")
                problem = error.localizedDescription
            }
        }
    }

    #if DEBUG
    /// Records one window of this app, for `RETOUCHE_DEMO_RECORD`.
    func recordForDemo(_ window: WindowInfo) {
        isEnabled = true
        record(window)
    }
    #endif

    // MARK: - What the user does

    private func handle(_ event: NSEvent) {
        guard let recording,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == recording.window.ownerPID else { return }
        // The event's clock counts from the start of the Mac.
        let age = ProcessInfo.processInfo.systemUptime - event.timestamp
        let time = Date.timeIntervalSinceReferenceDate - age
        switch event.type {
        case .keyDown:
            var modifiers: StepLog.Modifiers = []
            if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
            if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
            if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
            if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
            // The shortcut that captures is not a step.
            if let shortcut = KeyboardShortcutMatcher.newRemark, shortcut.matches(event) { return }
            recording.log.key(
                code: event.keyCode, characters: event.charactersIgnoringModifiers, modifiers: modifiers, at: time
            )
        case .scrollWheel:
            guard position(in: recording) != nil else { return }
            recording.log.scroll(at: time)
        case .leftMouseDown, .rightMouseDown:
            guard let (point, x, y) = position(in: recording) else { return }
            let kind: ReproStep.Kind = event.type == .rightMouseDown ? .rightClick : event.clickCount == 2 ? .doubleClick : .click
            // Asked now: a moment later, the click may have changed the window.
            let element = AccessibilityReader.element(at: point, pid: recording.window.ownerPID)
            recording.log.click(kind, at: time, x: x, y: y, label: element?.label, role: element?.role)
        default:
            break
        }
    }

    /// The mouse, on screen from the top-left corner, and in the window between 0 and 1.
    private func position(in recording: Recording) -> (point: CGPoint, x: Double, y: Double)? {
        guard let main = NSScreen.screens.first else { return nil }
        let mouse = NSEvent.mouseLocation
        let point = CGPoint(x: mouse.x, y: main.frame.maxY - mouse.y)
        let bounds = recording.bounds
        let x = (point.x - bounds.x) / bounds.width, y = (point.y - bounds.y) / bounds.height
        guard (0...1).contains(x), (0...1).contains(y) else { return nil }
        return (point, x, y)
    }
}

/// The frames of a window, encoded as they come, the last seconds only.
private final class FrameBuffer: NSObject, SCStreamOutput, @unchecked Sendable {
    private struct Stored {
        var time: Double
        var jpeg: Data
        var signature: [UInt8]
    }

    let queue = DispatchQueue(label: "Retouche.WindowRecorder", qos: .utility)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let stored = OSAllocatedUnfairLock(initialState: [Stored]())

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        // The stream sends a frame when the window changes; the others hold no image.
        guard type == .screen, let pixels = buffer.imageBuffer,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue
        else { return }
        let image = CIImage(cvPixelBuffer: pixels)
        guard let frame = context.createCGImage(image, from: image.extent),
              let jpeg = Self.jpeg(frame) else { return }
        let new = Stored(time: Date.timeIntervalSinceReferenceDate, jpeg: jpeg, signature: Storyboard.signature(of: frame))
        stored.withLock { $0.append(new) }
    }

    /// Keeps the last frame before `time`: it is what the window still showed at that time.
    func drop(before time: Double) {
        stored.withLock { frames in
            guard let index = frames.lastIndex(where: { $0.time <= time }), index > 0 else { return }
            frames.removeFirst(index)
        }
    }

    func frames(before time: Double, within seconds: Double) -> [RecordedClip.Frame] {
        let frames = stored.withLock { $0 }.filter { $0.time <= time }
        let start = time - seconds
        let first = frames.lastIndex { $0.time <= start } ?? 0
        return frames[min(first, frames.count)...].map {
            RecordedClip.Frame(at: max($0.time, start) - time, jpeg: $0.jpeg, signature: $0.signature)
        }
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
