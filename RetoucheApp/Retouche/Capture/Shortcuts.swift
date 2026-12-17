import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Captures the window in front and opens the note panel. ⌃⌥R unless changed in Settings.
    static let newRemark = Self("newRemark", initial: .init(.r, modifiers: [.control, .option]))
}
