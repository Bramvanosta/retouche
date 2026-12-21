import Foundation
import GRDB

/// The database schema and its migrations. A released migration never changes:
/// every later change goes into a new migration, appended after it.
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()

        migrator.registerMigration("v1") { db in
            try db.create(table: "project") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("key", .text).notNull().unique().collate(.nocase)
                t.column("name", .text).notNull()
                t.column("repo_path", .text)
                t.column("rules", .text).notNull().defaults(to: "[]")
                t.column("remark_counter", .integer).notNull().defaults(to: 0)
                t.column("created_at", .datetime).notNull()
            }

            try db.create(table: "capture") { t in
                t.primaryKey("id", .text)
                t.column("project_id", .integer).notNull().indexed()
                    .references("project", onDelete: .cascade)
                t.column("created_at", .datetime).notNull()
                t.column("app_name", .text)
                t.column("bundle_id", .text)
                t.column("window_title", .text)
                t.column("url", .text)
                t.column("window_width", .double).notNull()
                t.column("window_height", .double).notNull()
                t.column("scale", .double).notNull()
                t.column("general_note", .text)
                t.column("image_path", .text).notNull()
            }

            let statuses = RemarkStatus.allCases.map { "'\($0.rawValue)'" }.joined(separator: ", ")
            try db.create(table: "remark") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("project_id", .integer).notNull()
                    .references("project", onDelete: .cascade)
                t.column("sequence", .integer).notNull()
                t.column("capture_id", .text).notNull().indexed()
                    .references("capture", onDelete: .cascade)
                t.column("number", .integer).notNull()
                t.column("shape", .text).notNull()
                t.column("note", .text).notNull()
                t.column("status", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.column("updated_at", .datetime).notNull()
                t.column("closed_at", .datetime)
                t.uniqueKey(["project_id", "sequence"])
                t.uniqueKey(["capture_id", "number"])
                t.check(sql: "status IN (\(statuses))")
            }
            try db.create(index: "remark_on_project_status", on: "remark", columns: ["project_id", "status"])

            try db.create(table: "remark_event") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("remark_id", .integer).notNull().indexed()
                    .references("remark", onDelete: .cascade)
                t.column("author", .text).notNull()
                t.column("kind", .text).notNull()
                t.column("body", .text)
                t.column("from_status", .text)
                t.column("to_status", .text)
                t.column("files", .text)
                t.column("commit_sha", .text)
                t.column("created_at", .datetime).notNull()
            }
        }

        // iCloud sync: stable IDs for the records two Macs share, and the queues of changes
        // to send and of records received before the ones they depend on.
        migrator.registerMigration("v2-sync") { db in
            try db.alter(table: "project") { t in
                t.add(column: "updated_at", .datetime)
            }
            try db.execute(sql: "UPDATE project SET updated_at = created_at")

            try db.alter(table: "remark") { t in
                t.add(column: "uuid", .text)
            }
            try db.alter(table: "remark_event") { t in
                t.add(column: "uuid", .text)
                t.add(column: "overridden", .boolean).notNull().defaults(to: false)
            }
            for table in ["remark", "remark_event"] {
                for id in try Int64.fetchAll(db, sql: "SELECT id FROM \(table)") {
                    try db.execute(
                        sql: "UPDATE \(table) SET uuid = ? WHERE id = ?",
                        arguments: [UUID().uuidString.lowercased(), id]
                    )
                }
            }
            try db.create(index: "remark_on_uuid", on: "remark", columns: ["uuid"], unique: true)
            try db.create(index: "remark_event_on_uuid", on: "remark_event", columns: ["uuid"], unique: true)

            try db.create(table: "sync_outbox") { t in
                t.autoIncrementedPrimaryKey("seq")
                t.column("record_name", .text).notNull().unique(onConflict: .replace)
            }
            try db.create(table: "sync_inbox") { t in
                t.primaryKey("record_name", .text)
                t.column("record", .blob).notNull()
            }
            try db.create(table: "sync_setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .blob)
            }
        }

        // Deleting a project: when, by key, so the other Macs delete it too and records made
        // before it no longer come back; the records deleted, so their late copies do not either.
        // A change to send can be a deletion.
        migrator.registerMigration("v3-deletion") { db in
            try db.create(table: "project_deletion") { t in
                t.primaryKey("key", .text)
                t.column("deleted_at", .datetime).notNull()
            }
            try db.create(table: "sync_tombstone") { t in
                t.primaryKey("record_name", .text)
            }
            try db.alter(table: "sync_outbox") { t in
                t.add(column: "deletion", .boolean).notNull().defaults(to: false)
            }
        }

        // A capture attached to a remark that already exists, as an event of its history.
        migrator.registerMigration("v4-attachments") { db in
            try db.alter(table: "remark_event") { t in
                t.add(column: "capture_id", .text).references("capture", onDelete: .setNull)
                t.add(column: "shapes", .text)
            }
        }

        // How the user sorts a remark: bug or impression, category, priority. The remark holds the
        // latest, its history every one.
        migrator.registerMigration("v5-triage") { db in
            for table in ["remark", "remark_event"] {
                try db.alter(table: table) { t in
                    t.add(column: "triage", .text)
                }
            }
        }

        // The areas of a capture hidden before it was saved, to tell Claude they are no bug.
        migrator.registerMigration("v6-hidden-areas") { db in
            try db.alter(table: "capture") { t in
                t.add(column: "hidden_areas", .text)
            }
        }

        // What an attached capture is for: the window as it is after a fix.
        migrator.registerMigration("v7-attachment-role") { db in
            try db.alter(table: "remark_event") { t in
                t.add(column: "role", .text)
            }
        }

        // Checklists, written by Claude from a diff.
        migrator.registerMigration("v8-checklists") { db in
            try db.create(table: "checklist") { t in
                t.primaryKey("id", .text)
                t.column("project_id", .integer).notNull().indexed()
                    .references("project", onDelete: .cascade)
                t.column("title", .text).notNull()
                t.column("summary", .text)
                t.column("source", .text)
                t.column("items", .text).notNull()
                t.column("created_at", .datetime).notNull()
                t.column("archived_at", .datetime)
            }
            // The versions before this one left aside what they did not know: read everything
            // in iCloud once more. What this Mac has already does not change.
            try db.execute(sql: "DELETE FROM sync_setting WHERE key = 'zoneChangeToken'")
        }

        // What the user did before a capture, recorded with the clip.
        migrator.registerMigration("v9-steps") { db in
            try db.alter(table: "capture") { t in
                t.add(column: "steps", .text)
            }
        }

        // What the browser extension tells: the element of each remark, the page's errors.
        migrator.registerMigration("v10-page") { db in
            try db.alter(table: "remark") { t in
                t.add(column: "element", .text)
            }
            try db.alter(table: "capture") { t in
                t.add(column: "console_errors", .text)
            }
        }

        return migrator
    }
}
