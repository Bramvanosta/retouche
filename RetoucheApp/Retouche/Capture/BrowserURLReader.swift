import Carbon
import Foundation
import RetoucheCore

/// Reads the URL of the active tab of a browser, through AppleScript.
///
/// The first time, macOS asks the user whether Retouche may control the browser (Automation).
/// Declined, the capture keeps its window title only, like a Firefox capture.
enum BrowserURLReader {
    /// How long a browser that already said yes may take to answer.
    static let timeout = 3

    private static let queue = DispatchQueue(label: "Retouche.BrowserURLReader")

    /// `nil` for an app that is not a supported browser, for Firefox, and when the browser does not answer.
    static func url(bundleId: String?) async -> String? {
        guard let bundleId, let script = BrowserKind.urlScript(forBundleId: bundleId) else { return nil }
        let source = "with timeout of \(timeout) seconds\n\(script)\nend timeout"
        return await withCheckedContinuation { continuation in
            queue.async {
                // Waits for the user's answer the first time, then answers at once.
                guard isAllowed(bundleId: bundleId) else {
                    continuation.resume(returning: nil)
                    return
                }
                var error: NSDictionary?
                let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
                let url = result?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: url?.isEmpty == false ? url : nil)
            }
        }
    }

    /// Asks macOS whether Retouche may send Apple events to the browser, asking the user if needed.
    private static func isAllowed(bundleId: String) -> Bool {
        let target = NSAppleEventDescriptor(bundleIdentifier: bundleId)
        guard let descriptor = target.aeDesc else { return false }
        let status = AEDeterminePermissionToAutomateTarget(descriptor, typeWildCard, typeWildCard, true)
        return status == noErr
    }
}
