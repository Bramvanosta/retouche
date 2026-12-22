import Foundation
import MCP
import Testing

#if canImport(System)
    import System
#else
    import SystemPackage
#endif

/// Waits for a process to end. `waitUntilExit` can wait forever off the main thread, once the process
/// has ended: it hung the tests now and then. Make it before running the process.
struct ProcessExit: Sendable {
    struct TimedOut: Error {}
    private let group = DispatchGroup()

    init(of process: Process) {
        group.enter()
        process.terminationHandler = { [group] _ in group.leave() }
    }

    func wait(seconds: Double = 30) throws {
        guard group.wait(timeout: .now() + seconds) == .success else { throw TimedOut() }
    }

    func wait(seconds: Double = 30) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try wait(seconds: seconds) as Void })
            }
        }
    }
}

/// The built `retouche` and `retouche-mcp` executables, run as the user and Claude Code would.
@Suite("End to end")
struct EndToEndTests {
    /// The folder that holds the built executables.
    static let products: URL? = {
        var candidates: [URL] = []
        #if os(macOS)
            candidates += Bundle.allBundles
                .filter { $0.bundlePath.hasSuffix(".xctest") }
                .map { $0.bundleURL.deletingLastPathComponent() }
        #endif
        candidates.append(Bundle.main.bundleURL)
        // Tests/RetoucheMCPTests/EndToEndTests.swift → .build/debug
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        candidates.append(packageRoot.appendingPathComponent(".build/debug"))
        return candidates.first {
            FileManager.default.isExecutableFile(atPath: $0.appendingPathComponent("retouche-mcp").path)
        }
    }()

    struct Output {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    /// Runs the `retouche` command with this data folder, in this directory.
    @discardableResult
    static func retouche(_ arguments: [String], home: URL, in directory: URL) throws -> Output {
        let process = Process()
        process.executableURL = try #require(products).appendingPathComponent("retouche")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = ["RETOUCHE_HOME": home.path, "PATH": "/usr/bin:/bin"]
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        let exit = ProcessExit(of: process)
        try process.run()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = stderr.fileHandleForReading.readDataToEndOfFile()
        try exit.wait()
        return Output(
            status: process.terminationStatus,
            stdout: String(decoding: out, as: UTF8.self),
            stderr: String(decoding: err, as: UTF8.self)
        )
    }

    /// A 2560×1600 PNG header at 144 dots per inch, as macOS writes Retina screenshots. Not a full image.
    static let screenshot: Data = {
        func be(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        bytes += be(13)
        bytes += Array("IHDR".utf8)
        bytes += be(2560)
        bytes += be(1600)
        bytes += [8, 6, 0, 0, 0, 0, 0, 0, 0]
        bytes += be(9)
        bytes += Array("pHYs".utf8)
        bytes += be(5669)
        bytes += be(5669)
        bytes += [1, 0, 0, 0, 0]
        return Data(bytes)
    }()

    @Test("A remark goes from the user to Claude and back", arguments: ["handshake", "stateless"])
    func fullLoop(protocolMode: String) async throws {
        try #require(Self.products != nil, "Build the package first: swift build")
        let folder = try TemporaryFolder()
        let home = try folder.make("home")
        let repo = try folder.make("code/myapp")
        let src = try folder.make("code/myapp/src")

        // The user adds a project and a remark.
        let added = try Self.retouche(["project", "add", "MA", "My App", "--repo", repo.path], home: home, in: folder.url)
        #expect(added.status == 0, "\(added.stderr)")
        try folder.write(Self.screenshot, to: "shot.png")
        let remark = try Self.retouche(
            [
                "add", folder.url.appendingPathComponent("shot.png").path,
                "--note", "The sign-in button is too close to the field",
                "--url", "http://localhost:3000/login", "--app", "Google Chrome",
            ],
            home: home, in: src
        )
        #expect(remark.status == 0, "\(remark.stderr)")
        #expect(remark.stdout == "MA-1 added to My App.\n")

        // Claude Code starts the server in the project.
        let toServer = Pipe(), fromServer = Pipe()
        let server = Process()
        server.executableURL = try #require(Self.products).appendingPathComponent("retouche-mcp")
        server.environment = ["RETOUCHE_HOME": home.path, "CLAUDE_PROJECT_DIR": src.path]
        server.standardInput = toServer
        server.standardOutput = fromServer
        let exit = ProcessExit(of: server)
        try server.run()

        let transport = StdioTransport(
            input: FileDescriptor(rawValue: fromServer.fileHandleForReading.fileDescriptor),
            output: FileDescriptor(rawValue: toServer.fileHandleForWriting.fileDescriptor)
        )
        let client = Client(
            name: "retouche-tests", version: "1.0.0",
            configuration: protocolMode == "handshake" ? .handshake : .default
        )
        let connection = try await client.connect(transport: transport)
        #expect(connection.serverInfo?.name == "retouche")
        #expect(connection.instructions?.contains("needs_info") == true)
        #expect(connection.isStateless == (protocolMode == "stateless"))

        let tools = try await client.listTools().tools
        #expect(tools.map(\.name) == [
            "list_projects", "list_remarks", "get_remark", "set_status", "add_comment", "create_checklist", "list_checklists",
        ])

        let list = try await client.callTool(name: "list_remarks")
        let listText = try #require(list.content.first?.textValue)
        #expect(listText.contains("\"id\" : \"MA-1\""))
        #expect(listText.contains("from its repository"))

        let start = try await client.callTool(name: "set_status", arguments: ["id": "MA-1", "status": "in_progress"])
        #expect(start.content.first?.textValue == "MA-1: open → in_progress. Read it with get_remark.")

