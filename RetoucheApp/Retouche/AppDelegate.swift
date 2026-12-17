import AppKit
import RetoucheCore

/// The menu bar item and its menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "pencil.and.scribble", accessibilityDescription: "Retouche")
        statusItem.menu = makeMenu()
        self.statusItem = statusItem

        if !ScreenRecordingPermission.isGranted {
            showPermission()
        }
    }

    func showPermission() {
        WindowPresenter.shared.show(id: "permission", title: "Retouche") {
            PermissionView { WindowPresenter.shared.close(id: "permission") }
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(menuItem("New Remark", action: #selector(newRemark)))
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

    @objc private func newRemark() {}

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
