import Foundation
import GRDB

/// A `.retouche` archive: projects with their captures, remarks and history, carried by hand
/// (a USB key, a message) from one Mac to another, whatever their iCloud account.
///
/// It holds the records iCloud sync sends (`SyncRecord`), and the original image of each capture.
/// Importing merges them the way sync does, without ever overwriting what is here:
///
/// - a project this Mac has keeps its name and rules; a new one is created;
/// - a remark already here gets the history it lacks, and its status follows the whole history;
/// - a remark's number here never changes: an imported remark whose number is taken takes the next
///   free one, and its history keeps its former ID;
/// - nothing is deleted. Importing the same archive twice changes nothing the second time.
public struct RetoucheArchive: Sendable {
    public static let fileExtension = "retouche"

    public let url: URL
    public let manifest: ArchiveManifest
    let records: [SyncRecord]
    let images: [String: ArchiveFile.Entry]
    /// The clips and their storyboards, by name in the archive.
    let clips: [String: ArchiveFile.Entry]

    /// Reads an archive's contents, leaving its images in the file until they are imported.
    public init(contentsOf url: URL) throws {
        let entries = try ArchiveFile.entries(of: url)
        func json<T: Decodable>(_ type: T.Type, _ name: String) throws -> T {
            guard let entry = entries.first(where: { $0.name == name }) else { throw ArchiveError.damaged }
            do {
                return try JSONDecoder().decode(type, from: try ArchiveFile.data(of: entry, in: url))
            } catch {
                throw ArchiveError.damaged
            }
        }
        let manifest = try json(ArchiveManifest.self, "manifest.json")
        guard manifest.format <= ArchiveManifest.currentFormat else { throw ArchiveError.newerFormat }
        self.url = url
        self.manifest = manifest
        records = try json([SyncRecord].self, "records.json")
        var images: [String: ArchiveFile.Entry] = [:]
        for entry in entries where entry.name.hasPrefix("images/") && entry.name.hasSuffix(".png") {
            images[String(entry.name.dropFirst("images/".count).dropLast(".png".count))] = entry
        }
        self.images = images
        clips = Dictionary(
            entries.filter { $0.name.hasPrefix("clips/") }.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first }
        )
    }
}

/// What an archive says about itself.
public struct ArchiveManifest: Codable, Hashable, Sendable {
    /// 2 holds checklists, which the versions that read 1 only cannot decode.
    public static let currentFormat = 2

    public struct Project: Codable, Hashable, Sendable {
        public var key: String
        public var name: String
        public var remarks: Int
    }

    public var format: Int
    public var exportedAt: Date
    public var projects: [Project]
}

/// A project of an archive, as importing it would go.
public struct ImportPreview: Hashable, Sendable, Identifiable {
    public var id: String { key }
    public var key: String
    public var name: String
    public var remarks: Int
    /// Remarks this Mac does not have yet.
    public var newRemarks: Int
    /// The name of the project this Mac has with the same key, if any: importing merges into it.
    public var localName: String?
    /// When this Mac deleted a project of this key: the archive's remarks made before stay deleted.
    public var deletedHere: Date?
}

/// A project to import, and the key it goes under here: its own, or another one to keep it
/// apart from an unrelated project that has the same key on this Mac.
public struct ImportChoice: Hashable, Sendable {
    public var key: String
    public var targetKey: String

    public init(key: String, targetKey: String? = nil) {
        self.key = key.uppercased()
        self.targetKey = (targetKey ?? key).uppercased()
    }
}

/// What an import did.
public struct ImportResult: Hashable, Sendable {
    public var projectsCreated: [String] = []
    public var remarksAdded = 0
    /// Remarks this Mac already had: they only got the history they lacked.
    public var remarksAlreadyHere = 0
    /// Imported remarks whose number was taken here, by their ID in the archive and their ID here.
    public var renumbered: [String: String] = [:]
    /// Records left aside: from a project this Mac deleted, or unreadable.
    public var leftAside = 0
}

public enum ArchiveError: Error, Hashable, Sendable, LocalizedError {
    case notAnArchive
    case damaged
    case newerFormat

    public var errorDescription: String? {
        switch self {
        case .notAnArchive: "This file is not a Retouche archive."
        case .damaged: "This Retouche archive is damaged."
        case .newerFormat: "This archive comes from a newer version of Retouche: update Retouche to import it."
        }
    }
}

extension RetoucheStore {
    // MARK: - Export

