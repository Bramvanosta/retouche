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
        window.setContentSize(NSSize(width: 1280, height: height))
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
        do {
            let store = try SharedStore.open()
            // `RETOUCHE_DEMO_ATTACH=MA-1`: as if the review window showed that remark.
            let suggested = try environment["RETOUCHE_DEMO_ATTACH"].map { try store.detail(of: $0).item }
            editor.show(
                pending, store: store, shapes: shapes("RETOUCHE_DEMO_SHAPES"), hidden: shapes("RETOUCHE_DEMO_HIDDEN"),
                suggested: suggested, attach: suggested != nil, activate: !offscreen
            )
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
