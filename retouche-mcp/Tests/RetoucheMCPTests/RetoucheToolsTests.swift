import Foundation
import MCP
import RetoucheCore
import Testing
@testable import RetoucheMCP

/// The tools, called directly on an in-memory database and a temporary data folder.
@Suite("Tools")
struct RetoucheToolsTests {
    let folder: TemporaryFolder
    let store: RetoucheStore
    let tools: RetoucheTools
    let repo: URL

    init() throws {
        folder = try TemporaryFolder()
        store = try RetoucheStore.inMemory()
        repo = try folder.make("code/myapp")
        try store.createProject(key: "MA", name: "MyApp", repoPath: repo.path)
        try store.createProject(key: "SHOP", name: "Shop")
        tools = RetoucheTools(
            store: store,
            dataDirectory: try folder.make("data"),
            workingDirectory: try folder.make("code/myapp/src"),
            timeZone: TimeZone(identifier: "UTC")!
        )
    }

    /// Saves a capture of a 1280×800 pt window at scale 2, and its image when `withImage` is true.
    @discardableResult
    private func capture(
        _ remarks: [RemarkDraft],
        generalNote: String? = nil,
        project: String = "MA",
        withImage: Bool = true
    ) throws -> SavedCapture {
        let id = UUID().uuidString.lowercased()
        let path = CaptureFiles.original(captureId: id)
        if withImage {
            try folder.write(Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]), to: "data/\(path)")
        }
        return try store.saveCapture(CaptureDraft(
            id: id,
            projectId: try #require(try store.project(key: project)?.id),
            context: CaptureContext(
                appName: "Google Chrome", bundleId: "com.google.Chrome",
                windowTitle: "Sign in", url: "http://localhost:3000/login"
            ),
            windowWidth: 1280, windowHeight: 800, scale: 2,
            generalNote: generalNote,
            imagePath: path,
            remarks: remarks,
            createdAt: Date(timeIntervalSince1970: 1_797_504_120)  // 2026-12-17T10:42:00Z
        ))
    }

    private func json(_ result: CallTool.Result) throws -> [String: Any] {
        #expect(result.isError != true, "\(result.content.first?.textValue ?? "")")
        let text = try #require(result.content.first?.textValue)
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func errorText(_ result: CallTool.Result) -> String? {
        result.isError == true ? result.content.first?.textValue : nil
    }

    @Test("The tools, in a fixed order")
    func definitions() {
        #expect(RetoucheServer.tools.map(\.name) == [
            "list_projects", "list_remarks", "get_remark", "set_status", "add_comment", "create_checklist", "list_checklists",
        ])
        #expect(RetoucheServer.tools.allSatisfy { ($0.description ?? "").count > 80 })
    }

    @Test("list_projects: counts by status and the working directory's project")
    func listProjects() throws {
        try capture([], generalNote: "Too little contrast")
        let output = try json(tools.call("list_projects", [:]))
        let projects = try #require(output["projects"] as? [[String: Any]])
        #expect(projects.map { $0["key"] as? String } == ["MA", "SHOP"])
        let counts = try #require(projects[0]["remarks"] as? [String: Int])
        #expect(counts == ["open": 1, "in_progress": 0, "needs_info": 0, "ready_for_review": 0, "validated": 0, "discarded": 0])
        #expect(output["current_project"] as? String == "MA")
        #expect((output["current_project_source"] as? String)?.hasPrefix("from its repository") == true)
    }

    @Test("list_remarks: open and in_progress by default, in the working directory's project")
    func listRemarksDefaults() throws {
        try capture([
            RemarkDraft(shape: .rect(x: 0.1, y: 0.1, width: 0.2, height: 0.1), note: "Spacing too tight\nsecond line"),
            RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: String(repeating: "long ", count: 40)),
            RemarkDraft(shape: .pin(x: 0.6, y: 0.6), note: "Done already"),
        ])
        try capture([], generalNote: "Elsewhere", project: "SHOP")
        try store.setStatus(of: "MA-1", to: .inProgress, by: .claude)
        try store.addComment(to: "MA-1", by: .user, message: "Also on mobile")
        try store.setStatus(of: "MA-3", to: .discarded, by: .user)

        let output = try json(tools.call("list_remarks", [:]))
        #expect(output["project"] as? String == "MA")
        #expect(output["statuses"] as? [String] == ["open", "in_progress"])
        let remarks = try #require(output["remarks"] as? [[String: Any]])
        #expect(remarks.map { $0["id"] as? String } == ["MA-1", "MA-2"])
        #expect(remarks[0]["status"] as? String == "in_progress")
        #expect(remarks[0]["note"] as? String == "Spacing too tight…")
        #expect(remarks[0]["where"] as? String == "http://localhost:3000/login")
        #expect(remarks[0]["created_at"] as? String == "2026-12-17T10:42:00Z")
        #expect(remarks[0]["comments"] as? Int == 1)
        #expect((remarks[1]["note"] as? String)?.count == 100)
        #expect(output["more"] == nil)
    }

    @Test("What happened before the capture reaches Claude: the steps, the storyboard, and where the clip is")
    func clip() throws {
        let id = "with-clip"
        try folder.write(Data([1]), to: "data/\(CaptureFiles.original(captureId: id))")
        try folder.write(Data([2]), to: "data/\(CaptureFiles.storyboard(captureId: id))")
        try folder.write(Data([3]), to: "data/\(CaptureFiles.clip(captureId: id))")
        try store.saveCapture(CaptureDraft(
            id: id, projectId: try #require(try store.project(key: "MA")?.id), context: CaptureContext(),
            windowWidth: 100, windowHeight: 100, scale: 1, generalNote: "Nothing happens",
            imagePath: CaptureFiles.original(captureId: id),
            remarks: [RemarkDraft(
                shape: .window, note: "Nothing happens",
                element: PageElement(selector: "#save", tag: "button", components: ["SaveButton"], source: "src/Save.tsx:4")
            )],
            steps: [ReproStep(kind: .click, at: -3.25, label: "Save", role: "button")],
            consoleErrors: [ConsoleError(at: -3, message: "TypeError")]
        ))
        let result = tools.call("get_remark", ["id": "MA-1"])
        let output = try json(result)
        #expect((output["steps"] as? [[String: String]]) == [["at": "-3.2 s", "did": "Clicked “Save” (button)"]])
        #expect((output["element"] as? [String: Any])?["source"] as? String == "src/Save.tsx:4")
        #expect((output["console_errors"] as? [[String: Any]])?.first?["message"] as? String == "TypeError")
        #expect((output["clip"] as? String)?.hasSuffix("clip.mp4") == true)
        #expect((output["images"] as? [[String: Any]])?.map { $0["kind"] as? String } == ["capture", "storyboard"])
        let images = result.content.compactMap { block -> Data? in
            if case let .image(data, _, _, _) = block { return data }
            return nil
        }
        #expect(images == [Data([1]), Data([2])])
    }

    @Test("A checklist goes to the working directory's project, and its results come back")
    func checklists() throws {
        let made = tools.call("create_checklist", [
            "title": "Invoices", "source": "main..HEAD",
            "items": [["text": "The total stays visible", "how": "Narrow the window"], "Export works"],
        ])
        #expect(made.isError != true)
        let checklist = try #require(try store.checklists(projectKey: "MA").first)
        #expect(checklist.items.map(\.how) == ["Narrow the window", nil])
        try capture([], generalNote: "Total hidden")
        try store.setResult(.failed, item: checklist.items[0].id, in: checklist.id, remark: "MA-1")

        let output = try json(tools.call("list_checklists", [:]))
        let entry = try #require((output["checklists"] as? [[String: Any]])?.first)
        #expect(entry["remaining"] as? Int == 1)
        let items = try #require(entry["items"] as? [[String: Any]])
        #expect(items[0]["result"] as? String == "failed" && items[0]["remark"] as? String == "MA-1")
        #expect(items[1]["result"] == nil)
        #expect(errorText(tools.call("create_checklist", ["title": "X"])) == "Missing argument: items.")
    }

    @Test("Nature, category and priority reach Claude, and high priorities come first")
    func triage() throws {
        try capture([
            RemarkDraft(shape: .pin(x: 0.1, y: 0.1), note: "Later", triage: RemarkTriage(priority: .low)),
            RemarkDraft(shape: .pin(x: 0.2, y: 0.2), note: "Plain"),
            RemarkDraft(
                shape: .pin(x: 0.3, y: 0.3), note: "Heavy header",
                triage: RemarkTriage(nature: .impression, category: .visual, priority: .high)
            ),
        ])
        let remarks = try #require(try json(tools.call("list_remarks", [:]))["remarks"] as? [[String: Any]])
        #expect(remarks.map { $0["id"] as? String } == ["MA-3", "MA-2", "MA-1"])
        #expect(remarks[0]["nature"] as? String == "impression" && remarks[0]["priority"] as? String == "high")
        #expect(remarks[1]["nature"] == nil && remarks[1]["priority"] == nil)

        try store.setTriage(of: "MA-3", to: RemarkTriage(nature: .bug))
        let remark = try json(tools.call("get_remark", ["id": "MA-3"]))
        #expect(remark["nature"] as? String == "bug" && remark["category"] == nil)
        let history = try #require(remark["history"] as? [[String: Any]])
        #expect(history.map { $0["nature"] as? String } == ["impression", "bug"])
    }

    @Test("list_remarks: statuses, other project, limit")
    func listRemarksOptions() throws {
        try capture((1...4).map { RemarkDraft(shape: .pin(x: 0.1, y: 0.1), note: "Remark \($0)") })
        try capture([], generalNote: "Shop remark", project: "SHOP")
        try store.setStatus(of: "MA-4", to: .discarded, by: .user)

        let discarded = try json(tools.call("list_remarks", ["status": ["discarded"]]))
        #expect((discarded["remarks"] as? [[String: Any]])?.map { $0["id"] as? String } == ["MA-4"])

        let single = try json(tools.call("list_remarks", ["status": "discarded"]))
        #expect((single["remarks"] as? [[String: Any]])?.count == 1)

        let shop = try json(tools.call("list_remarks", ["project": "shop", "status": ["all"]]))
        #expect(shop["project"] as? String == "SHOP")
        #expect(shop["project_source"] as? String == "named explicitly")
        #expect((shop["remarks"] as? [[String: Any]])?.map { $0["id"] as? String } == ["SHOP-1"])

        var limited = tools
        limited.listLimit = 2
        let page = try json(limited.call("list_remarks", ["status": ["all"]]))
        #expect((page["remarks"] as? [[String: Any]])?.count == 2)
        #expect(page["more"] as? Int == 2)

        #expect(errorText(tools.call("list_remarks", ["status": ["done"]]))
            == "status cannot be \"done\": use open, in_progress, needs_info, ready_for_review, validated, discarded, all.")
        #expect(errorText(tools.call("list_remarks", ["project": "NOPE"]))?.hasPrefix("Project not found: NOPE. Known projects: MA (MyApp, ") == true)
    }

    @Test("list_remarks outside any project says how to link one")
    func noProject() throws {
        let elsewhere = RetoucheTools(
            store: store, dataDirectory: tools.dataDirectory, workingDirectory: try folder.make("other")
        )
        let message = try #require(errorText(elsewhere.call("list_remarks", [:])))
        #expect(message.hasPrefix("No Retouche project for "))
        #expect(message.contains(".retouche.json"))
    }

    @Test("get_remark: text, pixels, history and the whole capture when nothing else was drawn")
    func getRemark() throws {
        try capture([
            RemarkDraft(shape: .rect(x: 0.25, y: 0.5, width: 0.5, height: 0.125), note: "The button sits on the field"),
        ], generalNote: "Sign-in screen")
        try store.setStatus(of: "MA-1", to: .inProgress, by: .claude)

        let result = tools.call("get_remark", ["id": "ma-1"])
        let output = try json(result)
        #expect(output["id"] as? String == "MA-1")
        #expect(output["status"] as? String == "in_progress")
        #expect(output["note"] as? String == "The button sits on the field")
        #expect(output["capture_note"] as? String == "Sign-in screen")
        let context = try #require(output["context"] as? [String: String])
        #expect(context == [
            "app": "Google Chrome", "bundle_id": "com.google.Chrome", "window_title": "Sign in",
            "url": "http://localhost:3000/login", "window": "1280×800 pt, scale 2",
        ])
        let shape = try #require(output["shape"] as? [String: Any])
        #expect(shape["type"] as? String == "rect")
        #expect(shape["px"] as? [String: Int] == ["x": 640, "y": 800, "w": 1280, "h": 200])
        let history = try #require(output["history"] as? [[String: Any]])
        #expect(history.map { $0["event"] as? String } == ["created", "status_change"])
        #expect(history[1]["by"] as? String == "claude")
        #expect(history[1]["from"] as? String == "open")
        #expect(history[1]["to"] as? String == "in_progress")

        let images = try #require(output["images"] as? [[String: Any]])
        #expect(images.map { $0["kind"] as? String } == ["capture"])
        #expect((images[0]["description"] as? String)?.contains("shape.px") == true)
        #expect(result.content.count == 3)
        guard case let .image(data, mimeType, _, _) = result.content[2] else {
            Issue.record("No image block")
            return
        }
        #expect(mimeType == "image/png")
        #expect(data == Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]))
    }

    @Test("get_remark: captures attached later come after the remark's images, named in the history")
    func attachments() throws {
        try capture([RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "Truncated title")])
        let id = UUID().uuidString.lowercased()
        let attached = try store.attachCapture(
            CaptureDraft(
                id: id, projectId: try #require(try store.project(key: "MA")?.id), context: CaptureContext(),
                windowWidth: 1280, windowHeight: 800, scale: 2, imagePath: CaptureFiles.original(captureId: id),
                remarks: [], createdAt: Date(timeIntervalSince1970: 1_797_507_720)  // 2026-12-17T11:42:00Z
            ),
            imageData: Data("attached".utf8), to: "MA-1", message: "Still cut", dataDirectory: tools.dataDirectory
        )

        let result = tools.call("get_remark", ["id": "MA-1"])
        let output = try json(result)
        let images = try #require(output["images"] as? [[String: Any]])
        #expect(images.map { $0["kind"] as? String } == ["capture", "attachment"])
        #expect((images[1]["description"] as? String)?.hasSuffix("Their comment: Still cut") == true)
        let history = try #require(output["history"] as? [[String: Any]])
        #expect(history.map { $0["event"] as? String } == ["created", "attachment"])
        #expect(history[1]["text"] as? String == "Still cut")
        #expect((history[1]["image"] as? String)?.hasSuffix(CaptureFiles.original(captureId: attached.capture.id)) == true)
        #expect(result.content.contains { $0.textValue == "Capture attached 2026-12-17T11:42:00Z: original.png" })
        #expect(result.content.contains {
            if case let .image(data, _, _, _) = $0 { return data == Data("attached".utf8) }
            return false
        })
    }

    @Test("get_remark: the close-up first, then the highlighted capture, when the app made them")
    func derivedImages() throws {
        let saved = try capture([
            RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "First"),
            RemarkDraft(shape: .arrow(fromX: 0.9, fromY: 0.9, toX: 0.5, toY: 0.25), note: "Second"),
        ])
        let id = saved.capture.id
        try folder.write(Data("crop".utf8), to: "data/\(CaptureFiles.crop(captureId: id, number: 2))")
        try folder.write(Data("focus".utf8), to: "data/\(CaptureFiles.focus(captureId: id, number: 2))")

        let result = tools.call("get_remark", ["id": "MA-2"])
        let output = try json(result)
        let images = try #require(output["images"] as? [[String: Any]])
        #expect(images.map { $0["kind"] as? String } == ["close_up", "capture"])
        #expect((images[0]["path"] as? String)?.hasSuffix("/crop-2.png") == true)
        #expect((output["shape"] as? [String: Any])?["px"] as? [String: Int] == ["x1": 2304, "y1": 1440, "x2": 1280, "y2": 400])
        #expect(Array(result.content.compactMap(\.textValue).dropFirst()) == ["Close-up: crop-2.png", "Whole capture: focus-2.png"])
    }

    @Test("get_remark: a large image is not sent, its path is; a missing one is said")
    func largeOrMissingImages() throws {
        try capture([], generalNote: "Whole window")
        var small = tools
        small.maxImageBytes = 4
        let large = small.call("get_remark", ["id": "MA-1"])
        let images = try #require(try json(large)["images"] as? [[String: Any]])
        #expect((images[0]["not_sent"] as? String)?.contains("Read tool") == true)
        #expect(large.content.count == 1)

        try capture([], generalNote: "No image", withImage: false)
        let missing = tools.call("get_remark", ["id": "MA-2"])
        #expect(try json(missing)["images"] as? [Any] != nil)
        #expect(missing.content.last?.textValue?.hasPrefix("No image found") == true)
    }

    @Test("set_status: Claude takes a remark and hands it over for review")
    func handOver() throws {
        try capture([], generalNote: "Too little contrast")
        let start = tools.call("set_status", ["id": "MA-1", "status": "in_progress"])
        #expect(start.content.first?.textValue == "MA-1: open → in_progress. Read it with get_remark.")
        let again = tools.call("set_status", ["id": "MA-1", "status": "in_progress"])
        #expect(again.content.first?.textValue == "MA-1 is already in_progress.")

        let done = tools.call("set_status", [
            "id": "MA-1", "status": "ready_for_review",
            "message": "Darker text on the sign-in button.\nCheck: open /login in dark mode.",
            "files": ["src/Login.tsx", "src/theme.css"], "commit": "abc1234",
        ])
        #expect(errorText(done) == nil)
        let event = try #require(try store.detail(of: "MA-1").events.last)
        #expect(event.author == .claude)
        #expect(event.toStatus == .readyForReview)
        #expect(event.files == ["src/Login.tsx", "src/theme.css"])
        #expect(event.commitSha == "abc1234")
    }

    @Test("set_status: refusals explain themselves")
    func refusals() throws {
        try capture([], generalNote: "Too little contrast")
        #expect(errorText(tools.call("set_status", ["id": "MA-1", "status": "validated"])) == "Only the user can set MA-1 to validated.")
        #expect(errorText(tools.call("set_status", ["id": "MA-1", "status": "ready_for_review", "message": "Done"]))
            == "Set MA-1 to in_progress first.")
        #expect(errorText(tools.call("set_status", ["id": "MA-1", "status": "done"]))
            == "status cannot be \"done\": use in_progress, needs_info, ready_for_review, open.")
        #expect(errorText(tools.call("set_status", ["id": "MA-1"])) == "Missing argument: status.")
        #expect(errorText(tools.call("set_status", ["id": "MA-99", "status": "in_progress"])) == "Remark not found: MA-99.")
        #expect(errorText(tools.call("set_status", ["id": "twelve", "status": "in_progress"]))
            == "\"twelve\" is not a remark ID: remark IDs look like MA-12.")

        _ = tools.call("set_status", ["id": "MA-1", "status": "in_progress"])
        #expect(errorText(tools.call("set_status", ["id": "MA-1", "status": "needs_info", "message": "  "]))
            == "A message is required to set MA-1 to needs_info: the question to ask.")
        #expect(errorText(tools.call("set_status", ["id": "MA-1", "status": "in_progress", "files": [1, 2]]))
            == "files must be text, or a list of texts.")
        #expect(try store.detail(of: "MA-1").item.remark.status == .inProgress)
    }

    @Test("add_comment keeps the status")
    func comment() throws {
        try capture([], generalNote: "Too little contrast")
        #expect(tools.call("add_comment", ["id": "ma-1", "message": "Same issue on /signup"]).content.first?.textValue
            == "Comment added to MA-1.")
        #expect(errorText(tools.call("add_comment", ["id": "MA-1"])) == "Missing argument: message.")
        let detail = try store.detail(of: "MA-1")
        #expect(detail.events.map(\.kind) == [.created, .comment])
        #expect(detail.item.remark.status == .open)
    }

    @Test("The working directory: --project-dir, then CLAUDE_PROJECT_DIR, then the current directory")
    func workingDirectory() {
        #expect(RetoucheServer.workingDirectory(
            arguments: ["retouche-mcp", "--project-dir", "/a"], environment: ["CLAUDE_PROJECT_DIR": "/b"]
        ).path == "/a")
        #expect(RetoucheServer.workingDirectory(
            arguments: ["retouche-mcp", "--project-dir=/a"], environment: [:]
        ).path == "/a")
        #expect(RetoucheServer.workingDirectory(
            arguments: ["retouche-mcp", "--project-dir", "${CLAUDE_PROJECT_DIR}"], environment: ["CLAUDE_PROJECT_DIR": "/b"]
        ).path == "/b")
        #expect(RetoucheServer.workingDirectory(arguments: ["retouche-mcp"], environment: [:]).path
            == URL(fileURLWithPath: FileManager.default.currentDirectoryPath).path)
    }
}

/// A temporary folder, deleted at the end of the test.
final class TemporaryFolder: Sendable {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("retouche-mcp-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    @discardableResult
    func make(_ path: String) throws -> URL {
        let directory = url.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    func write(_ data: Data, to path: String) throws {
        let file = url.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}
