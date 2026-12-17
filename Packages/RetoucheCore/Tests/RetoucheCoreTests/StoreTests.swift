import Foundation
import GRDB
import Testing
@testable import RetoucheCore

@Suite("Database")
struct StoreTests {
    let store: RetoucheStore
    let project: Project

    init() throws {
        store = try RetoucheStore.inMemory()
        project = try store.createProject(
            key: "ma", name: "MyApp", repoPath: "/Users/me/code/myapp", rules: [.url("localhost:3000")]
        )
    }

    private func draft(_ remarks: [RemarkDraft], generalNote: String? = nil, projectId: Int64? = nil) -> CaptureDraft {
        let id = UUID().uuidString.lowercased()
        return CaptureDraft(
            id: id,
            projectId: projectId ?? project.id!,
            context: CaptureContext(
                appName: "Google Chrome", bundleId: "com.google.Chrome",
                windowTitle: "Sign in", url: "http://localhost:3000/login"
            ),
            windowWidth: 1280, windowHeight: 800, scale: 2,
            generalNote: generalNote,
            imagePath: "captures/\(id)/original.png",
            remarks: remarks
        )
    }

    /// Saves a capture with a single remark and returns its readable ID.
    private func saveOne(_ note: String = "The button sits too close to the field") throws -> String {
        let remark = RemarkDraft(shape: .rect(x: 0.1, y: 0.1, width: 0.2, height: 0.1), note: note)
        return try store.saveCapture(draft([remark])).remarks[0].id
    }

