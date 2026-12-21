import Foundation
import GRDB
import Testing
@testable import RetoucheCore

/// Two Macs on different iCloud accounts, as two in-memory databases with their data folders,
/// and archives carried from one to the other.
@Suite("Archives")
struct ArchiveTests {
    let a: RetoucheStore
    let b: RetoucheStore
    let folder: URL
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        a = try RetoucheStore.inMemory()
        b = try RetoucheStore.inMemory()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("retouche-archives-\(UUID().uuidString)")
        for name in ["a", "b", "archives"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(name), withIntermediateDirectories: true)
        }
    }

    private var dataA: URL { folder.appendingPathComponent("a") }
    private var dataB: URL { folder.appendingPathComponent("b") }
    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private func data(_ store: RetoucheStore) -> URL { store === a ? dataA : dataB }

    /// A capture with one pin remark per note, its image written in the store's data folder.
    @discardableResult
    private func capture(on store: RetoucheStore, key: String = "MA", notes: [String], at date: Date) throws -> [String] {
        let project = try #require(try store.project(key: key))
        let id = UUID().uuidString.lowercased()
        return try store.saveCapture(
            CaptureDraft(
                id: id, projectId: project.id!, context: CaptureContext(appName: "Safari"),
                windowWidth: 1280, windowHeight: 800, scale: 2, imagePath: CaptureFiles.original(captureId: id),
                remarks: notes.map { RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: $0) }, createdAt: date
            ),
            imageData: Data("image of \(id)".utf8),
            dataDirectory: data(store)
        ).remarks.map(\.id)
    }

    private func carry(from: RetoucheStore, keys: [String]? = nil, choices: [ImportChoice]? = nil) throws -> ImportResult {
        let url = folder.appendingPathComponent("archives/\(UUID().uuidString).retouche")
        try from.exportArchive(to: url, projectKeys: keys, dataDirectory: data(from), at: at(1000))
        let archive = try RetoucheArchive(contentsOf: url)
        let to = from === a ? b : a
        return try to.importArchive(
            archive,
            choices: choices ?? archive.manifest.projects.map { ImportChoice(key: $0.key) },
            dataDirectory: data(to)
        )
    }

    private func notes(_ store: RetoucheStore) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try store.remarks().map { ($0.id, $0.remark.note) })
    }

    @Test("An archive carries projects, captures with their images, remarks and their history")
    func roundTrip() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        let ids = try capture(on: a, notes: ["Truncated title", "Wrong color"], at: at(1))
        try a.setStatus(of: ids[0], to: .inProgress, by: .claude, at: at(2))
        try a.setStatus(of: ids[0], to: .readyForReview, by: .claude, message: "Fixed", files: ["App.swift"], at: at(3))

        let result = try carry(from: a)

        #expect(result.projectsCreated == ["MA"])
        #expect(result.remarksAdded == 2)
        #expect(try b.project(key: "MA")?.name == "MyApp")
        #expect(try notes(b) == ["MA-1": "Truncated title", "MA-2": "Wrong color"])
        #expect(try b.detail(of: "MA-1").item.remark.status == .readyForReview)
        let captureId = try #require(try b.remarks().first).remark.captureId
        let image = dataB.appendingPathComponent(CaptureFiles.original(captureId: captureId))
        #expect(try Data(contentsOf: image) == Data("image of \(captureId)".utf8))
    }

    @Test("An archive can hold one project; importing it twice changes nothing the second time")
    func oneProjectAndIdempotence() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try a.createProject(key: "OT", name: "Other", createdAt: at(0))
        try capture(on: a, notes: ["One"], at: at(1))
        try capture(on: a, key: "OT", notes: ["Elsewhere"], at: at(2))

        let first = try carry(from: a, keys: ["ma"])
        #expect(first.remarksAdded == 1)
        #expect(try b.project(key: "OT") == nil)

        let again = try carry(from: a, keys: ["MA"])
        #expect(again.remarksAdded == 0)
        #expect(again.remarksAlreadyHere == 1)
        #expect(again.projectsCreated.isEmpty)
        #expect(try b.remarks().count == 1)
        #expect(try b.writer.read { db in try RemarkEvent.fetchCount(db) } == 1)
        #expect(try b.applySyncRecords([]).waiting == 0)
    }

    @Test("A remark here keeps its number and the project its name: an imported remark takes the next number")
    func neverOverwrites() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try b.createProject(key: "MA", name: "Mine", createdAt: at(5))
        // A's remark is older: sync would give it MA-1. An import does not.
        try capture(on: a, notes: ["From A"], at: at(10))
        try capture(on: b, notes: ["From B"], at: at(20))
        // Renamed on A after B named its own: sync would take A's name. An import does not.
        var renamed = try #require(try a.project(key: "MA"))
        renamed.name = "Renamed on A"
        try a.updateProject(renamed, at: at(30))

        let result = try carry(from: a)

        #expect(try notes(b) == ["MA-1": "From B", "MA-2": "From A"])
        #expect(result.renumbered == ["MA-1": "MA-2"])
        #expect(try b.project(key: "MA")?.name == "Mine")
        // The history keeps the ID the remark had on the other Mac.
        let events = try b.detail(of: "MA-2").events
        #expect(events.contains { $0.kind == .renumbered && $0.body == "MA-1" })

        // Imported again, it stays MA-2.
        try carry(from: a)
        #expect(try notes(b) == ["MA-1": "From B", "MA-2": "From A"])
    }

    @Test("A remark both Macs have gets the history it lacks, and its status follows")
    func historyMerges() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        let id = try capture(on: a, notes: ["Truncated title"], at: at(1))[0]
        try carry(from: a)

        try a.setStatus(of: id, to: .inProgress, by: .claude, at: at(10))
        try a.setStatus(of: id, to: .readyForReview, by: .claude, message: "Fixed", at: at(11))
        try b.addComment(to: id, by: .user, message: "Seen on B", at: at(12))

        let result = try carry(from: a)
        #expect(result.remarksAlreadyHere == 1)
        let detail = try b.detail(of: id)
        #expect(detail.item.remark.status == .readyForReview)
        #expect(detail.events.compactMap(\.body).contains("Seen on B"))
        #expect(detail.events.compactMap(\.body).contains("Fixed"))

        // And back: A gets B's comment.
        try carry(from: b)
        #expect(try a.detail(of: id).events.compactMap(\.body).contains("Seen on B"))
    }

    @Test("A project imported under another key stays apart from the one with its key here")
    func anotherKey() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try b.createProject(key: "MA", name: "Unrelated", createdAt: at(0))
        try capture(on: a, notes: ["From A"], at: at(1))
        try capture(on: b, notes: ["From B"], at: at(2))

        let result = try carry(from: a, choices: [ImportChoice(key: "MA", targetKey: "ma2")])

        #expect(result.projectsCreated == ["MA2"])
        #expect(try b.project(key: "MA2")?.name == "MyApp")
        #expect(try notes(b) == ["MA-1": "From B", "MA2-1": "From A"])
        #expect(throws: StoreError.invalidProjectKey("M A")) {
            try carry(from: a, choices: [ImportChoice(key: "MA", targetKey: "m a")])
        }
    }

    @Test("A project deleted here does not come back with its old remarks, and leaves nothing behind")
    func deletedHereStaysDeleted() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try capture(on: a, notes: ["Old"], at: at(1))
        try carry(from: a)
        try b.deleteProject(key: "MA", dataDirectory: dataB, at: at(100))

        let url = folder.appendingPathComponent("archives/again.retouche")
        try a.exportArchive(to: url, dataDirectory: dataA)
        let archive = try RetoucheArchive(contentsOf: url)
        #expect(try b.importPreview(archive).first?.deletedHere == at(100))

        let result = try b.importArchive(archive, choices: [ImportChoice(key: "MA")], dataDirectory: dataB)
        #expect(result.remarksAdded == 0)
        #expect(result.leftAside > 0)
        #expect(try b.project(key: "MA") == nil)
        #expect(try b.applySyncRecords([]).waiting == 0)
        let captures = (try? FileManager.default.contentsOfDirectory(atPath: dataB.appendingPathComponent("captures").path)) ?? []
        #expect(captures.isEmpty)
    }

    @Test("An archive never deletes: a project made again after a deletion leaves the one here alone")
    func archivesNeverDelete() throws {
        try b.createProject(key: "MA", name: "Kept", createdAt: at(0))
        try capture(on: b, notes: ["Stays"], at: at(1))
        try a.createProject(key: "MA", name: "Old", createdAt: at(0))
        try a.deleteProject(key: "MA", dataDirectory: dataA, at: at(50))
        try a.createProject(key: "MA", name: "New", createdAt: at(60))
        try capture(on: a, notes: ["New one"], at: at(61))

        try carry(from: a)

        #expect(try b.project(key: "MA")?.name == "Kept")
        #expect(try notes(b) == ["MA-1": "Stays", "MA-2": "New one"])
    }

    @Test("The preview says what an archive holds and what is new here")
    func preview() throws {
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try a.createProject(key: "OT", name: "Other", createdAt: at(0))
        try capture(on: a, notes: ["One", "Two"], at: at(1))
        try capture(on: a, key: "OT", notes: ["Three"], at: at(2))
        try carry(from: a, keys: ["MA"])
        try capture(on: a, notes: ["Four"], at: at(3))

        let url = folder.appendingPathComponent("archives/preview.retouche")
        let manifest = try a.exportArchive(to: url, dataDirectory: dataA, at: at(9))
        #expect(manifest.projects.map(\.remarks) == [3, 1])
        let previews = try b.importPreview(try RetoucheArchive(contentsOf: url))
        #expect(previews.map(\.key) == ["MA", "OT"])
        #expect(previews.map(\.newRemarks) == [1, 1])
        #expect(previews.map(\.localName) == ["MyApp", nil])
        #expect(previews.allSatisfy { $0.deletedHere == nil })
    }

    @Test("With sync on, what an import brings goes on to iCloud")
    func importFeedsSync() throws {
        try b.setSyncEnabled(true)
        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try capture(on: a, notes: ["One"], at: at(1))

        try carry(from: a)

        let types = Set(try b.pendingSyncChanges().map(\.id.type))
        #expect(types == [.project, .capture, .remark, .event])
    }

    @Test("A file that is not an archive, or a damaged one, is refused")
    func refusesBadFiles() throws {
        let other = folder.appendingPathComponent("archives/other.retouche")
        try Data("hello".utf8).write(to: other)
        #expect(throws: ArchiveError.notAnArchive) { try RetoucheArchive(contentsOf: other) }

        try a.createProject(key: "MA", name: "MyApp", createdAt: at(0))
        try capture(on: a, notes: ["One"], at: at(1))
        let url = folder.appendingPathComponent("archives/cut.retouche")
        try a.exportArchive(to: url, dataDirectory: dataA)
        let whole = try Data(contentsOf: url)
        try whole.prefix(whole.count - 3).write(to: url)
        #expect(throws: ArchiveError.damaged) { try RetoucheArchive(contentsOf: url) }
    }
}
