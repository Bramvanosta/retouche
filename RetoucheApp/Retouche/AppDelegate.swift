import AppKit
import KeyboardShortcuts
import RetoucheCore

/// The menu bar item and its menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let capture = CaptureController()
    private let notePanel = NotePanelController()
    /// Opened at the first capture, so a database problem shows when it matters.
    private var store: RetoucheStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pencil.and.scribble", accessibilityDescription: "Retouche")
        statusItem.menu = makeMenu()
        self.statusItem = statusItem

        capture.onMissingPermission = { [weak self] in self?.showPermission() }
        capture.onCapture = { [weak self] pending in self?.showNotePanel(pending) }
        capture.isBusy = { [notePanel] in notePanel.isShown }
        capture.bringBack = { [notePanel] in notePanel.bringToFront() }
        notePanel.onSave = { [weak self] saved in
            self?.flash(saved.remarks.map(\.id).joined(separator: ", "))
        }
        KeyboardShortcuts.onKeyDown(for: .newRemark) { [weak self] in
            self?.capture.start()
        }

        if !ScreenRecordingPermission.isGranted {
            showPermission()
        }
    }

    private func showNotePanel(_ pending: PendingCapture) {
        do {
            if store == nil {
                store = try RetoucheStore.openDefault()
            }
            notePanel.show(pending, store: store!)
        } catch {
            CaptureController.showError(error)
        }
    }

    /// Shows the new remark's ID next to the menu bar icon for a moment.
    private func flash(_ text: String) {
        guard let button = statusItem?.button else { return }
        button.title = " \(text)"
        button.imagePosition = .imageLeading
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak button] in
            button?.title = ""
            button?.imagePosition = .imageOnly
        }
    }

    func showPermission() {
        WindowPresenter.shared.show(id: "permission", title: "Retouche") {
            PermissionView { WindowPresenter.shared.close(id: "permission") }
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        let newRemark = menuItem("New Remark", action: #selector(newRemark))
        newRemark.setShortcut(for: .newRemark)
        menu.addItem(newRemark)
        menu.addItem(.separator())
        menu.addItem(menuItem("Settings…", action: #selector(openSettings), key: ","))
        menu.addItem(menuItem("Open Data Folder", action: #selector(openDataFolder)))
        menu.addItem(.separator())
        menu.addItem(menuItem("Quit Retouche", action: #selector(quit), key: "q"))
        return menu
    }

    private func menuItem(_ title: String, action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    // MARK: - Actions

    @objc private func newRemark() {
        // The menu closes first, so the app in front is the one the user was looking at.
        DispatchQueue.main.async { [capture] in capture.start() }
    }

    @objc private func openSettings() {
        WindowPresenter.shared.show(id: "settings", title: "Retouche Settings") {
            SettingsView()
        }
    }

    @objc private func openDataFolder() {
        let directory = RetoucheStore.defaultDirectory()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(directory)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
