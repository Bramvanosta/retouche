import Foundation
import GRDB
import Testing
@testable import RetoucheCore

@Suite("Checklists")
struct ChecklistTests {
    let a: RetoucheStore
    let b: RetoucheStore
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        a = try RetoucheStore.inMemory()
        b = try RetoucheStore.inMemory()
        try a.createProject(key: "MA", name: "MyApp", createdAt: start)
        try a.setSyncEnabled(true)
        try b.setSyncEnabled(true)
    }

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func checklist() throws -> Checklist {
        try a.createChecklist(
            projectKey: "ma", title: " Invoices ", source: "main..HEAD",
            items: [
                ChecklistItem(text: "The total stays visible", how: "Narrow the window", url: "http://localhost:3000/invoices"),
                ChecklistItem(text: "Export works"), ChecklistItem(text: "  "),
            ],
            at: at(1)
        )
    }

    @discardableResult
    private func send(_ from: RetoucheStore, _ to: RetoucheStore) throws -> Int {
        let pending = try from.pendingSyncChanges()
        try to.applySyncRecords(pending.filter { !$0.isDeletion }.compactMap { try from.syncRecord(for: $0.id) })
        try from.removePendingSyncChanges(pending)
        return pending.count
    }

    @Test("A checklist keeps its items, without the blank ones, and needs one")
    func creates() throws {
        let made = try checklist()
        let read = try #require(try a.checklists(projectKey: "MA").first)
        #expect(read == made)
        #expect(read.title == "Invoices" && read.items.map(\.text) == ["The total stays visible", "Export works"])
        #expect(read.remaining == 2)
        #expect(throws: StoreError.emptyChecklist) { try a.createChecklist(projectKey: "MA", title: "X", items: []) }
        #expect(throws: StoreError.projectNotFound("NO")) {
            try a.createChecklist(projectKey: "NO", title: "X", items: [ChecklistItem(text: "x")])
        }
    }

    @Test("A failed item points to its remark; another result forgets it")
    func results() throws {
        let made = try checklist()
        let remark = try a.saveCapture(CaptureDraft(
            projectId: a.project(key: "MA")!.id!, context: CaptureContext(), windowWidth: 10, windowHeight: 10, scale: 1,
            generalNote: "Hidden", imagePath: "x.png", remarks: []
        )).remarks[0]
        var read = try a.setResult(.failed, item: made.items[0].id, in: made.id, remark: remark.id)
        #expect(read.items[0].remark == remark.remark.uuid && read.remaining == 1)
        #expect(try a.remark(uuid: remark.remark.uuid)?.id == "MA-1")
        read = try a.setResult(.failed, item: made.items[0].id, in: made.id)
        #expect(read.items[0].remark == remark.remark.uuid)
        read = try a.setResult(nil, item: made.items[0].id, in: made.id)
        #expect(read.items[0].result == nil && read.items[0].remark == nil && read.items[0].checkedAt != nil)
        #expect(throws: StoreError.checklistNotFound) { try a.setResult(.passed, item: "nope", in: made.id) }
    }

    @Test("Two Macs go through the same checklist: every result is kept, the latest for each item, and they settle")
    func merges() throws {
        let made = try checklist()
        try send(a, b)
        let (first, second) = (made.items[0].id, made.items[1].id)
        try a.setResult(.passed, item: first, in: made.id, at: at(10))
        try b.setResult(.failed, item: first, in: made.id, at: at(20))
        try b.setResult(.skipped, item: second, in: made.id, at: at(5))
        try a.setResult(.passed, item: second, in: made.id, at: at(30))
        try b.archiveChecklist(made.id, at: at(40))
        var rounds = 0
        while try send(a, b) + send(b, a) > 0 {
            rounds += 1
            try #require(rounds < 6, "The two Macs keep sending records")
        }
        for store in [a, b] {
            let read = try #require(try store.checklists(archived: true).first)
            #expect(read.items.map(\.result) == [.failed, .passed])
            #expect(read.archivedAt == at(40))
            #expect(try store.checklists().isEmpty)
        }
    }

    @Test("A checklist goes with its project, on both Macs, and does not come back")
    func deletion() throws {
        let made = try checklist()
        try send(a, b)
        try a.deleteProject(key: "MA", dataDirectory: FileManager.default.temporaryDirectory, at: at(100))
        #expect(try a.pendingSyncChanges().contains { $0.id == .checklist(made.id) && $0.isDeletion })
        try send(a, b)
        #expect(try b.checklists(archived: true).isEmpty)
    }

    @Test("An archive carries the checklists, under the key the project gets")
    func archives() throws {
        let made = try checklist()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("retouche-checklists-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("a.retouche")
        #expect(try a.exportArchive(to: url, dataDirectory: folder).format == 2)
        try b.importArchive(
            try RetoucheArchive(contentsOf: url), choices: [ImportChoice(key: "MA", targetKey: "MB")], dataDirectory: folder
        )
        #expect(try b.checklists(projectKey: "MB").map(\.id) == [made.id])
    }

    @Test("Updating reads iCloud from the start once, for what an older version left aside")
    func readsAgain() throws {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue, upTo: "v4-attachments")
        try queue.write { db in
            try db.execute(sql: "INSERT INTO sync_setting (key, value) VALUES ('enabled', x'01'), ('zoneChangeToken', x'02')")
        }
        let store = try RetoucheStore(writer: queue)
        #expect(try store.isSyncEnabled())
        #expect(try store.syncSetting("zoneChangeToken") == nil)
    }
}
