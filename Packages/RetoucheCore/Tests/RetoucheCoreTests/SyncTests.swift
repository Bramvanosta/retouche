import Foundation
import GRDB
import Testing
@testable import RetoucheCore

/// Two Macs, as two in-memory databases, and the records they send each other.
@Suite("iCloud sync")
struct SyncTests {
    let a: RetoucheStore
    let b: RetoucheStore
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        a = try RetoucheStore.inMemory()
        b = try RetoucheStore.inMemory()
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @discardableResult
    private func capture(on store: RetoucheStore, key: String = "MA", note: String, at date: Date) throws -> String {
        let project = try #require(try store.project(key: key))
        let id = UUID().uuidString.lowercased()
        return try store.saveCapture(CaptureDraft(
            id: id, projectId: project.id!, context: CaptureContext(appName: "Safari", url: "http://localhost:3000/"),
            windowWidth: 1280, windowHeight: 800, scale: 2, imagePath: CaptureFiles.original(captureId: id),
            remarks: [RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: note)], createdAt: date
        )).remarks[0].id
    }

    /// Sends what `from` has queued to `to`, as the sync engine would: the records saved, then
    /// the ones deleted, which `to` learns of as iCloud drops them. Returns how many records went.
    @discardableResult
    private func send(from: RetoucheStore, to: RetoucheStore) throws -> Int {
        try sendWithResult(from: from, to: to).count
    }

    private func sendWithResult(from: RetoucheStore, to: RetoucheStore) throws -> (count: Int, result: SyncApplyResult) {
        let pending = try from.pendingSyncChanges()
        let records = try pending.filter { !$0.isDeletion }.compactMap { try from.syncRecord(for: $0.id) }
        let deleted = pending.filter(\.isDeletion).map(\.id.recordName)
        try from.removePendingSyncChanges(pending)
        let result = try to.applySyncRecords(records)
        try to.forgetSyncRecords(deleted)
        return (records.count + deleted.count, result)
    }

    /// Sends both ways until nothing is left to send.
    private func converge() throws {
        for _ in 0..<10 {
            if try send(from: a, to: b) + send(from: b, to: a) == 0 { return }
        }
        Issue.record("The two Macs keep sending records")
    }

    private func notes(_ store: RetoucheStore) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try store.remarks().map { ($0.id, $0.remark.note) })
    }

    @Test("Nothing is queued while sync is off; turning it on queues everything")
    func queueFollowsTheSetting() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try capture(on: a, note: "Truncated title", at: at(1))
        #expect(try a.pendingSyncChanges().isEmpty)

        try a.setSyncEnabled(true)
        let names = try a.pendingSyncChanges().map(\.id.type)
        #expect(names == [.project, .capture, .remark, .event])

        try a.setSyncEnabled(false)
        #expect(try a.pendingSyncChanges().isEmpty)
        #expect(try a.isSyncEnabled() == false)
    }

    @Test("Every write queues the records it changes; the repository folder stays on this Mac")
    func writesQueueTheirRecords() throws {
        try a.setSyncEnabled(true)
        var project = try a.createProject(key: "MA", name: "MyApp", repoPath: "/repo/a", createdAt: at(0))
        try a.removePendingSyncChanges(try a.pendingSyncChanges())

        project.repoPath = "/elsewhere"
        project = try a.updateProject(project)
        #expect(try a.pendingSyncChanges().isEmpty)
        #expect(try a.syncRecord(for: .project("MA"))?.fields["repoPath"] == nil)

        project.name = "My App"
        try a.updateProject(project, at: at(5))
        #expect(try a.pendingSyncChanges().map(\.id) == [.project("MA")])

        let id = try capture(on: a, note: "Truncated title", at: at(10))
        try a.setStatus(of: id, to: .inProgress, by: .claude, at: at(11))
        try a.addComment(to: id, by: .claude, message: "Looking at the layout", at: at(12))
        #expect(try a.pendingSyncChanges().map(\.id.type) == [.project, .capture, .remark, .event, .event, .event])
    }

    @Test("A change made after the engine took a record is kept for the next send")
    func newerChangeSurvives() throws {
        try a.setSyncEnabled(true)
        var project = try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        let taken = try a.pendingSyncChanges()
        project.name = "Renamed"
        try a.updateProject(project, at: at(1))
        try a.removePendingSyncChanges(taken)
        #expect(try a.pendingSyncChanges().map(\.id) == [.project("MA")])
    }

    @Test("A capture made on one Mac shows on the other, and Claude's answer comes back")
    func roundTrip() throws {
        try a.setSyncEnabled(true)
        try b.setSyncEnabled(true)
        try a.createProject(key: "MA", name: "MyApp", repoPath: "/test-mac/myapp", createdAt: at(0))
        let id = try capture(on: a, note: "Truncated title", at: at(1))
        try converge()

        let received = try b.detail(of: id)
        #expect(received.item.remark.note == "Truncated title")
        #expect(received.item.remark.status == .open)
        #expect(received.capture.url == "http://localhost:3000/")
        #expect(received.events.map(\.kind) == [.created])
        #expect(try b.project(key: "MA")?.repoPath == nil)

        try b.setStatus(of: id, to: .inProgress, by: .claude, at: at(10))
        try b.setStatus(of: id, to: .needsInfo, by: .claude, message: "Which width?", at: at(11))
        try converge()

        let back = try a.detail(of: id)
        #expect(back.item.remark.status == .needsInfo)
        #expect(back.events.map(\.kind) == [.created, .statusChange, .statusChange])
        #expect(back.events.last?.body == "Which width?")
        #expect(try a.waitingCount() == 1)
        #expect(try a.project(key: "MA")?.repoPath == "/test-mac/myapp")
    }

    @Test("Two changes at once: the later one applies only if the rules still allow it")
    func concurrentStatusChanges() throws {
        try a.setSyncEnabled(true)
        try b.setSyncEnabled(true)
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        let id = try capture(on: a, note: "Truncated title", at: at(1))
        try converge()
        try b.setStatus(of: id, to: .inProgress, by: .claude, at: at(2))
        try converge()

        // You discard it on one Mac; a little later, Claude hands it over on the other.
        try a.setStatus(of: id, to: .discarded, by: .user, at: at(10))
        try b.setStatus(of: id, to: .readyForReview, by: .claude, message: "Fixed", at: at(11))
        try converge()

        for store in [a, b] {
            let detail = try store.detail(of: id)
            #expect(detail.item.remark.status == .discarded)
            #expect(detail.item.remark.closedAt == at(10))
            #expect(detail.events.filter(\.overridden).map(\.toStatus) == [.readyForReview])
        }
    }

    @Test("Two remarks with the same number: the first one keeps it, the other takes the next one")
    func numberCollision() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try b.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try capture(on: a, note: "From the test Mac", at: at(1))
        try capture(on: b, note: "From the dev Mac", at: at(2))
        try a.setSyncEnabled(true)
        try b.setSyncEnabled(true)
        try converge()

        for store in [a, b] {
            #expect(try notes(store) == ["MA-1": "From the test Mac", "MA-2": "From the dev Mac"])
            let renumbered = try store.detail(of: "MA-2").events.filter { $0.kind == .renumbered }
            #expect(renumbered.map(\.body) == ["MA-1"])
            #expect(try store.project(key: "MA")?.remarkCounter == 2)
        }

        // The next capture takes a free number.
        #expect(try capture(on: b, note: "Next one", at: at(3)) == "MA-3")
    }

    @Test("A remark sent before its capture waits for it")
    func outOfOrder() throws {
        try a.setSyncEnabled(true)
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        let id = try capture(on: a, note: "Truncated title", at: at(1))
        let records = try a.pendingSyncChanges().compactMap { try a.syncRecord(for: $0.id) }

        let events = records.filter { $0.id.type != .capture && $0.id.type != .project }
        #expect(try b.applySyncRecords(events).waiting == 2)
        #expect(try b.remarks().isEmpty)

        let result = try b.applySyncRecords(records.filter { $0.id.type == .capture || $0.id.type == .project })
        #expect(result.waiting == 0)
        #expect(result.capturesToRender.count == 1)
        #expect(try b.detail(of: id).events.count == 1)
    }

    @Test("A project's name and rules follow the latest change")
    func projectLatestChangeWins() throws {
        try a.setSyncEnabled(true)
        try b.setSyncEnabled(true)
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try converge()

        var onA = try #require(try a.project(key: "MA"))
        var onB = try #require(try b.project(key: "MA"))
        onA.name = "Older name"
        try a.updateProject(onA, at: at(5))
        onB.name = "Newer name"
        onB.rules = [.url("localhost:3000")]
        try b.updateProject(onB, at: at(6))
        try converge()

        for store in [a, b] {
            let project = try #require(try store.project(key: "MA"))
            #expect(project.name == "Newer name")
            #expect(project.rules == [.url("localhost:3000")])
        }
    }

    @Test("A database from 0.1 gets the IDs sync needs")
    func migrationFromV1() throws {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: "v1")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO project (id, key, name, rules, remark_counter, created_at) VALUES (1, 'MA', 'MyApp', '[]', 2, '2026-12-01 10:00:00.000');
                INSERT INTO capture (id, project_id, created_at, window_width, window_height, scale, image_path)
                    VALUES ('c1', 1, '2026-12-01 10:00:00.000', 1280, 800, 2, 'captures/c1/original.png');
                INSERT INTO remark (id, project_id, sequence, capture_id, number, shape, note, status, created_at, updated_at)
                    VALUES (1, 1, 1, 'c1', 1, '{"type":"window"}', 'One', 'open', '2026-12-01 10:00:00.000', '2026-12-01 10:00:00.000'),
                           (2, 1, 2, 'c1', 2, '{"type":"window"}', 'Two', 'open', '2026-12-01 10:00:00.000', '2026-12-01 10:00:00.000');
                INSERT INTO remark_event (remark_id, author, kind, to_status, created_at)
                    VALUES (1, 'user', 'created', 'open', '2026-12-01 10:00:00.000'), (2, 'user', 'created', 'open', '2026-12-01 10:00:00.000');
                """)
        }
        let store = try RetoucheStore(writer: queue)
        let remarks = try store.remarks().map(\.remark)
        #expect(Set(remarks.map(\.uuid)).count == 2)
        #expect(try store.project(key: "MA")?.updatedAt == store.project(key: "MA")?.createdAt)
        let events = try store.detail(of: "MA-2").events
        #expect(events.count == 1 && events[0].uuid.count == 36 && !events[0].overridden)
    }

    @Test("Record names and values round-trip")
    func recordNames() throws {
        let id = SyncRecordID.event("renumber-1a2b-13")
        #expect(id.recordName == "RemarkEvent-renumber-1a2b-13")
        #expect(SyncRecordID(recordName: id.recordName) == id)
        #expect(SyncRecordID(recordName: "Project-MA") == .project("MA"))
        #expect(SyncRecordID(recordName: "Unknown-1") == nil)
        #expect(SyncRecordID(recordName: "Remark-") == nil)
    }

    @Test("The status follows the history, in date order, on every Mac")
    func replay() {
        func event(_ uuid: String, _ kind: EventKind, _ to: RemarkStatus?, by author: Author, at seconds: TimeInterval) -> RemarkEvent {
            var event = RemarkEvent(
                id: nil, remarkId: 1, author: author, kind: kind, body: nil, fromStatus: nil, toStatus: to,
                files: nil, commitSha: nil, createdAt: at(seconds)
            )
            event.uuid = uuid
            return event
        }
        let events = [
            event("e", .statusChange, .validated, by: .user, at: 4),
            event("a", .created, .open, by: .user, at: 0),
            event("c", .statusChange, .readyForReview, by: .claude, at: 2),
            event("b", .statusChange, .inProgress, by: .claude, at: 1),
            event("d", .comment, nil, by: .claude, at: 3),
            event("f", .statusChange, .open, by: .claude, at: 5),
        ]
        let outcome = RemarkReplay.replay(events, createdAt: at(0))
        #expect(outcome.status == .validated)
        #expect(outcome.closedAt == at(4))
        #expect(outcome.updatedAt == at(5))
        #expect(outcome.overridden == ["f"])
        #expect(RemarkReplay.replay(events.reversed(), createdAt: at(0)) == outcome)
    }

    // MARK: - Deleting a project

    private func dataFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("retouche-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func captureFolder(_ store: RetoucheStore, remark id: String, in folder: URL) throws -> URL {
        let captureId = try #require(try store.remarks().first { $0.id == id }).remark.captureId
        let url = folder.appendingPathComponent(CaptureFiles.folder(captureId: captureId))
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Deleting a project deletes its captures, their images, its remarks and their history; the other projects stay")
    func deletingAProject() throws {
        let folder = try dataFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try a.createProject(key: "OT", name: "Other", createdAt: at(0))
        let first = try capture(on: a, note: "Truncated title", at: at(1))
        try a.addComment(to: first, by: .user, message: "Still there")
        let kept = try capture(on: a, key: "OT", note: "Kept", at: at(2))
        let gone = try captureFolder(a, remark: first, in: folder)
        let stays = try captureFolder(a, remark: kept, in: folder)

        try a.deleteProject(key: "ma", dataDirectory: folder, at: at(10))

        #expect(try a.project(key: "MA") == nil)
        #expect(try a.remarks().map(\.id) == ["OT-1"])
        #expect(try a.writer.read { db in try RemarkEvent.fetchCount(db) } == 1)
        #expect(!FileManager.default.fileExists(atPath: gone.path))
        #expect(FileManager.default.fileExists(atPath: stays.path))
        // Sync is off: nothing to send, but the deletion is kept for when it is turned on.
        #expect(try a.pendingSyncChanges().isEmpty)
        #expect(throws: StoreError.projectNotFound("NOPE")) { try a.deleteProject(key: "NOPE", dataDirectory: folder) }

        try a.setSyncEnabled(true)
        let pending = try a.pendingSyncChanges()
        let deletions: [String] = pending.filter(\.isDeletion).map(\.id.type.rawValue).sorted()
        let expected: [String] = [SyncRecordType.capture, .remark, .event, .event].map(\.rawValue).sorted()
        #expect(deletions == expected)
        #expect(pending.contains { $0.id == .project("MA") && !$0.isDeletion })
    }

    @Test("A deletion travels: the other Mac deletes the project and its images, and iCloud keeps only the date")
    func deletionTravels() throws {
        try a.setSyncEnabled(true)
        try b.setSyncEnabled(true)
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        let id = try capture(on: a, note: "Truncated title", at: at(1))
        try converge()
        try b.addComment(to: id, by: .user, message: "From B")
        try converge()
        let captureId = try #require(try b.remarks().first).remark.captureId

        try a.deleteProject(key: "MA", dataDirectory: try dataFolder(), at: at(100))
        let tombstone = try #require(try a.syncRecord(for: .project("MA")))
        #expect(tombstone.date("deletedAt") == at(100))
        #expect(tombstone.string("name") == nil)
        #expect(try a.pendingSyncChanges().filter(\.isDeletion).count == 4)

        let (_, result) = try sendWithResult(from: a, to: b)
        #expect(result.deletedCaptures == [captureId])
        #expect(try b.project(key: "MA") == nil)
        #expect(try b.remarks().isEmpty)
        try converge()
        #expect(try a.project(key: "MA") == nil)
    }

    @Test("A remark made before the deletion, on a Mac that did not know of it yet, does not come back")
    func lateRecordsStayDeleted() throws {
        for aFirst in [true, false] {
            let a = try RetoucheStore.inMemory(), b = try RetoucheStore.inMemory()
            try a.setSyncEnabled(true)
            try b.setSyncEnabled(true)
            try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
            try capture(on: a, note: "Truncated title", at: at(1))
            for _ in 0..<3 { try send(from: a, to: b); try send(from: b, to: a) }

            // B, offline, captures; A deletes the project afterwards.
            try capture(on: b, note: "Made offline", at: at(50))
            try a.deleteProject(key: "MA", dataDirectory: try dataFolder(), at: at(100))

            if aFirst {
                try send(from: a, to: b)
            } else {
                // A drops B's late remark at once, rather than keep it waiting for its project,
                // and has iCloud drop it too.
                try send(from: b, to: a)
                #expect(try a.applySyncRecords([]).waiting == 0)
                #expect(try a.pendingSyncChanges().filter(\.isDeletion).map(\.id.type).contains(.capture))
            }
            for _ in 0..<5 { try send(from: a, to: b); try send(from: b, to: a) }
            for store in [a, b] {
                #expect(try store.project(key: "MA") == nil, "A first: \(aFirst)")
                #expect(try store.remarks().isEmpty, "A first: \(aFirst)")
                #expect(try store.applySyncRecords([]).waiting == 0, "A first: \(aFirst)")
            }
            let left = try a.pendingSyncChanges().count + b.pendingSyncChanges().count
            #expect(left == 0, "A first: \(aFirst)")
        }
    }

    @Test("A project made again with the same key is a new one, on every Mac")
    func sameKeyAgain() throws {
        try a.setSyncEnabled(true)
        try b.setSyncEnabled(true)
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try capture(on: a, note: "Old remark", at: at(1))
        try converge()
        try a.deleteProject(key: "MA", dataDirectory: try dataFolder(), at: at(100))
        try converge()

        try b.createProject(key: "MA", name: "MyApp again", createdAt: at(200))
        let id = try capture(on: b, note: "New remark", at: at(201))
        #expect(id == "MA-1")
        try converge()
        for store in [a, b] {
            #expect(try store.project(key: "MA")?.name == "MyApp again")
            #expect(try notes(store) == ["MA-1": "New remark"])
        }
        // The record keeps the deletion, for a Mac that still has the old project.
        #expect(try b.syncRecord(for: .project("MA"))?.date("deletedAt") == at(100))
    }
}
