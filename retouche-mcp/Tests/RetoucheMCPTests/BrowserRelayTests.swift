import RetoucheCore
import RetoucheMCP
import Testing

@Suite("Browser relay")
struct BrowserRelayTests {
    @Test("Chrome and Firefox start the relay, Claude Code the MCP server", arguments: [
        (["retouche-mcp", "chrome-extension://\(BrowserLink.chromiumExtensionID)/"], true),
        (["retouche-mcp", "/Users/me/NativeMessagingHosts/app.retouche.link.json", BrowserLink.firefoxExtensionID], true),
        (["retouche-mcp"], false),
        (["retouche-mcp", "--project-dir", "/Users/me/app"], false),
    ])
    func arguments(_ arguments: [String], isRelay: Bool) {
        #expect(BrowserRelay.isRequested(arguments) == isRelay)
    }
}
