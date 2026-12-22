import Foundation
import RetoucheCore
import RetoucheMCP

/// `retouche-mcp`: the MCP server that Claude Code starts. It speaks MCP over stdio.
@main
struct RetoucheMCPCommand {
    static let usage = """
        Usage: retouche-mcp [--project-dir <path>]

        The Retouche MCP server, over stdio. Claude Code starts it; you do not run it yourself.

          --project-dir <path>  Where to look for the project when a tool call names none.
                                Default: $CLAUDE_PROJECT_DIR, then the current directory.
          --version             Print the version.
          --help                Print this help.

        Data folder: $RETOUCHE_HOME, or ~/Library/Application Support/Retouche.
        """

    static func main() async {
        let arguments = CommandLine.arguments.dropFirst()
        if arguments.contains("--help") || arguments.contains("-h") {
            print(usage)
            return
        }
        if arguments.contains("--version") {
            print(RetoucheServer.version)
            return
        }
        #if canImport(Darwin)
        if BrowserRelay.isRequested(CommandLine.arguments) {
            BrowserRelay.run(dataDirectory: RetoucheStore.defaultDirectory())
        }
        #endif
        let replaced = ReplacedServer()
        // Writing to a new server that has ended fails, rather than ending this one.
        signal(SIGPIPE, SIG_IGN)
        do {
            let store = try RetoucheStore.openDefault()
            let tools = RetoucheTools(
                store: store,
                dataDirectory: RetoucheStore.defaultDirectory(),
                workingDirectory: RetoucheServer.workingDirectory()
            )
            try await RetoucheServer.serveStdio(tools: tools, replaced: replaced)
        } catch {
            FileHandle.standardError.write(Data("retouche-mcp: \(error)\n".utf8))
            exit(1)
        }
    }
}
