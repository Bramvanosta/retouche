import AppKit
import SwiftUI

/// Shows the app's SwiftUI views in ordinary windows, one per ID, and brings them to the front.
///
/// A menu bar app is never active on its own: each window activates the app when it opens.
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    static let shared = WindowPresenter()

    private var windows: [String: NSWindow] = [:]

    func show<Content: View>(id: String, title: String, resizable: Bool = false, @ViewBuilder content: () -> Content) {
        if let window = windows[id] {
            bringToFront(window)
            return
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: content()))
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        if resizable { window.styleMask.insert(.resizable) }
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.center()
        windows[id] = window
        bringToFront(window)
    }

    func close(id: String) {
        windows[id]?.close()
    }

    func isShown(id: String) -> Bool {
        windows[id] != nil
    }

    private func bringToFront(_ window: NSWindow) {
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let id = window.identifier?.rawValue else { return }
        windows[id] = nil
    }
}
