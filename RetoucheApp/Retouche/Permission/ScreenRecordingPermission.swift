import AppKit
import CoreGraphics

/// The Screen Recording permission, which ScreenCaptureKit needs to capture another app's window.
///
/// macOS ties it to the app's signature: an app signed ad hoc loses it at every build.
@MainActor
enum ScreenRecordingPermission {
    static var isGranted: Bool {
        CGPreflightScreenCaptureAccess()
    }

    /// Adds Retouche to the list in System Settings, the first time, and opens that list.
    static func openSystemSettings() {
        if !CGRequestScreenCaptureAccess() {
            NSWorkspace.shared.open(settingsURL)
        }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!

    /// macOS often applies a new permission only to the next launch of the app.
    static func relaunch() {
        let path = Bundle.main.bundleURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 1; /usr/bin/open \"$0\"", path]
        try? process.run()
        NSApp.terminate(nil)
    }
}
