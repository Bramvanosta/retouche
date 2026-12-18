#if DEBUG
import AppKit
import ImageIO
import RetoucheCore
import SwiftUI

/// Debug builds only: opens the editor on an image file instead of a capture, or the review window,
/// to look at them without Screen Recording. Set `RETOUCHE_DEMO_CAPTURE` to a PNG file, and optionally
/// `RETOUCHE_DEMO_SHAPES` to a JSON array of shapes (`[{"type":"pin","x":0.5,"y":0.5}]`) and
/// `RETOUCHE_DEMO_OFFSCREEN=1` to keep the window off the screens and the app in the background.
/// Use it with `RETOUCHE_HOME`, so it does not touch your data.
@MainActor
enum DemoMode {
    /// `RETOUCHE_DEMO_REVIEW=MA-1` opens the review window on that remark, off the screens, in the background.
    static func showReviewIfRequested(_ model: ReviewModel) {
        guard let id = ProcessInfo.processInfo.environment["RETOUCHE_DEMO_REVIEW"] else { return }
        let window = NSWindow(contentViewController: NSHostingController(rootView: ReviewView(model: model)))
        window.styleMask = [.titled, .closable, .resizable]
        window.title = "Retouche Review"
        window.setContentSize(NSSize(width: 1280, height: 820))
        window.setFrameOrigin(NSPoint(x: -20000, y: 0))
        window.isReleasedWhenClosed = false
        window.orderFrontRegardless()
        model.reveal(id)
        demoWindow = window
        print("Demo window \(window.windowNumber)")
    }

    private static var demoWindow: NSWindow?

    static func showIfRequested(in editor: EditorWindowController) {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["RETOUCHE_DEMO_CAPTURE"],
              let data = FileManager.default.contents(atPath: path),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return }
        let scale = PNGInfo(data: data)?.scale ?? 1
        let shapes = environment["RETOUCHE_DEMO_SHAPES"]
            .flatMap { try? JSONDecoder().decode([RetoucheCore.Shape].self, from: Data($0.utf8)) } ?? []
        let pending = PendingCapture(
            id: UUID().uuidString.lowercased(),
            image: image,
            pngData: data,
            context: CaptureContext(appName: "Safari", bundleId: "com.apple.Safari",
                                    windowTitle: "Demo", url: "http://localhost:3000/demo"),
            pointSize: CGSize(width: Double(image.width) / scale, height: Double(image.height) / scale),
            scale: scale,
            sourcePID: nil,
            startedAt: .now
        )
        let offscreen = environment["RETOUCHE_DEMO_OFFSCREEN"] == "1"
        do {
            editor.show(pending, store: try SharedStore.open(), shapes: shapes, activate: !offscreen)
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
