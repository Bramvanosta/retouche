import AppKit
import SwiftUI

extension View {
    /// Return starts a new line in a multi-line text field, as in any note on the Mac. A
    /// SwiftUI text field takes Return as the end of editing instead, and selects its text.
    /// ⌘Return is left to the window's default button.
    func returnInsertsNewline() -> some View {
        onKeyPress(.return, phases: .down) { press in
            guard press.modifiers.isDisjoint(with: [.command, .control]) else { return .ignored }
            // The field's editor, first responder while it is edited, inserts at the cursor.
            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
            return .handled
        }
    }
}
