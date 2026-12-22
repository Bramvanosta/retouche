import AppKit
import OSLog
import RetoucheCore

/// A capture taken, waiting for its remarks.
struct PendingCapture: @unchecked Sendable {
    let id: String
    let image: CGImage
    let pngData: Data
    let context: CaptureContext
    /// The window's size, in points.
    let pointSize: CGSize
    let scale: Double
    /// The app captured, to give it the focus back when the panel closes. None when the capture was
    /// asked from the review window: it gets the focus back.
    let sourcePID: pid_t?
    /// When the user pressed the shortcut, to measure the time to save.
    let startedAt: ContinuousClock.Instant
    /// The seconds before, when the recorder is on.
    var clip: RecordedClip? = nil
    /// The page, when the browser extension tells it.
    var page: PageSnapshot? = nil
    /// Asked with the review window's + button: a new remark, even while a remark to check is shown.
    var isNewRemark = false
}

/// From the shortcut to a capture: picks the window, captures it and reads its context.
@MainActor
final class CaptureController {
    static let logger = Logger(subsystem: "Retouche", category: "capture")

    /// Called with each capture taken.
    var onCapture: (PendingCapture) -> Void = { _ in }
    /// Called when the permission is missing.
    var onMissingPermission: () -> Void = {}
    /// True while the editor is open: the shortcut then brings it back instead.
    var isBusy: () -> Bool = { false }
    var bringBack: () -> Void = {}

    private var isCapturing = false

    /// Must run as soon as the shortcut is pressed, before Retouche shows anything:
    /// the window to capture is the front window of the app in front at that moment.
    /// With `behindRetouche`, asked from the review window, it is the first one behind Retouche's.
    func start(behindRetouche: Bool = false) {
        let startedAt = ContinuousClock.now
        if isBusy() {
            bringBack()
            return
        }
        guard !isCapturing else { return }
        guard ScreenRecordingPermission.isGranted else {
            onMissingPermission()
            return
        }

        let target: WindowInfo
        let app: NSRunningApplication?
        do {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            let windows = list.compactMap(WindowInfo.init(dictionary:))
            let ownPID = ProcessInfo.processInfo.processIdentifier
            if behindRetouche {
                let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
                target = try WindowPicker.pickBehind(from: windows, pids: Set(apps.map(\.processIdentifier)), ownPID: ownPID)
                app = apps.first { $0.processIdentifier == target.ownerPID }
            } else {
                app = NSWorkspace.shared.frontmostApplication
                target = try WindowPicker.pick(
                    from: windows,
                    frontmostPID: app?.processIdentifier ?? -1,
                    frontmostAppName: app?.localizedName,
                    ownPID: ownPID
                )
            }
        } catch {
            Self.showError(error)
            return
        }

        isCapturing = true
        let clip = WindowRecorder.shared.clip(ofWindow: target.id, before: Date())
        let appName = app?.localizedName ?? target.ownerName
        let bundleId = app?.bundleIdentifier
        Task {
            defer { isCapturing = false }
            do {
                async let url = BrowserURLReader.url(bundleId: bundleId)
                let shot = try await ScreenCapturer.capture(windowID: target.id)
                let address = await url
                let title = shot.title.nonEmpty ?? target.name.nonEmpty
                async let asked = BrowserBridge.shared.snapshot(bundleId: bundleId, url: address, windowTitle: title)
                let png = try AnnotationRenderer.pngData(shot.image, scale: shot.scale)
                let page = await asked
                let context = CaptureContext(
                    appName: appName,
                    bundleId: bundleId,
                    windowTitle: title,
                    // Firefox gives its address through the extension only.
                    url: address ?? page?.url
                )
                Self.logger.notice("Captured \(appName ?? "?", privacy: .public) in \(ContinuousClock.now - startedAt, privacy: .public)")
                onCapture(PendingCapture(
                    id: UUID().uuidString.lowercased(),
                    image: shot.image,
                    pngData: png,
                    context: context,
                    pointSize: shot.pointSize,
                    scale: shot.scale,
                    sourcePID: behindRetouche ? nil : app?.processIdentifier,
                    startedAt: startedAt,
                    clip: clip,
                    page: page,
                    isNewRemark: behindRetouche
                ))
            } catch {
                Self.showError(error)
            }
        }
    }

    static func showError(_ error: Error, title: String = "Retouche could not capture the window") {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = error.localizedDescription
        NSApp.activate()
        alert.runModal()
    }
}

extension Optional where Wrapped == String {
    /// The text, unless it is missing or blank.
    var nonEmpty: String? {
        guard let self, !self.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return self
    }
}
