import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    /// Captures the window in front and opens the editor. ⌃⌥R unless changed in Settings.
    static let newRemark = Self("newRemark", initial: .init(.r, modifiers: [.control, .option]))
}
