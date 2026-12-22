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
    /// Called when the editor closes, saved or not.
    var onClose: () -> Void = {}

    var isShown: Bool { panel != nil }

    func bringToFront() {
        NSApp.activate()
        panel?.makeKeyAndOrderFront(nil)
    }

    /// `suggested`: the remark the review window shows, offered first when the user adds the capture
    /// to an existing remark.
    @discardableResult
    func show(
        _ pending: PendingCapture,
        store: RetoucheStore,
        shapes: [RetoucheCore.Shape] = [],
        hidden: [RetoucheCore.Shape] = [],
        suggested: RemarkItem? = nil,
        activate: Bool = true
    ) -> EditorModel {
        let model = EditorModel(pending: pending, store: store, suggested: suggested)
        model.canvas.items = shapes.map { DraftAnnotation(shape: $0) }
        model.canvas.hidden = hidden.map { DraftAnnotation(shape: $0) }
        let panel = EditorPanel(
            contentRect: NSRect(origin: .zero, size: Self.contentSize(for: pending.pointSize)),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.contentMinSize = NSSize(width: 820, height: 480)
        // The view's toolbar, title and subtitle become the window's: a unified toolbar, as in any Mac app.
        let hosting = NSHostingController(rootView: EditorView(model: model))
        hosting.sceneBridgingOptions = [.toolbars, .title]
        panel.contentViewController = hosting
        panel.toolbarStyle = .unified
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
            self.onClose()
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
        return model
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

    /// Room for the capture at its size, with the inspector and the toolbar, within the screen.
    private static func contentSize(for capture: CGSize) -> NSSize {
        let inspector = 320.0, chrome = 40.0, toolbar = 92.0
        let screen = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame.size ?? NSSize(width: 1440, height: 900)
        let maxWidth = screen.width * 0.9, maxHeight = screen.height * 0.9
        let factor = min((maxWidth - inspector - chrome) / max(capture.width, 1),
                         (maxHeight - toolbar - chrome) / max(capture.height, 1), 1)
        return NSSize(
            width: max(820, capture.width * factor + inspector + chrome),
            height: max(480, capture.height * factor + toolbar + chrome)
        )
    }
}
