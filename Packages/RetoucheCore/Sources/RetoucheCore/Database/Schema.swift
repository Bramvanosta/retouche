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

        return migrator
    }
}
