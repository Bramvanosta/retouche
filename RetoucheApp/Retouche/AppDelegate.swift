import AppKit
import KeyboardShortcuts
import RetoucheCore

/// The menu bar item and its menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let capture = CaptureController()
    private let editor = EditorWindowController()
    private let review = ReviewModel()
    private let updater = Updater()
    private var reviewItem: NSMenuItem?
    /// Remarks with a question to answer or a fix to check, next to the menu bar icon.
    private var waitingCount = 0
    private var flashText: String?
    private var waitingTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // A template image: macOS draws it in the menu bar's color, light or dark.
        let image = NSImage(named: "MenuBarIcon")
        image?.accessibilityDescription = "Retouche"
        statusItem.button?.image = image
        statusItem.menu = makeMenu()
        self.statusItem = statusItem

        capture.onMissingPermission = { [weak self] in self?.showPermission() }
        capture.onCapture = { [weak self] pending in self?.showEditor(pending) }
        capture.isBusy = { [editor] in editor.isShown }
        capture.bringBack = { [editor] in editor.bringToFront() }
        editor.onSave = { [weak self] saved in
            self?.flash(saved.remarks.map(\.id).joined(separator: ", "))
        }
        KeyboardShortcuts.onKeyDown(for: .newRemark) { [weak self] in
            self?.capture.start()
        }
        updateWaitingCount()
        waitingTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateWaitingCount() }
        }

        #if DEBUG
        DemoMode.showIfRequested(in: editor)
        DemoMode.showReviewIfRequested(review)
        if ProcessInfo.processInfo.environment["RETOUCHE_DEMO_OFFSCREEN"] == "1" { return }
        #endif
        if !ScreenRecordingPermission.isGranted {
            showPermission()
        }
    }

    private func showEditor(_ pending: PendingCapture) {
        do {
            editor.show(pending, store: try SharedStore.open())
        } catch {
            CaptureController.showError(error)
        }
    }

    /// Shows the new remark's ID next to the menu bar icon for a moment.
    private func flash(_ text: String) {
        flashText = text
        updateButton()
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard self?.flashText == text else { return }
            self?.flashText = nil
            self?.updateButton()
        }
    }

    private func updateWaitingCount() {
        let count = (try? SharedStore.open().waitingCount()) ?? 0
        guard count != waitingCount else { return }
        waitingCount = count
        updateButton()
    }

    private func updateButton() {
        guard let button = statusItem?.button else { return }
        let text = flashText ?? (waitingCount > 0 ? "\(waitingCount)" : nil)
        button.title = text.map { " \($0)" } ?? ""
        button.imagePosition = text == nil ? .imageOnly : .imageLeading
        button.toolTip = waitingCount > 0 ? "\(waitingCount) remarks wait for you" : "Retouche"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        reviewItem?.title = waitingCount > 0 ? "Review (\(waitingCount) waiting)…" : "Review…"
    }

    func showPermission() {
        WindowPresenter.shared.show(id: "permission", title: "Retouche") {
            PermissionView { WindowPresenter.shared.close(id: "permission") }
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        let newRemark = menuItem("New Remark", action: #selector(newRemark))
        newRemark.setShortcut(for: .newRemark)
        menu.addItem(newRemark)
        let reviewItem = menuItem("Review…", action: #selector(openReview), key: "r")
        menu.addItem(reviewItem)
        self.reviewItem = reviewItem
        menu.addItem(.separator())
        menu.addItem(menuItem("Settings…", action: #selector(openSettings), key: ","))
        menu.addItem(updater.menuItem())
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

    @objc private func openReview() {
        WindowPresenter.shared.show(id: "review", title: "Retouche Review", resizable: true) { [review] in
            ReviewView(model: review)
        }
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
