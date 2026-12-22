import AppKit
import KeyboardShortcuts
import RetoucheCore

/// The menu bar item: a click opens the review window, a right-click the menu.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private lazy var menu = makeMenu()
    private let capture = CaptureController()
    private let editor = EditorWindowController()
    private let review = ReviewModel()
    private let updater = Updater()
    /// Remarks with a question to answer or a fix to check, next to the menu bar icon.
    private var waitingCount = 0
    private var flashText: String?
    private var waitingTimer: Timer?
    /// Images chosen with New Remark from Image, opened in the editor one after the other.
    private var imagesToOpen: [(url: URL, isNewRemark: Bool)] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.mainMenu = MainMenu.make(settings: (self, #selector(openSettings)))
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        // A template image: macOS draws it in the menu bar's color, light or dark.
        let image = NSImage(named: "MenuBarIcon")
        image?.accessibilityDescription = "Retouche"
        statusItem.button?.image = image
        statusItem.button?.target = self
        statusItem.button?.action = #selector(clickIcon)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        self.statusItem = statusItem
        updateButton()

        capture.onMissingPermission = { [weak self] in self?.showPermission() }
        capture.onCapture = { [weak self] pending in self?.showEditor(pending) }
        capture.isBusy = { [editor] in editor.isShown }
        capture.bringBack = { [editor] in editor.bringToFront() }
        editor.onSave = { [weak self] saved in
            self?.flash(saved.remarks.map(\.id).joined(separator: ", "))
            if WindowPresenter.shared.isShown(id: "review") { self?.review.linkFailure(to: saved) }
        }
        editor.onClose = { [weak self] in
            DispatchQueue.main.async { self?.openNextImage() }
        }
        KeyboardShortcuts.onKeyDown(for: .newRemark) { [weak self] in
            self?.capture.start()
        }
        if SyncController.isEntitled {
            NSApplication.shared.registerForRemoteNotifications()
            Task { await SyncController.shared.start() }
        }
        WindowRecorder.shared.start()
        Task { await BrowserBridge.shared.start() }
        updateWaitingCount()
        waitingTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateWaitingCount() }
        }

        #if DEBUG
        DemoMode.showIfRequested(in: editor)
        DemoMode.showReviewIfRequested(review)
        DemoMode.showSettingsIfRequested()
        DemoMode.showPermissionsIfRequested()
        DemoMode.recordIfRequested()
        DemoMode.askPageIfRequested()
        DemoMode.showDevicesIfRequested()
        DemoMode.showArchiveIfRequested()
        if ProcessInfo.processInfo.environment["RETOUCHE_DEMO_MENU"] == "1" {
            // Prints the menu bar menu as it opens, waiting remarks included.
            menuNeedsUpdate(menu)
            for item in menu.items {
                print(item.isSeparatorItem ? "—" : [item.title, item.subtitle, item.image?.name()].compactMap { $0 }.joined(separator: " | "))
            }
            fflush(stdout)
        }
        if ProcessInfo.processInfo.environment["RETOUCHE_DEMO_OFFSCREEN"] == "1" { return }
        #endif
        if !ScreenRecordingPermission.isGranted {
            showPermission()
        }
    }

    private func showEditor(_ pending: PendingCapture) {
        // Checking a fix in the review window: the capture is offered to that remark, and goes to it
        // by default when the remark waits for the user, unless a new one was asked for.
        let reviewed = WindowPresenter.shared.isShown(id: "review") ? review.shown?.detail.item : nil
        let isWaiting = reviewed.map { [.readyForReview, .needsInfo].contains($0.remark.status) } ?? false
        do {
            editor.show(pending, store: try SharedStore.open(), suggested: reviewed, attach: isWaiting && !pending.isNewRemark)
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
        let waiting = waitingCount == 1 ? "1 remark waits for you" : "\(waitingCount) remarks wait for you"
        button.toolTip = (waitingCount > 0 ? waiting : "Retouche") + "\nClick to review, right-click for the menu"
    }

    /// The review window is what the icon is for: new remarks mostly come from the shortcut.
    @objc private func clickIcon() {
        let event = NSApp.currentEvent
        guard event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true else {
            openReview()
            return
        }
        // The item shows the menu while it has one, and would open it on every click if it kept it.
        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        statusItem?.menu = nil
    }

    /// The remarks that wait for the user, at the top of the menu, read again each time it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        // Opening the menu asks iCloud for news, for the next time it opens.
        Task { await SyncController.shared.syncNow() }
        for item in menu.items where item.tag == Self.waitingTag {
            menu.removeItem(item)
        }
        let waiting = ((try? SharedStore.open().summaries(statuses: [.needsInfo, .readyForReview])) ?? [])
            .sorted { $0.item.remark.updatedAt > $1.item.remark.updatedAt }
        guard !waiting.isEmpty else { return }

        var items = [NSMenuItem.sectionHeader(title: "Waiting for You")]
        for summary in waiting.prefix(Self.waitingShown) {
            let remark = summary.item.remark
            let item = menuItem(Self.shortened(remark.note), action: #selector(openRemark(_:)))
            item.subtitle = "\(summary.id) · \(remark.status.label) · \(remark.updatedAt.formatted(.relative(presentation: .named)))"
            item.image = NSImage(
                systemSymbolName: remark.status == .needsInfo ? "questionmark.bubble" : "checkmark.circle",
                accessibilityDescription: remark.status.label
            )
            item.representedObject = summary.id
            items.append(item)
        }
        if waiting.count > Self.waitingShown {
            items.append(menuItem("Show All \(waiting.count)…", action: #selector(openWaiting)))
        }
        items.append(.separator())
        for (index, item) in items.enumerated() {
            item.tag = Self.waitingTag
            menu.insertItem(item, at: index)
        }
    }

    private static let waitingTag = 1
    private static let waitingShown = 5

    private static func shortened(_ note: String) -> String {
        let line = note.split(whereSeparator: \.isNewline).first.map(String.init) ?? note
        return line.count > 60 ? line.prefix(59) + "…" : line
    }

    func showPermission() {
        WindowPresenter.shared.show(id: "permission", title: "Retouche") {
            PermissionView { WindowPresenter.shared.close(id: "permission") }
        }
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        let newRemark = menuItem("New Remark", action: #selector(newRemark), image: "camera.viewfinder")
        newRemark.setShortcut(for: .newRemark)
        menu.addItem(newRemark)
        menu.addItem(menuItem("New Remark from Image…", action: #selector(newRemarkFromImage), image: "photo"))
        menu.addItem(menuItem("New Remark from Device…", action: #selector(newRemarkFromDevice), image: "iphone"))
        menu.addItem(menuItem("Review…", action: #selector(openReview), image: "tray.full"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Settings…", action: #selector(openSettings), key: ",", image: "gearshape"))
        let updates = updater.menuItem()
        updates.image = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil)
        menu.addItem(updates)
        menu.addItem(menuItem("Open Data Folder", action: #selector(openDataFolder), image: "folder"))
        menu.addItem(menuItem("Import Remarks…", action: #selector(importRemarks), image: "square.and.arrow.down"))
        menu.addItem(menuItem("Export Remarks…", action: #selector(exportRemarks), image: "square.and.arrow.up"))
        menu.addItem(.separator())
        menu.addItem(menuItem("Quit Retouche", action: #selector(quit), key: "q"))
        return menu
    }

    private func menuItem(_ title: String, action: Selector, key: String = "", image: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let image { item.image = NSImage(systemSymbolName: image, accessibilityDescription: nil) }
        return item
    }

    // MARK: - Actions

    @objc private func newRemark() {
        // The menu closes first, so the app in front is the one the user was looking at.
        DispatchQueue.main.async { [capture] in capture.start() }
    }

    /// The review window's + button.
    private func addRemark(from source: NewRemarkSource) {
        switch source {
        case .windowBehind: capture.start(behindRetouche: true)
        case .image: chooseImages(isNewRemark: true)
        case .device: showDevices(isNewRemark: true)
        }
    }

    @objc private func newRemarkFromImage() {
        chooseImages(isNewRemark: false)
    }

    @objc private func newRemarkFromDevice() {
        showDevices(isNewRemark: false)
    }

    private func chooseImages(isNewRemark: Bool) {
        let panel = NSOpenPanel()
        panel.title = "New Remark from Image"
        panel.message = "Choose screenshots: each one opens in the editor, one after the other."
        panel.prompt = "Open"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        imagesToOpen += panel.urls.map { ($0, isNewRemark) }
        openNextImage()
    }

    private func showDevices(isNewRemark: Bool) {
        WindowPresenter.shared.show(id: "devices", title: "New Remark from Device") { [weak self] in
            DevicesView { pending in
                WindowPresenter.shared.close(id: "devices")
                var pending = pending
                pending.isNewRemark = isNewRemark
                self?.showEditor(pending)
            }
        }
    }

    private func openNextImage() {
        guard !editor.isShown, !imagesToOpen.isEmpty else { return }
        let (url, isNewRemark) = imagesToOpen.removeFirst()
        do {
            var pending = try ImageImport.pending(from: url)
            pending.isNewRemark = isNewRemark
            showEditor(pending)
        } catch {
            CaptureController.showError(error, title: "Retouche could not open the image")
            openNextImage()
        }
    }

    @objc private func openReview() {
        // Asks iCloud for news: the window shows them as they come.
        Task { await SyncController.shared.syncNow() }
        WindowPresenter.shared.show(id: "review", title: "Review", resizable: true, toolbar: true) { [review] in
            ReviewView(model: review) { [weak self] in self?.addRemark(from: $0) }
        }
    }

    @objc private func openRemark(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        openReview()
        review.revealWaiting(id)
    }

    @objc private func openWaiting() {
        openReview()
        review.source = .waiting
    }

    @objc private func openSettings() {
        WindowPresenter.shared.show(id: "settings", window: SettingsWindow.make)
    }

    @objc private func importRemarks() {
        ArchiveWindows.chooseImport()
    }

    @objc private func exportRemarks() {
        ArchiveWindows.showExport()
    }

    /// A `.retouche` archive opened from the Finder.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.pathExtension == RetoucheArchive.fileExtension {
            ArchiveWindows.showImport(url)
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
