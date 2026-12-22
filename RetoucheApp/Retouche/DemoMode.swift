#if DEBUG
import AppKit
import ImageIO
import RetoucheCore
import SwiftUI

/// Debug builds only: opens the editor on an image file instead of a capture, or the review window,
/// to look at them without Screen Recording. Set `RETOUCHE_DEMO_CAPTURE` to an image file (`RETOUCHE_DEMO_NO_CONTEXT=1`: as New Remark from Image opens it), and optionally
/// `RETOUCHE_DEMO_SHAPES` to a JSON array of shapes (`[{"type":"pin","x":0.5,"y":0.5}]`) and
/// `RETOUCHE_DEMO_OFFSCREEN=1` to keep the window off the screens and the app in the background.
/// `RETOUCHE_DEMO_HIDDEN` takes the areas to hide, as `RETOUCHE_DEMO_SHAPES`.
/// `RETOUCHE_DEMO_ATTACH=MA-1` opens it as if the review window showed that remark.
/// `RETOUCHE_DEMO_MENU=1` prints the menu bar menu as it opens.
/// Use it with `RETOUCHE_HOME`, so it does not touch your data.
@MainActor
enum DemoMode {
    /// `RETOUCHE_DEMO_REVIEW=MA-1` opens the review window on that remark, off the screens, in the background.
    static func showReviewIfRequested(_ model: ReviewModel) {
        // `RETOUCHE_DEMO_REVIEW=checklist` opens the latest checklist.
        guard let id = ProcessInfo.processInfo.environment["RETOUCHE_DEMO_REVIEW"] else { return }
        let window = WindowPresenter.makeWindow(title: "Review", resizable: true, toolbar: true, content: ReviewView(model: model))
        let height = ProcessInfo.processInfo.environment["RETOUCHE_DEMO_HEIGHT"].flatMap(Double.init) ?? 820
        let width = ProcessInfo.processInfo.environment["RETOUCHE_DEMO_WIDTH"].flatMap(Double.init) ?? 1280
        window.setContentSize(NSSize(width: width, height: height))
        window.setFrameOrigin(NSPoint(x: -20000, y: 0))
        window.orderFrontRegardless()
        if id == "checklist", let checklist = try? SharedStore.open().checklists().first {
            model.reveal(checklist: checklist.id)
        } else {
            model.reveal(id)
        }
        // `RETOUCHE_DEMO_AFTER=<png>`: as if the window had been captured again.
        if let path = ProcessInfo.processInfo.environment["RETOUCHE_DEMO_AFTER"],
           let after = try? ImageImport.pending(from: URL(fileURLWithPath: path)) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { model.show(after: after, for: id) }
        }
        demoWindow = window
        print("Demo window \(window.windowNumber)")
    }

    /// `RETOUCHE_DEMO_SETTINGS=1` opens the settings, off the screens, in the background;
    /// `RETOUCHE_DEMO_SETTINGS_TAB=1` on the Projects pane.
    static func showSettingsIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["RETOUCHE_DEMO_SETTINGS"] == "1" else { return }
        let window = SettingsWindow.make()
        if let tab = environment["RETOUCHE_DEMO_SETTINGS_TAB"].flatMap(Int.init) {
            (window.contentViewController as? NSTabViewController)?.selectedTabViewItemIndex = tab
        }
        window.setFrameOrigin(NSPoint(x: -20000, y: 0))
        window.orderFrontRegardless()
        demoWindow = window
        print("Demo window \(window.windowNumber)")
    }

    /// `RETOUCHE_DEMO_CLIP=a.png,b.png`: a clip that shows these images, 4 seconds each, with a few steps.
    /// `RETOUCHE_DEMO_CLIP_OUT=<folder>` writes there the files a remark would get.
    private static func clip(_ environment: [String: String]) -> RecordedClip? {
        guard let paths = environment["RETOUCHE_DEMO_CLIP"]?.split(separator: ",") else { return nil }
        var frames: [RecordedClip.Frame] = []
        for (index, path) in paths.enumerated() {
            guard let image = try? ImageImport.pending(from: URL(fileURLWithPath: String(path))).image,
                  let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [:]) else { continue }
            let start = Double(index - paths.count) * 4
            frames += [0.0, 0.2, 2].map { .init(at: start + $0, jpeg: jpeg, signature: Storyboard.signature(of: image)) }
        }
        let clip = RecordedClip(frames: frames, steps: [
            ReproStep(kind: .click, at: -7.2, x: 0.8, y: 0.1, label: "New invoice", role: "button"),
            ReproStep(kind: .type, at: -5), ReproStep(kind: .press, at: -1.4, key: "⌘S"),
        ])
        if let folder = environment["RETOUCHE_DEMO_CLIP_OUT"] {
            Task {
                do {
                    for (path, data) in try await ClipWriter.files(for: clip, captureId: "demo") {
                        try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent((path as NSString).lastPathComponent))
                    }
                    print("Demo clip written")
                } catch {
                    print("Demo clip: \(error)")
                }
            }
        }
        return clip
    }

    /// `RETOUCHE_DEMO_PERMISSIONS=1` prints what macOS lets this build do.
    static func showPermissionsIfRequested() {
        guard ProcessInfo.processInfo.environment["RETOUCHE_DEMO_PERMISSIONS"] == "1" else { return }
        print("Screen Recording \(ScreenRecordingPermission.isGranted), Accessibility \(AccessibilityReader.isAllowed)")
    }

    /// `RETOUCHE_DEMO_RECORD=<folder>` records a small window with a counter for a few seconds, and
    /// writes its clip there: the recorder, without recording anything of the user's.
    static func recordIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["RETOUCHE_DEMO_RECORD"] else { return }
        let window = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 240, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Retouche test"
        let label = NSTextField(labelWithString: "0")
        label.font = .systemFont(ofSize: 60)
        label.frame = NSRect(x: 20, y: 20, width: 200, height: 80)
        window.contentView?.addSubview(label)
        window.orderFrontRegardless()
        demoWindow = window
        Task {
            WindowRecorder.shared.recordForDemo(WindowInfo(
                id: UInt32(window.windowNumber), ownerPID: ProcessInfo.processInfo.processIdentifier,
                bounds: WindowBounds(x: 0, y: 0, width: window.frame.width, height: window.frame.height)
            ))
            for count in 1...6 {
                try? await Task.sleep(for: .seconds(1))
                label.stringValue = "\(count)"
            }
            try? await Task.sleep(for: .seconds(1))
            guard let clip = WindowRecorder.shared.clip(ofWindow: CGWindowID(window.windowNumber), before: Date()) else {
                print("Recorder: no clip. \(WindowRecorder.shared.problem ?? "")")
                return
            }
            print("Recorder: \(clip.frames.count) frames, \(clip.duration) s, \(clip.frames.map(\.jpeg.count).reduce(0, +) / 1000) kB")
            do {
                for (path, data) in try await ClipWriter.files(for: clip, captureId: "demo") {
                    try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent((path as NSString).lastPathComponent))
                }
                print("Recorder: written")
            } catch {
                print("Recorder: \(error)")
            }
            window.close()
        }
    }

    /// `RETOUCHE_DEMO_PAGE=<url>` waits for a browser with the extension to have this page in front,
    /// then prints what it tells. With `RETOUCHE_DEMO_BROWSER=<bundle ID>`, that browser only; Firefox
    /// takes the window's title in place of the address.
    static func askPageIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        guard let page = environment["RETOUCHE_DEMO_PAGE"] else { return }
        let bundleId = environment["RETOUCHE_DEMO_BROWSER"]
        let byTitle = bundleId.flatMap(BrowserKind.init(bundleId:)) == .firefox
        Task {
            for _ in 0..<30 {
                try? await Task.sleep(for: .seconds(1))
                guard let page = await BrowserBridge.shared.snapshot(
                    bundleId: bundleId, url: byTitle ? nil : page, windowTitle: byTitle ? page : nil
                ) else { continue }
                print("Page: \(page.url), \(page.elements.count) elements, \(page.errors.count) errors, ratio \(page.devicePixelRatio), outer \(page.outerWidth)×\(page.outerHeight), inner \(page.innerWidth)×\(page.innerHeight), offset \(page.offsetX ?? -1), \(page.offsetY ?? -1)")
                for element in page.elements.suffix(6) { print("  \(element.element)") }
                for error in page.errors { print("  \(error)") }
                return
            }
            print("Page: no answer")
        }
    }

    /// `RETOUCHE_DEMO_DEVICES=1` opens the devices window, off the screens, in the background.
    static func showDevicesIfRequested() {
        guard ProcessInfo.processInfo.environment["RETOUCHE_DEMO_DEVICES"] == "1" else { return }
        let window = WindowPresenter.makeWindow(title: "New Remark from Device", resizable: false, toolbar: false, content: DevicesView { _ in })
        window.setFrameOrigin(NSPoint(x: -20000, y: 0))
        window.orderFrontRegardless()
        demoWindow = window
        print("Demo window \(window.windowNumber)")
    }

    private static var demoWindow: NSWindow?

    /// `RETOUCHE_DEMO_EXPORT=1` opens the export window, `RETOUCHE_DEMO_IMPORT=<archive>` the import
    /// window on that archive, off the screens, in the background.
    static func showArchiveIfRequested() {
        let environment = ProcessInfo.processInfo.environment
        if environment["RETOUCHE_DEMO_EXPORT"] == "1" {
            ArchiveWindows.showExport()
        } else if let path = environment["RETOUCHE_DEMO_IMPORT"] {
            ArchiveWindows.showImport(URL(fileURLWithPath: path))
        } else {
            return
        }
        guard let window = NSApp.windows.last(where: { $0.isVisible }) else { return }
        window.setFrameOrigin(NSPoint(x: -20000, y: 0))
        print("Demo window \(window.windowNumber)")
    }

    static func showIfRequested(in editor: EditorWindowController) {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["RETOUCHE_DEMO_CAPTURE"],
              var pending = try? ImageImport.pending(from: URL(fileURLWithPath: path))
        else { return }
        func shapes(_ name: String) -> [RetoucheCore.Shape] {
            environment[name]
                .flatMap { try? JSONDecoder().decode([RetoucheCore.Shape].self, from: Data($0.utf8)) } ?? []
        }
        if environment["RETOUCHE_DEMO_NO_CONTEXT"] != "1" {
            pending = PendingCapture(
                id: pending.id, image: pending.image, pngData: pending.pngData,
                context: CaptureContext(appName: "Safari", bundleId: "com.apple.Safari",
                                        windowTitle: "Demo", url: "http://localhost:3000/demo"),
                pointSize: pending.pointSize, scale: pending.scale, sourcePID: nil, startedAt: .now
            )
        }
        let offscreen = environment["RETOUCHE_DEMO_OFFSCREEN"] == "1"
        pending.clip = clip(environment)
        do {
            let store = try SharedStore.open()
            // `RETOUCHE_DEMO_SUGGEST=MA-1`: as if the review window showed that remark.
            // `RETOUCHE_DEMO_ATTACH=MA-1`: and the user chose to add the capture to it.
            let target = try environment["RETOUCHE_DEMO_ATTACH"].map { try store.detail(of: $0).item }
            let suggested = try target ?? environment["RETOUCHE_DEMO_SUGGEST"].map { try store.detail(of: $0).item }
            let model = editor.show(
                pending, store: store, shapes: shapes("RETOUCHE_DEMO_SHAPES"), hidden: shapes("RETOUCHE_DEMO_HIDDEN"),
                suggested: suggested, activate: !offscreen
            )
            if let target {
                model.projectId = target.remark.projectId
                model.destination = .existingRemark
            }
            if offscreen, let window = editor.window {
                window.setFrameOrigin(NSPoint(x: -20000, y: 0))
                print("Demo window \(window.windowNumber)")
            }
        } catch {
            print("Demo: \(error)")
        }
    }
}
#endif