    /// Writes an archive of these projects, or of all of them, to `url`.
    @discardableResult
    public func exportArchive(
        to url: URL,
        projectKeys: [String]? = nil,
        dataDirectory: URL = RetoucheStore.defaultDirectory(),
        at date: Date = Date()
    ) throws -> ArchiveManifest {
        let (records, manifest) = try writer.read { db -> ([SyncRecord], ArchiveManifest) in
            var projects = try Project.order(Column("key")).fetchAll(db)
            if let projectKeys {
                let wanted = Set(projectKeys.map { $0.uppercased() })
                if let missing = wanted.subtracting(projects.map(\.key)).sorted().first {
                    throw StoreError.projectNotFound(missing)
                }
                projects = projects.filter { wanted.contains($0.key) }
            }
            var records: [SyncRecord] = []
            var summary: [ArchiveManifest.Project] = []
            for project in projects {
                guard let projectId = project.id else { continue }
                var ids: [SyncRecordID] = [.project(project.key)]
                ids += try String.fetchAll(
                    db, sql: "SELECT id FROM capture WHERE project_id = ? ORDER BY created_at", arguments: [projectId]
                ).map(SyncRecordID.capture)
                let remarks = try String.fetchAll(
                    db, sql: "SELECT uuid FROM remark WHERE project_id = ? ORDER BY sequence", arguments: [projectId]
                )
                ids += remarks.map(SyncRecordID.remark)
                ids += try String.fetchAll(
                    db,
                    sql: """
                    SELECT e.uuid FROM remark_event e JOIN remark r ON r.id = e.remark_id
                    WHERE r.project_id = ? ORDER BY e.id
                    """,
                    arguments: [projectId]
                ).map(SyncRecordID.event)
                ids += try String.fetchAll(
                    db, sql: "SELECT id FROM checklist WHERE project_id = ? ORDER BY created_at", arguments: [projectId]
                ).map(SyncRecordID.checklist)
                for id in ids {
                    guard var record = try Self.syncRecord(db, id) else { continue }
                    // An archive carries no deletion: importing it never deletes anything.
                    record.fields["deletedAt"] = nil
                    records.append(record)
                }
                summary.append(.init(key: project.key, name: project.name, remarks: remarks.count))
            }
            return (records, ArchiveManifest(format: records.contains { $0.id.type == .checklist } ? 2 : 1, exportedAt: date, projects: summary))
        }

        // Written next to its place, then moved there: no half-written archive under its name.
        let partial = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).part")
        do {
            let file = try ArchiveFile.Writer(url: partial)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try file.add("manifest.json", try encoder.encode(manifest))
            try file.add("records.json", try encoder.encode(records))
            for record in records where record.id.type == .capture {
                let image = dataDirectory.appendingPathComponent(CaptureFiles.original(captureId: record.id.id))
                if let data = try? Data(contentsOf: image) {
                    try file.add("images/\(record.id.id).png", data)
                }
                // Older versions leave these aside.
                for (folder, path) in Self.clipEntries(captureId: record.id.id) {
                    if let data = try? Data(contentsOf: dataDirectory.appendingPathComponent(path)) {
                        try file.add(folder, data)
                    }
                }
            }
            try file.close()
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItemAt(url, withItemAt: partial)
            } else {
                try FileManager.default.moveItem(at: partial, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        return manifest
    }

    /// The clip of a capture and its storyboard: their names in an archive, their paths here.
    private static func clipEntries(captureId: String) -> [(name: String, path: String)] {
        [
            ("clips/\(captureId).mp4", CaptureFiles.clip(captureId: captureId)),
            ("clips/\(captureId).png", CaptureFiles.storyboard(captureId: captureId)),
        ]
    }

    // MARK: - Import

    /// What importing each project of the archive would do here.
    public func importPreview(_ archive: RetoucheArchive) throws -> [ImportPreview] {
        try writer.read { db in
            try archive.manifest.projects.map { entry in
                let key = entry.key.uppercased()
                let remarks = archive.records.filter { $0.id.type == .remark && $0.string("projectKey")?.uppercased() == key }
                var new = 0
                for remark in remarks where try Remark.filter(Column("uuid") == remark.id.id).fetchCount(db) == 0 {
                    new += 1
                }
                let created = archive.records.first { $0.id == .project(key) }?.date("createdAt")
                let deletedAt = try Self.deletion(db, key: key)
                return ImportPreview(
                    key: key,
                    name: entry.name,
                    remarks: remarks.count,
                    newRemarks: new,
                    localName: try Project.filter(Column("key") == key).fetchOne(db)?.name,
                    deletedHere: deletedAt.flatMap { deleted in created.map { $0 <= deleted } == true ? deleted : nil }
                )
            }
        }
    }

    /// Imports these projects of the archive, each under the key its choice gives.
    @discardableResult
    public func importArchive(
        _ archive: RetoucheArchive,
        choices: [ImportChoice],
        dataDirectory: URL = RetoucheStore.defaultDirectory()
    ) throws -> ImportResult {
        var target: [String: String] = [:]
        for choice in choices {
            guard ProjectKey.isValid(choice.targetKey) else { throw StoreError.invalidProjectKey(choice.targetKey) }
            target[choice.key] = choice.targetKey
        }

        // The records of the projects chosen, under their key here.
        var records: [SyncRecord] = []
        var remarkUUIDs: Set<String> = []
        for var record in archive.records {
            switch record.id.type {
            case .project:
                guard let key = target[record.id.id.uppercased()] else { continue }
                record.id = .project(key)
                record.fields["key"] = .string(key)
                record.fields["deletedAt"] = nil
            case .capture, .remark, .checklist:
                guard let key = record.string("projectKey").flatMap({ target[$0.uppercased()] }) else { continue }
                record.fields["projectKey"] = .string(key)
                if record.id.type == .remark { remarkUUIDs.insert(record.id.id) }
            case .event:
                continue
            }
            records.append(record)
        }
        records += archive.records.filter { $0.id.type == .event && $0.string("remark").map(remarkUUIDs.contains) == true }

        // What this Mac has before.
        let (existingProjects, existingRemarks, existingCaptures) = try writer.read { db in
            (
                Set(try String.fetchAll(db, sql: "SELECT key FROM project")),
                Set(try String.fetchAll(db, sql: "SELECT uuid FROM remark")),
                Set(try String.fetchAll(db, sql: "SELECT id FROM capture"))
            )
        }
        // A project this Mac has keeps its name and rules.
        records.removeAll { $0.id.type == .project && existingProjects.contains($0.id.id) }

        // The images of new captures go where the store expects them, before their captures.
        var written: [String] = []
        for record in records where record.id.type == .capture && !existingCaptures.contains(record.id.id) {
            guard let entry = archive.images[record.id.id] else { continue }
            let destination = dataDirectory.appendingPathComponent(CaptureFiles.original(captureId: record.id.id))
            try FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try ArchiveFile.data(of: entry, in: archive.url).write(to: destination, options: .atomic)
            for (name, path) in Self.clipEntries(captureId: record.id.id) {
                guard let entry = archive.clips[name] else { continue }
                try ArchiveFile.data(of: entry, in: archive.url)
                    .write(to: dataDirectory.appendingPathComponent(path), options: .atomic)
            }
            written.append(record.id.id)
        }

        let applied = try applySyncRecords(records, keepingLocal: true)
        var result = ImportResult(renumbered: applied.renumbered, leftAside: applied.discarded)

        try writer.write { db in
            // A record that found nothing to hang on (its project deleted here) is not kept waiting.
            let names = records.map(\.id.recordName)
            let waiting = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(*) FROM sync_inbox WHERE record_name IN (\(databaseQuestionMarks(count: names.count)))",
                arguments: StatementArguments(names)
            ) ?? 0
            if waiting > 0 {
                try db.execute(
                    sql: "DELETE FROM sync_inbox WHERE record_name IN (\(databaseQuestionMarks(count: names.count)))",
                    arguments: StatementArguments(names)
                )
                result.leftAside += waiting
            }

            let projects = Set(try String.fetchAll(db, sql: "SELECT key FROM project"))
            result.projectsCreated = projects.subtracting(existingProjects).sorted()
            let remarks = Set(try String.fetchAll(db, sql: "SELECT uuid FROM remark"))
            result.remarksAdded = remarkUUIDs.intersection(remarks).subtracting(existingRemarks).count
            result.remarksAlreadyHere = remarkUUIDs.intersection(existingRemarks).count

            // With iCloud sync on, what came in goes on to the other Macs.
            var present: [SyncRecordID] = []
            for record in records where try Self.syncRecord(db, record.id) != nil {
                present.append(record.id)
            }
            try Self.enqueue(db, present)
        }

        // Images of captures left aside.
        let captures = Set(try writer.read { db in try String.fetchAll(db, sql: "SELECT id FROM capture") })
        Self.removeCaptureFolders(written.filter { !captures.contains($0) }, dataDirectory: dataDirectory)
        #if canImport(CoreGraphics) && canImport(ImageIO)
        for captureId in applied.capturesToRender {
            try? renderRemarkImages(captureId: captureId, dataDirectory: dataDirectory)
        }
        #endif
        return result
    }
}
