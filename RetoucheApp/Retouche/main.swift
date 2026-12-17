import AppKit

// A menu bar app: no main window, no Dock icon (LSUIElement in Info.plist).
MainActor.assumeIsolated {
    let delegate = AppDelegate()
    NSApplication.shared.delegate = delegate
    withExtendedLifetime(delegate) {
        NSApplication.shared.run()
    }
}
