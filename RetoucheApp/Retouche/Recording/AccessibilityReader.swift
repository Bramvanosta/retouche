import AppKit
import ApplicationServices
import KeyboardShortcuts

/// Names what the user clicks, with the Accessibility permission: `Save`, `button`. Without it,
/// steps give a position in the window.
@MainActor
enum AccessibilityReader {
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// Asks for the permission, the first time, and opens its list in System Settings.
    static func openSystemSettings() {
        let prompt = "AXTrustedCheckOptionPrompt" as CFString
        if !AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary) {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
        }
    }

    /// The titles and the role only: never a value, which can be what the user typed.
    static func element(at point: CGPoint, pid: pid_t) -> (label: String?, role: String?)? {
        guard isAllowed else { return nil }
        let app = AXUIElementCreateApplication(pid)
        // An app that hangs must not hold the click up.
        AXUIElementSetMessagingTimeout(app, 0.15)
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &found) == .success,
              var element = found else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.15)
        // A text or an image inside a button or a link: name the button.
        for _ in 0..<3 {
            let role = string(element, kAXRoleAttribute)
            guard [kAXStaticTextRole, kAXImageRole, kAXGroupRole].contains(role), title(of: element) == nil,
                  let parent = parent(of: element) else { break }
            AXUIElementSetMessagingTimeout(parent, 0.15)
            element = parent
        }
        let subrole = string(element, kAXSubroleAttribute)
        guard subrole != kAXSecureTextFieldSubrole else { return (nil, "password field") }
        return (title(of: element), string(element, kAXRoleDescriptionAttribute))
    }

    private static func title(of element: AXUIElement) -> String? {
        for attribute in [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute] {
            if let text = string(element, attribute).nonEmpty { return text }
        }
        return nil
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func parent(of element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

/// Tells whether a key event is a shortcut of Retouche.
@MainActor
struct KeyboardShortcutMatcher {
    private let shortcut: KeyboardShortcuts.Shortcut

    static var newRemark: KeyboardShortcutMatcher? {
        KeyboardShortcuts.getShortcut(for: .newRemark).map(KeyboardShortcutMatcher.init)
    }

    func matches(_ event: NSEvent) -> Bool {
        KeyboardShortcuts.Shortcut(event: event) == shortcut
    }
}
