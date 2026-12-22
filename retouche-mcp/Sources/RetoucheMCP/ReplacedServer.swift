import Foundation
import MCP

#if canImport(System)
    import System
#else
    import SystemPackage
#endif

/// Hands the tool calls to the server on disk once it is not the one running any more.
///
/// Claude Code keeps the server it started for the whole session, for days sometimes, while the app
/// updates itself, this server included. The one running would then read data written by a newer
/// Retouche, which it may not understand, and write with outdated rules.
public struct ReplacedServer: Sendable {
    /// What tells one build of the file from another.
    private struct Stamp: Equatable {
        var inode: UInt64
        var modified: Date

        init?(path: String) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let inode = attributes[.systemFileNumber] as? NSNumber,
                  let modified = attributes[.modificationDate] as? Date
            else { return nil }
            self.inode = inode.uint64Value
            self.modified = modified
        }
    }

    private let path: String
    private let launched: Stamp

    /// Make it as the server starts: the file is then still the one running.
    public init?(path: String? = Bundle.main.executableURL?.resolvingSymlinksInPath().path) {
        guard let path, let launched = Stamp(path: path) else { return nil }
        self.path = path
        self.launched = launched
    }

    /// False while the file is missing, as in the middle of an update: the one running then answers.
    public var isReplaced: Bool {
        guard let current = Stamp(path: path) else { return false }
        return current != launched
    }

    /// Runs one tool in the server on disk, started for it.
    ///
    /// When it fails, the one running does not take over: the call may have changed the remark already.
    public func call(_ name: String, _ arguments: [String: Value], workingDirectory: URL?) async -> CallTool.Result {
        let toServer = Pipe(), fromServer = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = workingDirectory.map { ["--project-dir", $0.path] } ?? []
        process.standardInput = toServer
        process.standardOutput = fromServer
        let client = Client(name: "retouche-mcp", version: RetoucheServer.version, configuration: .handshake)
        let result: CallTool.Result
        do {
            try process.run()
            _ = try await client.connect(transport: StdioTransport(
                input: FileDescriptor(rawValue: fromServer.fileHandleForReading.fileDescriptor),
                output: FileDescriptor(rawValue: toServer.fileHandleForWriting.fileDescriptor)
            ))
            result = try await client.callTool(name: name, arguments: arguments)
        } catch {
            result = .error("""
                Retouche was updated since this session started, and its new server did not answer (\(error)). \
                Ask the user to reconnect the retouche server with /mcp, then check the remark before trying again.
                """)
        }
        await client.disconnect()
        // Its input closed, the server ends by itself.
        try? toServer.fileHandleForWriting.close()
        try? fromServer.fileHandleForReading.close()
        return result
    }
}