        let detail = try await client.callTool(name: "get_remark", arguments: ["id": "MA-1"])
        #expect(detail.isError != true)
        let detailText = try #require(detail.content.first?.textValue)
        #expect(detailText.contains("\"window\" : \"1280×800 pt, scale 2\""))
        #expect(detailText.contains("\"url\" : \"http://localhost:3000/login\""))
        let images = detail.content.compactMap { block -> Data? in
            if case let .image(data, _, _, _) = block { return data }
            return nil
        }
        #expect(images == [Self.screenshot])

        let refused = try await client.callTool(name: "set_status", arguments: ["id": "MA-1", "status": "validated"])
        #expect(refused.isError == true)
        #expect(refused.content.first?.textValue == "Only the user can set MA-1 to validated.")

        let review = try await client.callTool(name: "set_status", arguments: [
            "id": "MA-1", "status": "ready_for_review",
            "message": "Added 16 pt between the field and the button.\nCheck: open /login.",
            "files": ["src/Login.tsx"],
        ])
        #expect(review.isError != true, "\(review.content.first?.textValue ?? "")")

        await client.disconnect()
        try toServer.fileHandleForWriting.close()
        try fromServer.fileHandleForReading.close()
        try await exit.wait()
        #expect(server.terminationStatus == 0)

        // The user checks the fix, then closes the remark.
        let show = try Self.retouche(["show", "ma-1"], home: home, in: folder.url)
        #expect(show.stdout.contains("claude  in_progress → ready_for_review"))
        #expect(show.stdout.contains("    Added 16 pt between the field and the button.\n    Check: open /login."))
        #expect(show.stdout.contains("Files: src/Login.tsx"))

        let reopen = try Self.retouche(["reopen", "MA-1"], home: home, in: folder.url)
        #expect(reopen.status != 0)
        #expect(reopen.stderr.contains("A comment is required to reopen MA-1."))

        let validate = try Self.retouche(["validate", "MA-1"], home: home, in: folder.url)
        #expect(validate.stdout == "MA-1: ready_for_review → validated.\n")

        #expect(try Self.retouche(["list"], home: home, in: folder.url).stdout == "No remarks.\n")
        let all = try Self.retouche(["list", "--all"], home: home, in: folder.url)
        #expect(all.stdout.hasPrefix("MA-1      validated         The sign-in button is too close to the field"))
    }

    @Test("Once an update has replaced the server, the one still running hands it the calls")
    func replacedServer() async throws {
        let products = try #require(Self.products, "Build the package first: swift build")
        let folder = try TemporaryFolder()
        let home = try folder.make("home")
        let repo = try folder.make("myapp")
        try Self.retouche(["project", "add", "MA", "My App", "--repo", repo.path], home: home, in: folder.url)
        let files = FileManager.default
        let installed = folder.url.appendingPathComponent("retouche-mcp")
        try files.copyItem(at: products.appendingPathComponent("retouche-mcp"), to: installed)

        let toServer = Pipe(), fromServer = Pipe()
        let server = Process()
        server.executableURL = installed
        server.environment = ["RETOUCHE_HOME": home.path, "CLAUDE_PROJECT_DIR": repo.path, "PATH": "/usr/bin:/bin"]
        server.standardInput = toServer
        server.standardOutput = fromServer
        let exit = ProcessExit(of: server)
        try server.run()
        let client = Client(name: "retouche-tests", version: "1.0.0", configuration: .handshake)
        _ = try await client.connect(transport: StdioTransport(
            input: FileDescriptor(rawValue: fromServer.fileHandleForReading.fileDescriptor),
            output: FileDescriptor(rawValue: toServer.fileHandleForWriting.fileDescriptor)
        ))
        let log = folder.url.appendingPathComponent("log")
        func install(_ script: String) throws {
            let update = folder.url.appendingPathComponent("update")
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: update)
            try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: update.path)
            try files.removeItem(at: installed)
            try files.moveItem(at: update, to: installed)
        }

        let before = try await client.callTool(name: "list_projects")
        #expect(before.isError != true)
        #expect(!files.fileExists(atPath: log.path))

        // The new server: the same one, which leaves a trace.
        try install("echo \"$@\" >> '\(log.path)'; exec '\(products.appendingPathComponent("retouche-mcp").path)' \"$@\"")
        let after = try await client.callTool(name: "list_projects")
        #expect(after.isError != true)
        #expect(after.content.first?.textValue?.contains("\"key\" : \"MA\"") == true)
        let refused = try await client.callTool(name: "get_remark", arguments: ["id": "MA-9"])
        #expect(refused.isError == true)
        #expect(refused.content.first?.textValue?.contains("MA-9") == true)
        #expect(try String(contentsOf: log, encoding: .utf8) == "--project-dir \(repo.path)\n--project-dir \(repo.path)\n")

        // One that does not start: an answer that says what to do, and the running one still there.
        try install("exit 1")
        let failed = try await client.callTool(name: "list_projects")
        #expect(failed.isError == true)
        #expect(failed.content.first?.textValue?.contains("/mcp") == true)

        // None at all, as in the middle of an update: the running one answers.
        try files.removeItem(at: installed)
        #expect(try await client.callTool(name: "list_projects").isError != true)

        await client.disconnect()
        try toServer.fileHandleForWriting.close()
        try fromServer.fileHandleForReading.close()
        try await exit.wait()
        #expect(server.terminationStatus == 0)
    }

    @Test("retouche-mcp answers --version and --help without starting")
    func version() throws {
        let products = try #require(Self.products)
        let process = Process()
        process.executableURL = products.appendingPathComponent("retouche-mcp")
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        let exit = ProcessExit(of: process)
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        try exit.wait()
        #expect(String(decoding: data, as: UTF8.self) == "0.1.0\n")
    }
}
