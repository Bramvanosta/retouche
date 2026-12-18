import AppKit
import RetoucheCore
import SwiftUI

/// A floating panel that takes the keyboard, and closes on Esc even from the note field.
final class NotePanel: NSPanel {
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }
}

/// Shows the note panel for a capture, and gives the focus back to the captured app when it closes.
@MainActor
final class NotePanelController {
    private var panel: NotePanel?

    /// Called after a capture is saved.
    var onSave: (SavedCapture) -> Void = { _ in }

    var isShown: Bool { panel != nil }

    func bringToFront() {
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
    }

    func show(_ pending: PendingCapture, store: RetoucheStore) {
        let model = NoteModel(pending: pending, store: store)
        let panel = NotePanel(
            contentRect: .zero,
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "New Remark"
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentViewController = NSHostingController(rootView: NoteView(model: model))
        panel.onCancel = { [weak model] in model?.cancel() }
        // The close button cancels too.
        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak model] _ in
            MainActor.assumeIsolated { model?.cancel() }
        }

        model.onFinish = { [weak self, weak panel] saved in
            NotificationCenter.default.removeObserver(closeObserver)
            guard let self, let panel, self.panel === panel else { return }
            self.panel = nil
            panel.orderOut(nil)
            if let saved {
                let elapsed = ContinuousClock.now - pending.startedAt
                CaptureController.logger.notice("Saved \(saved.remarks.first?.id ?? "?", privacy: .public) \(elapsed, privacy: .public) after the shortcut")
                self.onSave(saved)
            }
            if let pid = pending.sourcePID {
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
        }

        self.panel = panel
        panel.center()
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
    }
}
