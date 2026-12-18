import AppKit
import RetoucheCore
import SwiftUI

/// A floating window that takes the keyboard, and asks to cancel on Esc, even from a note field.
final class EditorPanel: NSPanel {
    var onCancel: () -> Void = {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }
}

/// Shows the editor for a capture, and gives the focus back to the captured app when it closes.
@MainActor
final class EditorWindowController: NSObject, NSWindowDelegate {
    private var panel: EditorPanel?
    private var model: EditorModel?

    /// Called after a capture is saved.
    var onSave: (SavedCapture) -> Void = { _ in }

    var isShown: Bool { panel != nil }

    func bringToFront() {
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
    }

    func show(_ pending: PendingCapture, store: RetoucheStore, shapes: [RetoucheCore.Shape] = [], activate: Bool = true) {
        let model = EditorModel(pending: pending, store: store)
        model.canvas.items = shapes.map { DraftAnnotation(shape: $0) }
        let panel = EditorPanel(
            contentRect: NSRect(origin: .zero, size: Self.contentSize(for: pending.pointSize)),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = ["New Remark", pending.context.appName].compactMap { $0 }.joined(separator: " · ")
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: 820, height: 480)
        panel.contentViewController = NSHostingController(rootView: EditorView(model: model))
        panel.setContentSize(Self.contentSize(for: pending.pointSize))
        panel.delegate = self
        panel.onCancel = { [weak model] in model?.requestCancel() }

        model.requestCancel = { [weak self, weak model] in
            guard let self, let model else { return }
            self.confirmCancel(model)
        }
        model.onFinish = { [weak self, weak panel] saved in
            guard let self, let panel, self.panel === panel else { return }
            self.panel = nil
            self.model = nil
            panel.orderOut(nil)
            if let saved {
                let elapsed = ContinuousClock.now - pending.startedAt
                CaptureController.logger.notice("Saved \(saved.remarks.map(\.id).joined(separator: ", "), privacy: .public) \(elapsed, privacy: .public) after the shortcut")
                self.onSave(saved)
            }
            if let pid = pending.sourcePID {
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
        }

        self.panel = panel
        self.model = model
        panel.center()
        if activate {
            NSApp.activate()
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// The editor's window, for the demo mode of Debug builds.
    var window: NSWindow? { panel }

    // The close button asks like Esc does.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        model?.requestCancel()
        return false
    }

    private func confirmCancel(_ model: EditorModel) {
        guard model.hasContent, let panel else {
            model.cancel()
            return
        }
        guard panel.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Discard this capture?"
        alert.informativeText = "The shapes and notes you wrote will be lost."
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Keep Editing")
        alert.buttons[0].hasDestructiveAction = true
        alert.beginSheetModal(for: panel) { [weak model] response in
            if response == .alertFirstButtonReturn { model?.cancel() }
        }
    }

    /// Room for the capture at its size, with the sidebar and the toolbar, within the screen.
    private static func contentSize(for capture: CGSize) -> NSSize {
        let sidebar = 320.0, chrome = 32.0, toolbar = 80.0
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let maxWidth = screen.width * 0.9, maxHeight = screen.height * 0.9
        let factor = min((maxWidth - sidebar - chrome) / max(capture.width, 1),
                         (maxHeight - toolbar - chrome) / max(capture.height, 1), 1)
        return NSSize(
            width: max(820, capture.width * factor + sidebar + chrome),
            height: max(480, capture.height * factor + toolbar + chrome)
        )
    }
}
