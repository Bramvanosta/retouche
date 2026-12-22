import Foundation
import SafariServices

/// The native part of the extension in Safari: passes what its script says to the app.
/// See `BrowserLink` in RetoucheCore, and `BrowserBridge` in the app.
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    /// `BrowserLink.portName`, without the whole of RetoucheCore for it.
    private static let portName = "app.retouche.browser"

    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        // No port: the app is not running.
        let port = CFMessagePortCreateRemote(nil, Self.portName as CFString)
        if let port, message["type"] as? String != "status",
           let data = try? JSONSerialization.data(withJSONObject: message) {
            CFMessagePortSendRequest(port, 0, data as CFData, 1, 0, nil, nil)
        }
        let answer = NSExtensionItem()
        answer.userInfo = [SFExtensionMessageKey: ["connected": port != nil]]
        context.completeRequest(returningItems: [answer])
    }
}
