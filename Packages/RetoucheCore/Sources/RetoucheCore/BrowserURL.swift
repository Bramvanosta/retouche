import Foundation

extension BrowserKind {
    /// The AppleScript that reads the URL of the active tab in the front window of this browser,
    /// addressed by its bundle ID so that variants (Chrome Canary, Safari Technology Preview) work.
    /// `nil` for Firefox, which does not expose its URL, and for a bundle ID that is not one.
    public func urlScript(bundleId: String) -> String? {
        guard Self.isPlainBundleId(bundleId) else { return nil }
        switch self {
        case .safari:
            return "tell application id \"\(bundleId)\" to get URL of current tab of front window"
        case .chromium:
            return "tell application id \"\(bundleId)\" to get URL of active tab of front window"
        case .firefox:
            return nil
        }
    }

    /// The script for this app, when it is a browser whose URL can be read.
    public static func urlScript(forBundleId bundleId: String) -> String? {
        BrowserKind(bundleId: bundleId)?.urlScript(bundleId: bundleId)
    }

    /// Letters, digits, dots and dashes only, so the ID cannot break out of the script's string.
    private static func isPlainBundleId(_ bundleId: String) -> Bool {
        !bundleId.isEmpty && bundleId.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || scalar == "-")
        }
    }
}
