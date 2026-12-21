import Foundation
import Testing
@testable import RetoucheCore

/// How a remark is sorted: bug or impression, category, priority.
@Suite("Triage")
struct TriageTests {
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

    private func remark(_ triage: RemarkTriage = RemarkTriage(), general: Bool = false) throws -> String {
        try a.saveCapture(CaptureDraft(
            projectId: a.project(key: "MA")!.id!, context: CaptureContext(), windowWidth: 100, windowHeight: 100,
            scale: 1, generalNote: general ? "Cramped" : nil, imagePath: "x.png",
            remarks: general ? [] : [RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "Cramped", triage: triage)],
            triage: triage, createdAt: at(1)
        )).remarks[0].id
    }

    private func send(_ from: RetoucheStore, _ to: RetoucheStore) throws {
        let pending = try from.pendingSyncChanges()
        try to.applySyncRecords(pending.compactMap { try from.syncRecord(for: $0.id) })
        try from.removePendingSyncChanges(pending)
    }

    @Test("A remark keeps how it was sorted when created, drawn or on the whole window", arguments: [true, false])
    func created(general: Bool) throws {
        let triage = RemarkTriage(nature: .impression, category: .layout, priority: .high)
        let id = try remark(triage, general: general)
        let detail = try a.detail(of: id)
        #expect(detail.item.remark.triage == triage)
        #expect(detail.events.map(\.triage) == [triage])
        #expect(try a.detail(of: try remark()).item.remark.triage == nil)
    }

    @Test("Changing it leaves an entry in the history, setting the same again none, and clearing it works")
    func changes() throws {
        let id = try remark(RemarkTriage(nature: .bug))
        let triage = RemarkTriage(nature: .impression, priority: .low)
        try a.setTriage(of: id, to: triage, at: at(5))
        try a.setTriage(of: id, to: triage, at: at(6))
        var detail = try a.detail(of: id)
        #expect(detail.events.map(\.kind) == [.created, .triage])
        #expect(detail.item.remark.triage == triage)
        #expect(detail.item.remark.updatedAt == at(5))
        #expect(detail.item.remark.status == .open)

        try a.setTriage(of: id, to: RemarkTriage(), at: at(7))
        detail = try a.detail(of: id)
        #expect(detail.item.remark.sorting.isEmpty)
        #expect(RemarkReplay.replay(detail.events, createdAt: at(1)).triage == RemarkTriage())
    }

    @Test("Two Macs that sort the same remark agree on the latest change")
    func syncs() throws {
        let id = try remark(RemarkTriage(nature: .bug))
        try send(a, b)
        #expect(try b.detail(of: id).item.remark.triage == RemarkTriage(nature: .bug))

        let latest = RemarkTriage(nature: .impression, priority: .high)
        try b.setTriage(of: id, to: latest, at: at(20))
        try a.setTriage(of: id, to: RemarkTriage(category: .text), at: at(10))
        try send(a, b)
        try send(b, a)
        #expect(try a.detail(of: id).item.remark.triage == latest)
        #expect(try b.detail(of: id).item.remark.triage == latest)
    }

    @Test("An event of a kind this version does not know waits rather than being lost")
    func laterVersion() throws {
        let id = try remark()
        try a.setTriage(of: id, to: RemarkTriage(nature: .bug), at: at(5))
        var records = try a.pendingSyncChanges().compactMap { try a.syncRecord(for: $0.id) }
        let index = try #require(records.firstIndex { $0.string("kind") == "triage" })
        let known = records[index]
        records[index].fields["kind"] = .string("from_the_future")

        let result = try b.applySyncRecords(records)
        #expect(result.waiting == 1 && result.discarded == 0)
        #expect(try b.detail(of: id).events.count == 1)
        // The same record, once this version knows its kind.
        #expect(try b.applySyncRecords([known]).waiting == 0)
        #expect(try b.detail(of: id).item.remark.triage?.nature == .bug)
    }

    @Test("A value from a later version counts as not set, the others stay")
    func unknownValue() throws {
        let json = Data(#"{"nature":"bug","category":"sound","priority":"high"}"#.utf8)
        #expect(try JSONDecoder().decode(RemarkTriage.self, from: json) == RemarkTriage(nature: .bug, priority: .high))
    }
}
