import Foundation
import GRDB

/// iCloud sync, as the database sees it. The app runs the sync engine; the store keeps
/// what it needs, whichever process writes:
///
/// - every write records the shared records it changed in `sync_outbox`, in the same
///   transaction, so the changes Claude makes through the MCP server are sent too;
/// - `syncRecord(for:)` reads a record as it stands, when the engine sends it;
/// - `applySyncRecords(_:)` merges what another Mac sent.
///
/// Captures, remarks and events never change once written, except a remark's number; a
/// project's name and rules go by the latest change. A remark's status and how it is sorted are
/// worked out from its history (`RemarkReplay`). The one deletion is a project's: its record stays in iCloud with
/// the date of the deletion, its other records leave, and every Mac deletes what it had of it.
/// A record of the project made before that date never comes back; a project made again
/// with the same key afterwards is a new one.
extension RetoucheStore {
    // MARK: - Settings

    private static let enabledKey = "enabled"

    /// Whether this Mac syncs with iCloud. While off, writes queue nothing.
    public func isSyncEnabled() throws -> Bool {
        try writer.read { db in try Self.isSyncEnabled(db) }
    }

    /// Turns sync on, queuing every record so the first sync sends them all, or off,
    /// forgetting the queues and the engine's state.
    public func setSyncEnabled(_ enabled: Bool) throws {
        try writer.write { db in
            if enabled {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_setting (key, value) VALUES (?, ?)",
                    arguments: [Self.enabledKey, Data([1])]
                )
                try Self.enqueueAll(db)
            } else {
                try db.execute(sql: "DELETE FROM sync_setting")
                try db.execute(sql: "DELETE FROM sync_outbox")
                try db.execute(sql: "DELETE FROM sync_inbox")
            }
        }
    }

    /// Queues every record again: after the iCloud account changed, or its data was deleted.
    public func enqueueAllForSync() throws {
        try writer.write { db in
            guard try Self.isSyncEnabled(db) else { return }
            try Self.enqueueAll(db)
        }
    }

    /// A value the app keeps for the sync engine, such as its serialized state.
    public func syncSetting(_ key: String) throws -> Data? {
        precondition(key != Self.enabledKey)
        return try writer.read { db in
            try Data.fetchOne(db, sql: "SELECT value FROM sync_setting WHERE key = ?", arguments: [key])
        }
    }

    public func setSyncSetting(_ key: String, _ value: Data?) throws {
        precondition(key != Self.enabledKey)
        try writer.write { db in
            guard try Self.isSyncEnabled(db) else { return }
            try db.execute(
                sql: "INSERT OR REPLACE INTO sync_setting (key, value) VALUES (?, ?)",
                arguments: [key, value]
            )
        }
    }

    // MARK: - Sending

    /// The changes waiting to be handed to the sync engine, oldest first.
    public func pendingSyncChanges(limit: Int = 1000) throws -> [PendingSyncChange] {
        try writer.read { db in
            try Row.fetchAll(
                db, sql: "SELECT seq, record_name, deletion FROM sync_outbox ORDER BY seq LIMIT ?", arguments: [limit]
            ).compactMap { row in
                SyncRecordID(recordName: row["record_name"]).map {
                    PendingSyncChange(seq: row["seq"], id: $0, isDeletion: row["deletion"])
                }
            }
        }
    }

    /// Forgets changes the sync engine now holds. A record changed again since keeps its newer entry.
    public func removePendingSyncChanges(_ changes: [PendingSyncChange]) throws {
        guard !changes.isEmpty else { return }
        try writer.write { db in
            try db.execute(
                sql: "DELETE FROM sync_outbox WHERE seq IN (\(databaseQuestionMarks(count: changes.count)))",
                arguments: StatementArguments(changes.map(\.seq))
            )
        }
    }

    /// The record as it stands on this Mac, or `nil` when it does not exist here.
    public func syncRecord(for id: SyncRecordID) throws -> SyncRecord? {
        try writer.read { db in try Self.syncRecord(db, id) }
    }

    // MARK: - Receiving

    /// Forgets records iCloud no longer has that still wait for the ones they depend on:
    /// they belonged to a project deleted meanwhile.
    public func forgetSyncRecords(_ names: [String]) throws {
        guard !names.isEmpty else { return }
        try writer.write { db in
            try db.execute(
                sql: "DELETE FROM sync_inbox WHERE record_name IN (\(databaseQuestionMarks(count: names.count)))",
                arguments: StatementArguments(names)
            )
        }
    }

    /// Merges records sent by another Mac, in any order: one that depends on a record not
    /// received yet (a remark before its capture) waits in `sync_inbox` for a later call.
    ///
    /// A capture's image must already be in the data folder.
    @discardableResult
    public func applySyncRecords(_ records: [SyncRecord]) throws -> SyncApplyResult {
        try applySyncRecords(records, keepingLocal: false)
    }

    /// `keepingLocal`: an import, which takes no number from a remark of this Mac and changes
    /// none, rather than the sync, where the remark created first keeps its number.
    func applySyncRecords(_ records: [SyncRecord], keepingLocal: Bool) throws -> SyncApplyResult {
        try writer.write { db in
            let encoder = JSONEncoder()
            for record in records {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_inbox (record_name, record) VALUES (?, ?)",
                    arguments: [record.id.recordName, try encoder.encode(record)]
                )
            }
            var result = SyncApplyResult()
            var touched: Set<Int64> = []
            let decoder = JSONDecoder()
            var progress = true
            while progress {
                progress = false
                for type in SyncRecordType.allCases {
                    let rows = try Row.fetchAll(
                        db,
                        sql: "SELECT record_name, record FROM sync_inbox WHERE record_name LIKE ? ORDER BY record_name",
                        arguments: ["\(type.rawValue)-%"]
                    )
                    for row in rows {
                        let name: String = row["record_name"]
                        let applied: Bool
                        if let record = try? decoder.decode(SyncRecord.self, from: row["record"] as Data) {
                            applied = try Self.apply(
                                db, record, keepingLocal: keepingLocal, result: &result, touched: &touched
                            )
                        } else {
                            result.discarded += 1
                            applied = true
                        }
                        if applied {
                            try db.execute(sql: "DELETE FROM sync_inbox WHERE record_name = ?", arguments: [name])
                            progress = true
                        }
                    }
                }
            }
            for remarkId in touched {
                try Self.replay(db, remarkId: remarkId)
            }
            result.waiting = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM sync_inbox") ?? 0
            return result
        }
    }

    // MARK: - Internals

    static func isSyncEnabled(_ db: Database) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT EXISTS (SELECT 1 FROM sync_setting WHERE key = ?)", arguments: [enabledKey]
        ) ?? false
    }

    /// Records changes to send, when sync is on. Called in the transaction that makes them.
    static func enqueue(_ db: Database, _ ids: [SyncRecordID], deletion: Bool = false) throws {
        guard !ids.isEmpty, try isSyncEnabled(db) else { return }
        for id in ids {
            try db.execute(
                sql: "INSERT INTO sync_outbox (record_name, deletion) VALUES (?, ?)",
                arguments: [id.recordName, deletion]
            )
        }
    }

    private static func enqueueAll(_ db: Database) throws {
        var ids: [SyncRecordID] = try String.fetchAll(db, sql: "SELECT key FROM project ORDER BY id").map { .project($0) }
        ids += try String.fetchAll(
            db, sql: "SELECT key FROM project_deletion WHERE key NOT IN (SELECT key FROM project) ORDER BY key"
        ).map { .project($0) }
        ids += try String.fetchAll(db, sql: "SELECT id FROM capture ORDER BY created_at").map { .capture($0) }
        ids += try String.fetchAll(db, sql: "SELECT uuid FROM remark ORDER BY id").map { .remark($0) }
        ids += try String.fetchAll(db, sql: "SELECT uuid FROM remark_event ORDER BY id").map { .event($0) }
        ids += try String.fetchAll(db, sql: "SELECT id FROM checklist ORDER BY created_at").map { .checklist($0) }
        try enqueue(db, ids)
        let deleted = try String.fetchAll(db, sql: "SELECT record_name FROM sync_tombstone ORDER BY record_name")
        try enqueue(db, deleted.compactMap(SyncRecordID.init(recordName:)), deletion: true)
    }

    // MARK: Deletion

    /// When the project of this key was last deleted, on any Mac.
    static func deletion(_ db: Database, key: String) throws -> Date? {
        try Date.fetchOne(db, sql: "SELECT deleted_at FROM project_deletion WHERE key = ?", arguments: [key])
    }

    static func isTombstoned(_ db: Database, _ id: SyncRecordID) throws -> Bool {
        try Bool.fetchOne(
            db, sql: "SELECT EXISTS (SELECT 1 FROM sync_tombstone WHERE record_name = ?)", arguments: [id.recordName]
        ) ?? false
    }

    /// Records deleted on this Mac: their copies are left aside when they arrive, and iCloud drops them.
    static func tombstone(_ db: Database, _ ids: [SyncRecordID]) throws {
        for id in ids {
            try db.execute(sql: "INSERT OR IGNORE INTO sync_tombstone (record_name) VALUES (?)", arguments: [id.recordName])
        }
        try enqueue(db, ids, deletion: true)
    }

    /// Deletes a project and what it holds, as of `deletedAt`: its captures, remarks and history
    /// leave iCloud, and its record there carries the deletion. Returns the IDs of its captures,
    /// whose image folders are to be removed.
    static func removeProject(_ db: Database, _ project: Project, deletedAt: Date) throws -> [String] {
        guard let projectId = project.id else { return [] }
        let captures = try String.fetchAll(db, sql: "SELECT id FROM capture WHERE project_id = ?", arguments: [projectId])
        let remarks = try String.fetchAll(db, sql: "SELECT uuid FROM remark WHERE project_id = ?", arguments: [projectId])
        let events = try String.fetchAll(
            db,
            sql: "SELECT uuid FROM remark_event WHERE remark_id IN (SELECT id FROM remark WHERE project_id = ?)",
            arguments: [projectId]
        )
        let checklists = try String.fetchAll(db, sql: "SELECT id FROM checklist WHERE project_id = ?", arguments: [projectId])
        try tombstone(db, checklists.map(SyncRecordID.checklist))
        try tombstone(db, captures.map(SyncRecordID.capture) + remarks.map(SyncRecordID.remark) + events.map(SyncRecordID.event))
        try db.execute(
            sql: """
            INSERT INTO project_deletion (key, deleted_at) VALUES (?, ?)
            ON CONFLICT (key) DO UPDATE SET deleted_at = MAX(deleted_at, excluded.deleted_at)
            """,
            arguments: [project.key, deletedAt]
        )
        // Captures, remarks and history go with it (foreign keys, on delete cascade).
        _ = try project.delete(db)
        try enqueue(db, [.project(project.key)])
        return captures
    }

    /// A record of a project deleted after it was made: left aside, and dropped from iCloud.
    private static func isFromDeletedProject(
        _ db: Database, _ record: SyncRecord, key: String, createdAt: Date, result: inout SyncApplyResult
    ) throws -> Bool {
        guard let deletedAt = try deletion(db, key: key.uppercased()), createdAt <= deletedAt else { return false }
        try tombstone(db, [record.id])
        result.discarded += 1
        return true
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private static func decodeJSON<T: Decodable>(_ type: T.Type, _ string: String?) -> T? {
        guard let string else { return nil }
        return try? JSONDecoder().decode(type, from: Data(string.utf8))
    }

    static func syncRecord(_ db: Database, _ id: SyncRecordID) throws -> SyncRecord? {
        var fields: [String: SyncValue] = [:]
        func set(_ key: String, _ value: String?) {
            if let value { fields[key] = .string(value) }
        }
        switch id.type {
        case .project:
            let deletedAt = try deletion(db, key: id.id)
            if let deletedAt { fields["deletedAt"] = .date(deletedAt) }
            guard let project = try Project.filter(Column("key") == id.id).fetchOne(db) else {
                // Deleted: the record says when, for the Macs that still have it.
                guard let deletedAt else { return nil }
                fields["key"] = .string(id.id)
                fields["updatedAt"] = .date(deletedAt)
                break
            }
            fields["key"] = .string(project.key)
            fields["name"] = .string(project.name)
            fields["rules"] = .string(try json(project.rules))
            fields["createdAt"] = .date(project.createdAt)
            fields["updatedAt"] = .date(project.updatedAt)

        case .capture:
            guard let capture = try Capture.fetchOne(db, key: id.id),
                  let project = try Project.fetchOne(db, id: capture.projectId) else { return nil }
            fields["projectKey"] = .string(project.key)
            fields["createdAt"] = .date(capture.createdAt)
            set("appName", capture.appName)
            set("bundleId", capture.bundleId)
            set("windowTitle", capture.windowTitle)
            set("url", capture.url)
            fields["windowWidth"] = .double(capture.windowWidth)
            fields["windowHeight"] = .double(capture.windowHeight)
            fields["scale"] = .double(capture.scale)
            set("generalNote", capture.generalNote)
            if let areas = capture.hiddenAreas { fields["hiddenAreas"] = .string(try json(areas)) }
            if let steps = capture.steps { fields["steps"] = .string(try json(steps)) }
            if let errors = capture.consoleErrors { fields["consoleErrors"] = .string(try json(errors)) }

        case .remark:
            guard let remark = try Remark.filter(Column("uuid") == id.id).fetchOne(db),
                  let project = try Project.fetchOne(db, id: remark.projectId) else { return nil }
            fields["projectKey"] = .string(project.key)
            fields["captureId"] = .string(remark.captureId)
            fields["sequence"] = .int(Int64(remark.sequence))
            fields["number"] = .int(Int64(remark.number))
            fields["shape"] = .string(try json(remark.shape))
            fields["note"] = .string(remark.note)
            fields["createdAt"] = .date(remark.createdAt)
            if let element = remark.element { fields["element"] = .string(try json(element)) }

        case .event:
            guard let event = try RemarkEvent.filter(Column("uuid") == id.id).fetchOne(db),
                  let remarkUUID = try String.fetchOne(
                      db, sql: "SELECT uuid FROM remark WHERE id = ?", arguments: [event.remarkId]
                  ) else { return nil }
            fields["remark"] = .string(remarkUUID)
            fields["author"] = .string(event.author.rawValue)
            fields["kind"] = .string(event.kind.rawValue)
            set("body", event.body)
            set("fromStatus", event.fromStatus?.rawValue)
            set("toStatus", event.toStatus?.rawValue)
            if let files = event.files { fields["files"] = .strings(files) }
            set("commitSha", event.commitSha)
            set("captureId", event.captureId)
            set("role", event.role?.rawValue)
            if let shapes = event.shapes { fields["shapes"] = .string(try json(shapes)) }
            if let triage = event.triage { fields["triage"] = .string(try json(triage)) }
            fields["createdAt"] = .date(event.createdAt)

        case .checklist:
            guard let checklist = try Checklist.fetchOne(db, key: id.id),
                  let project = try Project.fetchOne(db, id: checklist.projectId) else { return nil }
            fields["projectKey"] = .string(project.key)
            fields["title"] = .string(checklist.title)
            set("summary", checklist.summary)
            set("source", checklist.source)
            fields["items"] = .string(try json(checklist.items))
            fields["createdAt"] = .date(checklist.createdAt)
            if let archivedAt = checklist.archivedAt { fields["archivedAt"] = .date(archivedAt) }
        }
        return SyncRecord(id: id, fields: fields)
    }

    /// Applies one record. Returns false when it must wait for a record it depends on.
    private static func apply(
        _ db: Database,
        _ record: SyncRecord,
        keepingLocal: Bool,
        result: inout SyncApplyResult,
        touched: inout Set<Int64>
    ) throws -> Bool {
        switch record.id.type {
        case .project: return try applyProject(db, record, result: &result)
        case .capture: return try applyCapture(db, record, result: &result)
        case .remark: return try applyRemark(db, record, keepingLocal: keepingLocal, result: &result, touched: &touched)
        case .event: return try applyEvent(db, record, result: &result, touched: &touched)
        case .checklist: return try applyChecklist(db, record, result: &result)
        }
    }

    /// Results are merged item by item: two Macs can go through the same checklist.
    private static func applyChecklist(_ db: Database, _ record: SyncRecord, result: inout SyncApplyResult) throws -> Bool {
        guard let key = record.string("projectKey"), let title = record.string("title"),
              let items = decodeJSON([ChecklistItem].self, record.string("items")),
              let createdAt = record.date("createdAt") else {
            return discard(&result)
        }
        if try isTombstoned(db, record.id) { return discard(&result) }
        if try isFromDeletedProject(db, record, key: key, createdAt: createdAt, result: &result) { return true }
        guard let projectId = try Project.filter(Column("key") == key.uppercased()).fetchOne(db)?.id else { return false }
        let archivedAt = record.date("archivedAt")
        guard var checklist = try Checklist.fetchOne(db, key: record.id.id) else {
            try Checklist(
                id: record.id.id, projectId: projectId, title: title, summary: record.string("summary"),
                source: record.string("source"), items: items, createdAt: createdAt, archivedAt: archivedAt
            ).insert(db)
            result.changed = true
            return true
        }
        let merged = Checklist.merge(checklist.items, items)
        if merged != items || (checklist.archivedAt != nil && archivedAt == nil) {
            // This Mac knows more: iCloud gets the whole.
            try enqueue(db, [record.id])
        }
        if merged != checklist.items || (checklist.archivedAt == nil && archivedAt != nil) {
            checklist.items = merged
            checklist.archivedAt = checklist.archivedAt ?? archivedAt
            try checklist.update(db)
            result.changed = true
        }
        return true
    }

    private static func applyProject(_ db: Database, _ record: SyncRecord, result: inout SyncApplyResult) throws -> Bool {
        let key = record.id.id.uppercased()
        guard ProjectKey.isValid(key) else {
            result.discarded += 1
            return true
        }
        // The latest deletion, from this Mac or the record: what was made before it goes.
        let incomingDeletion = record.date("deletedAt")
        var deletedAt = try deletion(db, key: key)
        if let incomingDeletion, deletedAt.map({ incomingDeletion > $0 }) ?? true {
            deletedAt = incomingDeletion
        }
        if let deletedAt {
            if let local = try Project.filter(Column("key") == key).fetchOne(db), local.createdAt <= deletedAt {
                result.deletedCaptures.formUnion(try removeProject(db, local, deletedAt: deletedAt))
                result.changed = true
            } else {
                try db.execute(
                    sql: """
                    INSERT INTO project_deletion (key, deleted_at) VALUES (?, ?)
                    ON CONFLICT (key) DO UPDATE SET deleted_at = MAX(deleted_at, excluded.deleted_at)
                    """,
                    arguments: [key, deletedAt]
                )
                if incomingDeletion.map({ deletedAt.timeIntervalSince($0) > 0.001 }) ?? true {
                    // This Mac knows of a later deletion: iCloud gets it.
                    try enqueue(db, [.project(key)])
                }
            }
        }
        guard let name = record.string("name"), let createdAt = record.date("createdAt"),
              deletedAt.map({ createdAt > $0 }) ?? true else {
            // A deleted project, or one made before its deletion.
            return true
        }
        let rules = decodeJSON([DetectionRule].self, record.string("rules")) ?? []
        let updatedAt = record.date("updatedAt") ?? createdAt
        if var project = try Project.filter(Column("key") == key).fetchOne(db) {
            if updatedAt > project.updatedAt {
                project.name = name
                project.rules = rules
                project.updatedAt = updatedAt
                try project.update(db)
                result.changed = true
            } else if updatedAt < project.updatedAt || project.name != name || project.rules != rules {
                // This Mac's change is the latest: iCloud gets it back.
                try enqueue(db, [.project(key)])
            }
        } else {
            var project = Project(
                id: nil, key: key, name: name, repoPath: nil, rules: rules,
                remarkCounter: 0, createdAt: createdAt, updatedAt: updatedAt
            )
            try project.insert(db)
            result.changed = true
        }
        return true
    }

    private static func applyCapture(_ db: Database, _ record: SyncRecord, result: inout SyncApplyResult) throws -> Bool {
        let id = record.id.id
        if try Capture.fetchOne(db, key: id) != nil { return true }
        guard let key = record.string("projectKey"), let createdAt = record.date("createdAt"),
              let width = record.double("windowWidth"), let height = record.double("windowHeight"),
              let scale = record.double("scale") else {
            result.discarded += 1
            return true
        }
        if try isTombstoned(db, record.id) { return discard(&result) }
        if try isFromDeletedProject(db, record, key: key, createdAt: createdAt, result: &result) { return true }
        guard let project = try Project.filter(Column("key") == key.uppercased()).fetchOne(db),
              let projectId = project.id else { return false }
        var capture = Capture(
            id: id, projectId: projectId, createdAt: createdAt,
            appName: record.string("appName"), bundleId: record.string("bundleId"),
            windowTitle: record.string("windowTitle"), url: record.string("url"),
            windowWidth: width, windowHeight: height, scale: scale,
            generalNote: record.string("generalNote"),
            imagePath: CaptureFiles.original(captureId: id)
        )
        capture.hiddenAreas = decodeJSON([Shape].self, record.string("hiddenAreas"))
        capture.steps = decodeJSON([ReproStep].self, record.string("steps"))
        capture.consoleErrors = decodeJSON([ConsoleError].self, record.string("consoleErrors"))
        try capture.insert(db)
        result.changed = true
        return true
    }

    private static func applyRemark(
        _ db: Database,
        _ record: SyncRecord,
        keepingLocal: Bool,
        result: inout SyncApplyResult,
        touched: inout Set<Int64>
    ) throws -> Bool {
        let uuid = record.id.id
        guard let key = record.string("projectKey"), let captureId = record.string("captureId"),
              let sequence = record.int("sequence"), sequence > 0,
              let number = record.int("number"), let note = record.string("note"),
              let shape = decodeJSON(Shape.self, record.string("shape")),
              let createdAt = record.date("createdAt") else {
            result.discarded += 1
            return true
        }
        if try isTombstoned(db, record.id) { return discard(&result) }
        if try isFromDeletedProject(db, record, key: key, createdAt: createdAt, result: &result) { return true }
        guard var project = try Project.filter(Column("key") == key.uppercased()).fetchOne(db),
              let projectId = project.id,
              try Capture.fetchOne(db, key: captureId) != nil else { return false }

        if var remark = try Remark.filter(Column("uuid") == uuid).fetchOne(db) {
            // Only the number of a remark ever changes; an import leaves it as it is here.
            guard remark.sequence != sequence, !keepingLocal else { return true }
            let old = RemarkID(projectKey: project.key, sequence: remark.sequence)
            remark.sequence = try place(
                db, &project, uuid: uuid, createdAt: remark.createdAt, wanted: sequence, keepingLocal: false, result: &result
            )
            try remark.update(db)
            try project.update(db)
            if remark.sequence != sequence {
                // Taken here by an earlier remark: iCloud gets the number it has on this Mac.
                try enqueue(db, [.remark(uuid)])
            }
            result.renumbered[old.description] = RemarkID(projectKey: project.key, sequence: remark.sequence).description
            result.changed = true
            return true
        }

        let placed = try place(
            db, &project, uuid: uuid, createdAt: createdAt, wanted: sequence, keepingLocal: keepingLocal, result: &result
        )
        var remark = Remark(
            id: nil, projectId: projectId, sequence: placed, captureId: captureId, number: number,
            shape: shape, note: note, status: .open, createdAt: createdAt, updatedAt: createdAt, closedAt: nil
        )
        remark.uuid = uuid
        remark.element = decodeJSON(PageElement.self, record.string("element"))
        try remark.insert(db)
        if placed != sequence {
            try renumberEvent(db, remark: remark, from: sequence, projectKey: project.key)
            try enqueue(db, [.remark(uuid)])
            result.renumbered["\(project.key)-\(sequence)"] = "\(project.key)-\(placed)"
        }
        try project.update(db)
        if let id = remark.id { touched.insert(id) }
        result.capturesToRender.insert(captureId)
        result.changed = true
        return true
    }

    /// The number a remark gets in its project. Two remarks with the same number: the one
    /// created first keeps it, the other one takes the next free number, and iCloud gets
    /// its new number. With `keepingLocal`, the remark already here keeps it.
    private static func place(
        _ db: Database,
        _ project: inout Project,
        uuid: String,
        createdAt: Date,
        wanted: Int,
        keepingLocal: Bool,
        result: inout SyncApplyResult
    ) throws -> Int {
        func next() throws -> Int {
            let highest = try Int.fetchOne(
                db, sql: "SELECT MAX(sequence) FROM remark WHERE project_id = ?", arguments: [project.id]
            ) ?? 0
            project.remarkCounter = max(project.remarkCounter, highest, wanted) + 1
            return project.remarkCounter
        }
        project.remarkCounter = max(project.remarkCounter, wanted)
        guard var occupant = try Remark
            .filter(Column("project_id") == project.id && Column("sequence") == wanted && Column("uuid") != uuid)
            .fetchOne(db)
        else { return wanted }

        let incomingFirst = (createdAt, uuid) < (occupant.createdAt, occupant.uuid)
        if keepingLocal || !incomingFirst {
            return try next()
        }
        let moved = try next()
        occupant.sequence = moved
        try occupant.update(db)
        try renumberEvent(db, remark: occupant, from: wanted, projectKey: project.key)
        try enqueue(db, [.remark(occupant.uuid)])
        result.renumbered["\(project.key)-\(wanted)"] = "\(project.key)-\(moved)"
        return wanted
    }

    /// Records the former ID in the remark's history. Its UUID comes from the remark and the
    /// former number, so two Macs that renumber the same remark write the same event.
    private static func renumberEvent(_ db: Database, remark: Remark, from sequence: Int, projectKey: String) throws {
        guard let remarkId = remark.id else { return }
        let uuid = "renumber-\(remark.uuid)-\(sequence)"
        guard try RemarkEvent.filter(Column("uuid") == uuid).fetchCount(db) == 0 else { return }
        var event = RemarkEvent(
            id: nil, remarkId: remarkId, author: .user, kind: .renumbered,
            body: "\(projectKey)-\(sequence)", fromStatus: nil, toStatus: nil, files: nil, commitSha: nil,
            createdAt: Date()
        )
        event.uuid = uuid
        try event.insert(db)
        try enqueue(db, [.event(uuid)])
    }

    private static func applyEvent(
        _ db: Database,
        _ record: SyncRecord,
        result: inout SyncApplyResult,
        touched: inout Set<Int64>
    ) throws -> Bool {
        let uuid = record.id.id
        if try RemarkEvent.filter(Column("uuid") == uuid).fetchCount(db) > 0 { return true }
        guard let remarkUUID = record.string("remark"),
              let author = record.string("author").flatMap(Author.init(rawValue:)),
              let kindName = record.string("kind"),
              let createdAt = record.date("createdAt") else {
            result.discarded += 1
            return true
        }
        if try isTombstoned(db, record.id) { return discard(&result) }
        if try isTombstoned(db, .remark(remarkUUID)) {
            try tombstone(db, [record.id])
            return discard(&result)
        }
        guard let remarkId = try Int64.fetchOne(
            db, sql: "SELECT id FROM remark WHERE uuid = ?", arguments: [remarkUUID]
        ) else { return false }
        // From a later version on another Mac: it waits here until this one is updated.
        guard let kind = EventKind(rawValue: kindName) else { return false }
        // An attachment waits for its capture.
        let captureId = record.string("captureId")
        if let captureId, try Capture.fetchOne(db, key: captureId) == nil { return false }
        var event = RemarkEvent(
            id: nil, remarkId: remarkId, author: author, kind: kind,
            body: record.string("body"),
            fromStatus: record.string("fromStatus").flatMap(RemarkStatus.init(rawValue:)),
            toStatus: record.string("toStatus").flatMap(RemarkStatus.init(rawValue:)),
            files: record.strings("files"), commitSha: record.string("commitSha"),
            createdAt: createdAt
        )
        event.uuid = uuid
        event.captureId = captureId
        event.role = record.string("role").flatMap(AttachmentRole.init(rawValue:))
        event.shapes = decodeJSON([Shape].self, record.string("shapes"))
        event.triage = decodeJSON(RemarkTriage.self, record.string("triage"))
        try event.insert(db)
        if let captureId, event.shapes != nil { result.capturesToRender.insert(captureId) }
        touched.insert(remarkId)
        result.changed = true
        return true
    }

    private static func discard(_ result: inout SyncApplyResult) -> Bool {
        result.discarded += 1
        return true
    }

    /// Works the remark's status out from its whole history again.
    private static func replay(_ db: Database, remarkId: Int64) throws {
        guard var remark = try Remark.fetchOne(db, id: remarkId) else { return }
        let events = try RemarkEvent.filter(Column("remark_id") == remarkId).fetchAll(db)
        let outcome = RemarkReplay.replay(events, createdAt: remark.createdAt)
        if remark.status != outcome.status || remark.updatedAt != outcome.updatedAt
            || remark.closedAt != outcome.closedAt || remark.triage != outcome.triage {
            remark.status = outcome.status
            remark.updatedAt = outcome.updatedAt
            remark.closedAt = outcome.closedAt
            remark.triage = outcome.triage
            try remark.update(db)
        }
        for var event in events where event.overridden != outcome.overridden.contains(event.uuid) {
            event.overridden.toggle()
            try event.update(db)
        }
    }
}
