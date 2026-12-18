import AppKit
import Sparkle

/// In-app updates with Sparkle, from the appcast the release workflow publishes (docs/releasing.md).
///
/// Only a release build updates itself: it carries the feed (`SUFeedURL`) and the public half of the
/// EdDSA key that signs every update (`SUPublicEDKey`). A local or CI build has no feed, and its
/// "Check for Updates…" item stays disabled.
@MainActor
final class Updater: NSObject, SPUUpdaterDelegate {
    private var controller: SPUStandardUpdaterController?

    override init() {
        super.init()
        if Self.isConfigured {
            controller = SPUStandardUpdaterController(
                startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        }
    }

    /// The "Check for Updates…" item of the menu bar menu.
    func menuItem() -> NSMenuItem {
        let item = NSMenuItem(
            title: "Check for Updates…",
            action: controller == nil ? nil : #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
            keyEquivalent: "")
        item.target = controller
        return item
    }

    /// Both a feed and a key are in Info.plist: release builds only.
    private static var isConfigured: Bool {
        let info = Bundle.main.infoDictionary ?? [:]
        return ["SUFeedURL", "SUPublicEDKey"].allSatisfy { !((info[$0] as? String) ?? "").isEmpty }
    }

    /// A pre-release build (its version has a `-`) is also offered the `beta` channel; a release only
    /// the default channel, so it never moves to a pre-release.
    nonisolated func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        return version.contains("-") ? ["beta"] : []
    }
}
