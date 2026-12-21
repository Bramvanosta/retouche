import Foundation
import GRDB

/// What the user found when checking an item.
public enum CheckResult: String, Codable, CaseIterable, Hashable, Sendable {
    case passed
    case failed
    case skipped

    public var label: String {
        switch self {
        case .passed: "Passed"
        case .failed: "Failed"
        case .skipped: "Skipped"
        }
    }
}

/// One thing to check in the app.
public struct ChecklistItem: Codable, Hashable, Sendable, Identifiable {
    /// The same on every Mac.
    public var id: String
    public var text: String
    /// How to check it: where to go, what to do, what to expect.
    public var how: String?
    public var url: String?
    public var result: CheckResult?
    /// When the result was last set or cleared, in milliseconds since 1970: with iCloud sync, the
    /// latest wins. A whole number, so it is the same on every Mac to the last digit.
    public var checkedAt: Int64?
    /// The UUID of the remark that tells what failed.
    public var remark: String?

    public init(id: String = UUID().uuidString.lowercased(), text: String, how: String? = nil, url: String? = nil) {
        self.id = id
        self.text = text
        self.how = how
        self.url = url
    }
}

/// What to check after a change, written by Claude from a diff; the user goes through it.
public struct Checklist: Codable, Hashable, Sendable, Identifiable {
    /// The same on every Mac.
    public var id: String
    public var projectId: Int64
    public var title: String
    public var summary: String?
    /// The change it was written from: a commit, a branch, a range.
    public var source: String?
    public var items: [ChecklistItem]
    public var createdAt: Date
    /// When the user put it away.
    public var archivedAt: Date?

    public var remaining: Int { items.count { $0.result == nil } }
}

extension Checklist: SnakeCaseRecord, PersistableRecord {
    public static let databaseTableName = "checklist"
}

extension Checklist {
    /// The items of both Macs' copies: each with the result set last. Their texts never change.
    static func merge(_ a: [ChecklistItem], _ b: [ChecklistItem]) -> [ChecklistItem] {
        let other = Dictionary(b.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return a.map { item in
            guard let copy = other[item.id] else { return item }
            let mine = item.checkedAt ?? .min, theirs = copy.checkedAt ?? .min
            // Set at the same instant on both: any rule does, if it is the same on both Macs.
            func order(_ item: ChecklistItem) -> String { "\(item.result?.rawValue ?? "") \(item.remark ?? "")" }
            return theirs > mine || (theirs == mine && order(copy) > order(item)) ? copy : item
        }
    }
}

extension RetoucheStore {
    @discardableResult
    public func createChecklist(
        projectKey: String,
        title: String,
        summary: String? = nil,
        source: String? = nil,
        items: [ChecklistItem],
        at date: Date = Date()
    ) throws -> Checklist {
        guard let title = Optional(title).trimmedNonEmpty else { throw StoreError.emptyChecklist }
        let items = items.compactMap { item -> ChecklistItem? in
            guard let text = Optional(item.text).trimmedNonEmpty else { return nil }
            return ChecklistItem(text: text, how: item.how.trimmedNonEmpty, url: item.url.trimmedNonEmpty)
        }
        guard !items.isEmpty else { throw StoreError.emptyChecklist }
        let key = projectKey.uppercased()
        return try writer.write { db in
            guard let projectId = try Project.filter(Column("key") == key).fetchOne(db)?.id else {
                throw StoreError.projectNotFound(key)
            }
            let checklist = Checklist(
                id: UUID().uuidString.lowercased(), projectId: projectId, title: title,
                summary: summary.trimmedNonEmpty, source: source.trimmedNonEmpty, items: items, createdAt: date
            )
            try checklist.insert(db)
            try Self.enqueue(db, [.checklist(checklist.id)])
            return checklist
        }
    }

    /// The checklists, the latest first; those put away only when asked for.
    public func checklists(projectKey: String? = nil, archived: Bool = false) throws -> [Checklist] {
        try writer.read { db in
            var request = Checklist.order(Column("created_at").desc, Column("id"))
            if !archived { request = request.filter(Column("archived_at") == nil) }
            if let projectKey {
                let key = projectKey.uppercased()
                guard let projectId = try Project.filter(Column("key") == key).fetchOne(db)?.id else {
                    throw StoreError.projectNotFound(key)
                }
                request = request.filter(Column("project_id") == projectId)
            }
            return try request.fetchAll(db)
        }
    }

    /// Sets what the user found, or clears it. `remark`: the ID of the remark that says what failed.
    /// Without one, a failed item keeps the remark it had.
    @discardableResult
    public func setResult(
        _ result: CheckResult?, item itemID: String, in checklistID: String, remark: String? = nil, at date: Date = Date()
    ) throws -> Checklist {
        try writer.write { db in
            guard var checklist = try Checklist.fetchOne(db, key: checklistID),
                  let index = checklist.items.firstIndex(where: { $0.id == itemID })
            else { throw StoreError.checklistNotFound }
            let uuid = try remark.map { try Self.fetch(db, try Self.parse($0)).0.uuid }
            var item = checklist.items[index]
            item.result = result
            item.remark = result == .failed ? uuid ?? item.remark : nil
            // Always later than before, whatever the clocks say.
            item.checkedAt = max(Int64((date.timeIntervalSince1970 * 1000).rounded()), (item.checkedAt ?? 0) + 1)
            checklist.items[index] = item
            try checklist.update(db)
            try Self.enqueue(db, [.checklist(checklist.id)])
            return checklist
        }
    }

    /// Puts a checklist away.
    public func archiveChecklist(_ id: String, at date: Date = Date()) throws {
        try writer.write { db in
            guard var checklist = try Checklist.fetchOne(db, key: id) else { throw StoreError.checklistNotFound }
            guard checklist.archivedAt == nil else { return }
            checklist.archivedAt = date
            try checklist.update(db)
            try Self.enqueue(db, [.checklist(id)])
        }
    }

    /// The remark a failed item points to, when this Mac has it.
    public func remark(uuid: String) throws -> RemarkItem? {
        try writer.read { db in
            guard let remark = try Remark.filter(Column("uuid") == uuid).fetchOne(db),
                  let project = try Project.fetchOne(db, id: remark.projectId) else { return nil }
            return RemarkItem(remark: remark, projectKey: project.key)
        }
    }
}