    @Test("Project keys")
    func projectKeys() throws {
        #expect(project.key == "MA")
        #expect(try store.project(key: "ma")?.name == "MyApp")
        #expect(throws: StoreError.duplicateProjectKey("MA")) { try store.createProject(key: "Ma", name: "Duplicate") }
        #expect(throws: StoreError.invalidProjectKey("1A")) { try store.createProject(key: "1a", name: "Digit") }
        #expect(throws: StoreError.invalidProjectKey("TOOLONG")) { try store.createProject(key: "toolong", name: "Long") }
        #expect(throws: RuleError.invalidRegex("([")) {
            try store.createProject(key: "RX", name: "Regex", rules: [.title("([")])
        }
    }

    @Test("A capture with three shapes creates three numbered remarks")
    func saveCaptureWithShapes() throws {
        let saved = try store.saveCapture(draft([
            RemarkDraft(shape: .rect(x: 0.1, y: 0.6, width: 0.3, height: 0.1), note: "Spacing too tight"),
            RemarkDraft(shape: .arrow(fromX: 0.8, fromY: 0.9, toX: 0.5, toY: 0.7), note: "  Hover does nothing  "),
            RemarkDraft(shape: .pin(x: 0.9, y: 0.1), note: "Blurry icon"),
        ], generalNote: "Sign-in screen, dark theme"))

        #expect(saved.remarks.map(\.id) == ["MA-1", "MA-2", "MA-3"])
        #expect(saved.remarks.map(\.remark.number) == [1, 2, 3])
        #expect(saved.remarks.allSatisfy { $0.remark.status == .open })
        #expect(saved.remarks[1].remark.note == "Hover does nothing")
        #expect(saved.capture.generalNote == "Sign-in screen, dark theme")

        let next = try store.saveCapture(draft([RemarkDraft(shape: .pin(x: 0.2, y: 0.2), note: "One more")]))
        #expect(next.remarks.map(\.id) == ["MA-4"])
        #expect(next.remarks[0].remark.number == 1)
        #expect(try store.project(key: "MA")?.remarkCounter == 4)

        let detail = try store.detail(of: "MA-2")
        #expect(detail.capture.id == saved.capture.id)
        #expect(detail.capture.context.url == "http://localhost:3000/login")
        #expect(detail.item.remark.shape == .arrow(fromX: 0.8, fromY: 0.9, toX: 0.5, toY: 0.7))
        #expect(detail.events.map(\.kind) == [.created])
    }

    @Test("A capture without shapes targets the whole window")
    func captureWithoutShape() throws {
        let saved = try store.saveCapture(draft([], generalNote: "The whole screen lacks contrast"))
        #expect(saved.remarks.count == 1)
        #expect(saved.remarks[0].remark.shape == .window)
        #expect(saved.remarks[0].remark.note == "The whole screen lacks contrast")
    }

    @Test("An invalid capture saves nothing")
    func invalidCapturesAreRefused() throws {
        let valid = RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "Fine")
        #expect(throws: StoreError.emptyNote(number: 1)) { try store.saveCapture(draft([])) }
        #expect(throws: StoreError.emptyNote(number: 2)) {
            try store.saveCapture(draft([valid, RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: " ")]))
        }
        #expect(throws: StoreError.invalidShape(number: 1)) {
            try store.saveCapture(draft([RemarkDraft(shape: .pin(x: 2, y: 0), note: "Out of frame")]))
        }
        #expect(throws: StoreError.projectNotFound("999")) { try store.saveCapture(draft([valid], projectId: 999)) }
        #expect(try store.remarks().isEmpty)
        #expect(try store.project(key: "MA")?.remarkCounter == 0)
    }

    @Test("Full cycle: Claude fixes, the user validates")
    func fullCycle() throws {
        let id = try saveOne()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try store.setStatus(of: id, to: .inProgress, by: .claude, at: start)
        try store.setStatus(
            of: id, to: .readyForReview, by: .claude,
            message: "Added a 16 px margin. Check on /login.",
            files: ["src/Login.tsx", ""], commitSha: "abc1234", at: start + 60
        )
        let validated = try store.setStatus(of: id.lowercased(), to: .validated, by: .user, at: start + 120)
        #expect(validated.remark.status == .validated)
        #expect(validated.remark.closedAt == start + 120)

        let events = try store.detail(of: id).events
        #expect(events.map(\.kind) == [.created, .statusChange, .statusChange, .statusChange])
        #expect(events.map(\.author) == [.user, .claude, .claude, .user])
        #expect(events[2].body == "Added a 16 px margin. Check on /login.")
        #expect(events[2].files == ["src/Login.tsx"])
        #expect(events[2].commitSha == "abc1234")
        #expect(events[3].fromStatus == .readyForReview)
        #expect(events[3].toStatus == .validated)
    }

    @Test("Claude cannot validate: the status does not change")
    func claudeCannotValidate() throws {
        let id = try saveOne()
        try store.setStatus(of: id, to: .inProgress, by: .claude)
        try store.setStatus(of: id, to: .readyForReview, by: .claude, message: "Done")
        #expect(throws: TransitionError.notAllowed(remark: "MA-1", from: .readyForReview, to: .validated, by: .claude)) {
            try store.setStatus(of: id, to: .validated, by: .claude)
        }
        let detail = try store.detail(of: id)
        #expect(detail.item.remark.status == .readyForReview)
        #expect(detail.events.count == 3)
    }

    @Test("Question, answer, then reopening a validated remark")
    func questionAndReopen() throws {
        let id = try saveOne()
        try store.setStatus(of: id, to: .inProgress, by: .claude)
        try store.setStatus(of: id, to: .needsInfo, by: .claude, message: "Which spacing: 8 or 16 px?")
        #expect(throws: TransitionError.messageRequired(remark: "MA-1", from: .needsInfo, to: .open, by: .user)) {
            try store.setStatus(of: id, to: .open, by: .user)
        }
        try store.setStatus(of: id, to: .open, by: .user, message: "16 px")
        try store.setStatus(of: id, to: .inProgress, by: .claude)
        try store.setStatus(of: id, to: .readyForReview, by: .claude, message: "Now 16 px")
        try store.setStatus(of: id, to: .validated, by: .user)
        let reopened = try store.setStatus(of: id, to: .open, by: .user, message: "It regressed")
        #expect(reopened.remark.status == .open)
        #expect(reopened.remark.closedAt == nil)
    }

    @Test("Resuming a remark in progress changes nothing")
    func resumeInProgress() throws {
        let id = try saveOne()
        try store.setStatus(of: id, to: .inProgress, by: .claude)
        let before = try store.lastEventID()
        try store.setStatus(of: id, to: .inProgress, by: .claude)
        #expect(try store.lastEventID() == before)
    }

    @Test("Comments")
    func comments() throws {
        let id = try saveOne()
        let before = try store.lastEventID()
        let event = try store.addComment(to: id, by: .claude, message: "Also checking the dark theme")
        #expect(event.kind == .comment)
        #expect(try store.lastEventID() > before)
        #expect(try store.detail(of: id).item.remark.status == .open)
        #expect(throws: StoreError.emptyMessage) { try store.addComment(to: id, by: .user, message: "  ") }
    }

    @Test("Lists and counts")
    func listingAndCounts() throws {
        let first = try saveOne("One")
        _ = try saveOne("Two")
        let shop = try store.createProject(key: "SHOP", name: "Shop")
        try store.saveCapture(CaptureDraft(
            projectId: shop.id!, context: CaptureContext(bundleId: "com.example.shop"),
            windowWidth: 390, windowHeight: 844, scale: 3, imagePath: "captures/x/original.png",
            remarks: [RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "Three")]
        ))
        try store.setStatus(of: first, to: .inProgress, by: .claude)

        #expect(try store.remarks().map(\.id) == ["MA-1", "MA-2", "SHOP-1"])
        #expect(try store.remarks(projectKey: "ma").map(\.id) == ["MA-1", "MA-2"])
        #expect(try store.remarks(projectKey: "MA", statuses: [.open]).map(\.id) == ["MA-2"])
        #expect(try store.remarks(statuses: [.open, .inProgress], limit: 1).map(\.id) == ["MA-1"])
        #expect(throws: StoreError.projectNotFound("NOPE")) { try store.remarks(projectKey: "nope") }

        let counts = try store.statusCounts(projectKey: "MA")
        #expect(counts[.open] == 1)
        #expect(counts[.inProgress] == 1)
        #expect(counts[.validated] == 0)
    }

    @Test("Summaries carry the capture and the number of comments")
    func summaries() throws {
        let first = try saveOne("One")
        let second = try saveOne("Two")
        try store.addComment(to: first, by: .user, message: "Also on mobile")
        try store.addComment(to: first, by: .claude, message: "Looking at the layout")
        try store.setStatus(of: first, to: .inProgress, by: .claude, message: "Starting")

        let all = try store.summaries(projectKey: "MA")
        #expect(all.map(\.id) == [first, second])
        #expect(all.map(\.commentCount) == [2, 0])
        #expect(all[0].capture.url == "http://localhost:3000/login")
        #expect(try store.summaries(projectKey: "MA", statuses: [.open]).map(\.id) == [second])
        #expect(try store.summaries(projectKey: "MA", statuses: [.validated]).isEmpty)
    }

    @Test("The project of a working directory")
    func resolveProjectFromDirectory() throws {
        let inside = URL(fileURLWithPath: "/Users/me/code/myapp/src/components")
        let resolved = try store.resolveProject(explicit: nil, directory: inside)
        #expect(resolved.project.key == "MA")
        #expect(resolved.source == .repository(path: "/Users/me/code/myapp"))
        #expect(try store.resolveProject(explicit: "ma", directory: nil).source == .explicit)
    }

    @Test("Remark IDs")
    func remarkIDs() {
        #expect(RemarkID("ma-12")?.description == "MA-12")
        #expect(RemarkID(" SHOP2-3 ")?.description == "SHOP2-3")
        for bad in ["MA", "MA-", "MA-0", "MA-x", "-3", "1A-3", "MA-12-3"] {
            #expect(RemarkID(bad) == nil, "\(bad)")
        }
        #expect(throws: StoreError.invalidRemarkID("MA")) { try store.detail(of: "MA") }
        #expect(throws: StoreError.remarkNotFound("MA-99")) { try store.detail(of: "MA-99") }
    }

    @Test("A capture's project comes from the saved rules")
    func matchProjectUsesStoredRules() throws {
        #expect(try store.matchProject(for: CaptureContext(url: "http://localhost:3000/login"))?.projectId == project.id)
        #expect(try store.matchProject(for: CaptureContext(url: "http://localhost:4000/")) == nil)
    }

    @Test("Editing a project keeps its key and counter")
    func updateProjectKeepsKeyAndCounter() throws {
        _ = try saveOne()
        var edited = project
        edited.key = "ZZ"
        edited.name = "My App"
        edited.rules = [.bundleId("com.example.myapp")]
        edited.remarkCounter = 0
        let saved = try store.updateProject(edited)
        #expect(saved.key == "MA")
        #expect(saved.name == "My App")
        #expect(saved.remarkCounter == 1)
        #expect(saved.rules == [.bundleId("com.example.myapp")])
    }

    @Test("Columns stay readable outside Swift")
    func rawColumns() throws {
        _ = try saveOne()
        let (status, shape, rules) = try store.writer.read { db in
            let remark = try Row.fetchOne(db, sql: "SELECT status, shape FROM remark")!
            let rules = try String.fetchOne(db, sql: "SELECT rules FROM project")!
            return (remark["status"] as String, remark["shape"] as String, rules)
        }
        #expect(status == "open")
        #expect(shape.contains(#""type":"rect""#))
        #expect(rules.contains(#""type":"url""#))
    }
}

@Suite("On-disk database")
struct DiskStoreTests {
    @Test("Two connections, like the app and the MCP server, see the same data")
    func twoConnections() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("retouche.sqlite").path

        let app = try RetoucheStore(path: path)
        let project = try app.createProject(key: "MA", name: "MyApp", rules: [.url("localhost:3000/*")])
        let saved = try app.saveCapture(CaptureDraft(
            projectId: project.id!, context: CaptureContext(url: "http://localhost:3000/"),
            windowWidth: 1280, windowHeight: 800, scale: 2, imagePath: "captures/a/original.png",
            remarks: [RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "Truncated title")]
        ))

        let mcp = try RetoucheStore(path: path)
        try mcp.setStatus(of: saved.remarks[0].id, to: .inProgress, by: .claude)
        #expect(try app.detail(of: "MA-1").item.remark.status == .inProgress)
        #expect(try mcp.projects().first?.rules == [.url("localhost:3000/*")])

        let journalMode = try app.writer.read { db in try String.fetchOne(db, sql: "PRAGMA journal_mode") }
        #expect(journalMode == "wal")
    }
}
