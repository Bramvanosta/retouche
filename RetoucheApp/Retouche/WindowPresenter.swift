import AppKit
import SwiftUI

/// Shows the app's SwiftUI views in ordinary windows, one per ID, and brings them to the front.
///
/// A menu bar app is never active on its own: each window activates the app when it opens.
@MainActor
final class WindowPresenter: NSObject, NSWindowDelegate {
    static let shared = WindowPresenter()

    private var windows: [String: NSWindow] = [:]

    /// With `toolbar`, the view's toolbar, title and subtitle become the window's (a unified toolbar,
    /// the content under it), as in a document or a library window.
    func show<Content: View>(id: String, title: String, resizable: Bool = false, toolbar: Bool = false,
                             @ViewBuilder content: () -> Content) {
        if let window = windows[id] {
            bringToFront(window)
            return
        }
        present(Self.makeWindow(title: title, resizable: resizable, toolbar: toolbar, content: content()), id: id)
    }

    /// A window made by AppKit, such as the settings and their toolbar tabs.
    func show(id: String, window make: () -> NSWindow) {
        if let window = windows[id] {
            bringToFront(window)
            return
        }
        present(make(), id: id)
    }

    private func present(_ window: NSWindow, id: String) {
        window.delegate = self
        // Left open on another Space, the window comes to the user instead of staying there.
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.center()
        windows[id] = window
        bringToFront(window)
    }

    static func makeWindow<Content: View>(title: String, resizable: Bool, toolbar: Bool, content: Content) -> NSWindow {
        let hosting = NSHostingController(rootView: content)
        if toolbar { hosting.sceneBridgingOptions = [.toolbars, .title] }
        let window = NSWindow(contentViewController: hosting)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable]
        if resizable { window.styleMask.insert(.resizable) }
        if toolbar {
            window.styleMask.insert(.fullSizeContentView)
            window.toolbarStyle = .unified
        }
        window.isReleasedWhenClosed = false
        return window
    }

    func close(id: String) {
        windows[id]?.close()
    }

    func isShown(id: String) -> Bool {
        windows[id] != nil
    }

    private func bringToFront(_ window: NSWindow) {
        // macOS may refuse to activate a menu bar app: its window would then open, or stay, behind the
        // app in front, as if the click had done nothing. Ordering it regardless always shows it.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let id = window.identifier?.rawValue else { return }
        windows[id] = nil
    }
}
