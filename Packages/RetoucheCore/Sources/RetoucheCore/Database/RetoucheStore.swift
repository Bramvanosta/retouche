import Foundation
import GRDB

/// A remark with its project key, to build its readable ID.
public struct RemarkItem: Hashable, Sendable, Identifiable {
    public var remark: Remark
    public var projectKey: String

    public var remarkID: RemarkID { RemarkID(projectKey: projectKey, sequence: remark.sequence) }
    /// `MA-12`
    public var id: String { remarkID.description }
}

/// Everything needed to show or work on a remark.
public struct RemarkDetail: Hashable, Sendable {
    public var item: RemarkItem
    public var capture: Capture
    /// History, oldest first.
    public var events: [RemarkEvent]
}

/// A remark with what a list shows about it.
public struct RemarkSummary: Hashable, Sendable, Identifiable {
    public var item: RemarkItem
    public var capture: Capture
    public var commentCount: Int

    /// `MA-12`
    public var id: String { item.id }
}

/// A remark to save with its capture.
public struct RemarkDraft: Hashable, Sendable {
    public var shape: Shape
    public var note: String
    public var triage: RemarkTriage
    public var element: PageElement?

    public init(shape: Shape, note: String, triage: RemarkTriage = RemarkTriage(), element: PageElement? = nil) {
        self.shape = shape
        self.note = note
        self.triage = triage
        self.element = element
    }
}

/// A capture to save, with its remarks.
public struct CaptureDraft: Hashable, Sendable {
    public var id: String
    public var projectId: Int64
    public var context: CaptureContext
    public var windowWidth: Double
    public var windowHeight: Double
    public var scale: Double
    public var generalNote: String?
    public var imagePath: String
    /// Without remarks, the general note becomes one remark that targets the whole window.
    public var remarks: [RemarkDraft]
    /// How the remark on the whole window is sorted, when the general note makes one.
    public var triage: RemarkTriage
    /// The areas already hidden on the image.
    public var hiddenAreas: [Shape]
    public var steps: [ReproStep]
    public var consoleErrors: [ConsoleError]
    public var createdAt: Date

    public init(
        id: String = UUID().uuidString.lowercased(),
        projectId: Int64,
        context: CaptureContext,
        windowWidth: Double,
        windowHeight: Double,
        scale: Double,
        generalNote: String? = nil,
        imagePath: String,
        remarks: [RemarkDraft],
        triage: RemarkTriage = RemarkTriage(),
        hiddenAreas: [Shape] = [],
        steps: [ReproStep] = [],
        consoleErrors: [ConsoleError] = [],
        createdAt: Date = Date()
    ) {
        self.id = id
        self.projectId = projectId
        self.context = context
        self.windowWidth = windowWidth
        self.windowHeight = windowHeight
        self.scale = scale
        self.generalNote = generalNote
        self.imagePath = imagePath
        self.remarks = remarks
        self.triage = triage
        self.hiddenAreas = hiddenAreas
        self.steps = steps
        self.consoleErrors = consoleErrors
        self.createdAt = createdAt
    }
}

/// A saved capture and the remarks it created.
public struct SavedCapture: Hashable, Sendable {
    public var capture: Capture
    public var remarks: [RemarkItem]

    public init(capture: Capture, remarks: [RemarkItem]) {
        self.capture = capture
        self.remarks = remarks
    }
}

/// A refused operation. The text is written to be read as is, by Claude or by the user.
public enum StoreError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    case invalidProjectKey(String)
    case duplicateProjectKey(String)
    case projectNotFound(String)
    case invalidRemarkID(String)
    case remarkNotFound(String)
    case emptyNote(number: Int)
    case invalidShape(number: Int)
    case invalidWindowSize
    case emptyMessage
    case emptyChecklist
    case checklistNotFound

    public var description: String {
        switch self {
        case let .invalidProjectKey(key):
            "\"\(key)\" is not a valid project key: one letter, then up to \(ProjectKey.maxLength - 1) letters or digits."
        case let .duplicateProjectKey(key):
            "A project already uses the key \(key)."
        case let .projectNotFound(project):
            "Project not found: \(project)."
        case let .invalidRemarkID(id):
            "\"\(id)\" is not a remark ID: remark IDs look like MA-12."
        case let .remarkNotFound(id):
            "Remark not found: \(id)."
        case let .emptyNote(number):
            "Remark \(number) has no note."
        case let .invalidShape(number):
            "The shape of remark \(number) goes outside the capture."
        case .invalidWindowSize:
            "The window size and the scale must be positive."
        case .emptyMessage:
            "The message is empty."
        case .emptyChecklist:
            "A checklist needs a title and at least one item."
        case .checklistNotFound:
            "Checklist not found."
        }
    }

    public var errorDescription: String? { description }
}

/// Access to the database, shared by the app and the MCP server.
///
/// Every write goes through here: transition rules are enforced,
/// and every change leaves an entry in the remark's history.
public final class RetoucheStore: Sendable {
    public let writer: any DatabaseWriter

    /// Opens, or creates, the database at this location, in WAL mode so the app and the MCP server
    /// can use it at the same time.
    public convenience init(path: String) throws {
        var configuration = Configuration()
        configuration.busyMode = .timeout(5)
        try self.init(writer: DatabasePool(path: path, configuration: configuration))
    }

    /// An in-memory database, for tests.
    public static func inMemory() throws -> RetoucheStore {
        try RetoucheStore(writer: DatabaseQueue())
    }

    init(writer: any DatabaseWriter) throws {
        self.writer = writer
        try Schema.migrator.migrate(writer)
    }

    /// The data folder: `RETOUCHE_HOME` when set, otherwise
    /// `~/Library/Application Support/Retouche` on macOS.
    public static func defaultDirectory() -> URL {
        if let home = ProcessInfo.processInfo.environment["RETOUCHE_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        return support.appendingPathComponent("Retouche", isDirectory: true)
    }

    /// The database in the default data folder, created when missing.
    public static func openDefault() throws -> RetoucheStore {
        let directory = defaultDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try RetoucheStore(path: directory.appendingPathComponent("retouche.sqlite").path)
    }

    // MARK: - Projects

    @discardableResult
    public func createProject(
        key: String,
        name: String,
        repoPath: String? = nil,
        rules: [DetectionRule] = [],
        createdAt: Date = Date()
    ) throws -> Project {
        let key = key.uppercased()
        guard ProjectKey.isValid(key) else { throw StoreError.invalidProjectKey(key) }
        for rule in rules {
            try rule.validate()
        }
        return try writer.write { db in
            if try Project.filter(Column("key") == key).fetchCount(db) > 0 {
                throw StoreError.duplicateProjectKey(key)
            }
            var project = Project(
                id: nil, key: key, name: name, repoPath: repoPath,
                rules: rules, remarkCounter: 0, createdAt: createdAt, updatedAt: createdAt
            )
            try project.insert(db)
            try Self.enqueue(db, [.project(key)])
            return project
        }
    }

    /// Saves a project's name, repository and rules. Its key and counter never change.
    /// The repository is this Mac's own: iCloud sync shares the name and the rules only.
    @discardableResult
    public func updateProject(_ project: Project, at date: Date = Date()) throws -> Project {
        for rule in project.rules {
            try rule.validate()
        }
        return try writer.write { db in
            guard let id = project.id, var stored = try Project.fetchOne(db, id: id) else {
                throw StoreError.projectNotFound(project.key)
            }
            let shared = stored.name != project.name || stored.rules != project.rules
            stored.name = project.name
            stored.repoPath = project.repoPath
            stored.rules = project.rules
            if shared {
                stored.updatedAt = date
            }
            try stored.update(db)
            if shared {
                try Self.enqueue(db, [.project(stored.key)])
            }
            return stored
        }
    }

    /// The projects, in creation order.
    public func projects() throws -> [Project] {
        try writer.read { db in
            try Project.order(Column("id")).fetchAll(db)
        }
    }

    public func project(key: String) throws -> Project? {
        let key = key.uppercased()
        return try writer.read { db in
            try Project.filter(Column("key") == key).fetchOne(db)
        }
    }

    /// The project for a working directory, or the one named by `explicit`. See `ProjectResolver`.
    public func resolveProject(explicit: String?, directory: URL?) throws -> ResolvedProject {
        try ProjectResolver.resolve(explicit: explicit, directory: directory, projects: projects())
    }

    /// The project that the detection rules point to for this capture.
    public func matchProject(for context: CaptureContext) throws -> ProjectMatch? {
        ProjectMatcher.bestMatch(for: context, among: try projects())
    }

    /// The number of remarks in the project, by status. Statuses without remarks count 0.
    public func statusCounts(projectKey: String) throws -> [RemarkStatus: Int] {
        let key = projectKey.uppercased()
        return try writer.read { db in
            guard let project = try Project.filter(Column("key") == key).fetchOne(db) else {
                throw StoreError.projectNotFound(key)
            }
            var counts = Dictionary(uniqueKeysWithValues: RemarkStatus.allCases.map { ($0, 0) })
            let rows = try Row.fetchAll(
                db,
                sql: "SELECT status, COUNT(*) AS n FROM remark WHERE project_id = ? GROUP BY status",
                arguments: [project.id]
            )
            for row in rows {
                if let status = RemarkStatus(rawValue: row["status"]) {
                    counts[status] = row["n"]
                }
            }
            return counts
        }
    }

    // MARK: - Captures

    /// Saves a capture and creates its remarks, numbered within the project, with the `open` status.
    @discardableResult
    public func saveCapture(_ draft: CaptureDraft) throws -> SavedCapture {
        guard draft.windowWidth > 0, draft.windowHeight > 0, draft.scale > 0 else {
            throw StoreError.invalidWindowSize
        }
        let generalNote = draft.generalNote.trimmedNonEmpty
        var remarkDrafts = draft.remarks
        if remarkDrafts.isEmpty {
            guard let generalNote else { throw StoreError.emptyNote(number: 1) }
            remarkDrafts = [RemarkDraft(shape: .window, note: generalNote, triage: draft.triage)]
        }
        var notes: [String] = []
        for (index, remarkDraft) in remarkDrafts.enumerated() {
            guard let note = Optional(remarkDraft.note).trimmedNonEmpty else {
                throw StoreError.emptyNote(number: index + 1)
            }
            guard remarkDraft.shape.isValid else { throw StoreError.invalidShape(number: index + 1) }
            notes.append(note)
        }
        let shapes = remarkDrafts.map(\.shape)
        let notesToSave = notes
        let elements = remarkDrafts.map(\.element)
        let triages = remarkDrafts.map { $0.triage.isEmpty ? nil : $0.triage }

        return try writer.write { db in
            guard var project = try Project.fetchOne(db, id: draft.projectId), let projectId = project.id else {
                throw StoreError.projectNotFound("\(draft.projectId)")
            }
            var capture = Capture(
                id: draft.id,
                projectId: projectId,
                createdAt: draft.createdAt,
                appName: draft.context.appName,
                bundleId: draft.context.bundleId,
                windowTitle: draft.context.windowTitle,
                url: draft.context.url,
                windowWidth: draft.windowWidth,
                windowHeight: draft.windowHeight,
                scale: draft.scale,
                generalNote: generalNote,
                imagePath: draft.imagePath
            )
            capture.hiddenAreas = draft.hiddenAreas.isEmpty ? nil : draft.hiddenAreas
            capture.steps = draft.steps.isEmpty ? nil : draft.steps
            capture.consoleErrors = draft.consoleErrors.isEmpty ? nil : draft.consoleErrors
            try capture.insert(db)
            var changes: [SyncRecordID] = [.capture(capture.id)]

            var items: [RemarkItem] = []
            for (index, (shape, note)) in zip(shapes, notesToSave).enumerated() {
                project.remarkCounter += 1
                var remark = Remark(
                    id: nil,
                    projectId: projectId,
                    sequence: project.remarkCounter,
                    captureId: capture.id,
                    number: index + 1,
                    shape: shape,
                    note: note,
                    status: .open,
                    createdAt: draft.createdAt,
                    updatedAt: draft.createdAt,
                    closedAt: nil
                )
                remark.triage = triages[index]
                remark.element = elements[index]
                try remark.insert(db)
                var event = RemarkEvent(
                    id: nil, remarkId: remark.id!, author: .user, kind: .created,
                    body: nil, fromStatus: nil, toStatus: .open, files: nil, commitSha: nil,
                    createdAt: draft.createdAt
                )
                event.triage = triages[index]
                try event.insert(db)
                changes += [.remark(remark.uuid), .event(event.uuid)]
                items.append(RemarkItem(remark: remark, projectKey: project.key))
            }
            try project.update(db)
            try Self.enqueue(db, changes)
            return SavedCapture(capture: capture, remarks: items)
        }
    }

    // MARK: - Remarks

    /// The remarks, in creation order, filtered by project and by status.
    public func remarks(
        projectKey: String? = nil,
        statuses: Set<RemarkStatus>? = nil,
        limit: Int? = nil
    ) throws -> [RemarkItem] {
        try writer.read { db in
            try Self.fetchItems(db, projectKey: projectKey, statuses: statuses, limit: limit)
        }
    }

    /// The remarks, as `remarks(projectKey:statuses:limit:)` lists them, with their capture
    /// and their number of comments.
    public func summaries(
        projectKey: String? = nil,
        statuses: Set<RemarkStatus>? = nil,
        limit: Int? = nil
    ) throws -> [RemarkSummary] {
        try writer.read { db in
            let items = try Self.fetchItems(db, projectKey: projectKey, statuses: statuses, limit: limit)
            guard !items.isEmpty else { return [] }
            let captureIds = Set(items.map(\.remark.captureId))
            let captures = try Capture.fetchAll(db, keys: Array(captureIds))
            let capturesById = Dictionary(uniqueKeysWithValues: captures.map { ($0.id, $0) })
            let remarkIds = items.compactMap(\.remark.id)
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT remark_id, COUNT(*) AS n FROM remark_event
                    WHERE kind = ? AND remark_id IN (\(databaseQuestionMarks(count: remarkIds.count)))
                    GROUP BY remark_id
                    """,
                arguments: [EventKind.comment.rawValue] + StatementArguments(remarkIds)
            )
            let counts = Dictionary(uniqueKeysWithValues: rows.map { row in
                (row["remark_id"] as Int64, row["n"] as Int)
            })
            return try items.map { item in
                guard let capture = capturesById[item.remark.captureId] else {
                    throw StoreError.remarkNotFound(item.id)
                }
                return RemarkSummary(item: item, capture: capture, commentCount: counts[item.remark.id ?? 0] ?? 0)
            }
        }
    }

    /// The remark, its capture and its history.
    public func detail(of id: String) throws -> RemarkDetail {
        let remarkID = try Self.parse(id)
        return try writer.read { db in
            let (remark, project) = try Self.fetch(db, remarkID)
            guard let capture = try Capture.fetchOne(db, key: remark.captureId) else {
                throw StoreError.remarkNotFound(remarkID.description)
            }
            // By date: an event that came from another Mac may have been stored after later ones.
            let events = try RemarkEvent
                .filter(Column("remark_id") == remark.id)
                .order(Column("created_at"), Column("id"))
                .fetchAll(db)
            return RemarkDetail(
                item: RemarkItem(remark: remark, projectKey: project.key),
                capture: capture,
                events: events
            )
        }
    }

    /// Changes a remark's status when the transition is allowed, and records it in the history.
    ///
    /// Resuming a remark already in progress (`in_progress` to `in_progress`) changes nothing.
    @discardableResult
    public func setStatus(
        of id: String,
        to status: RemarkStatus,
        by author: Author,
        message: String? = nil,
        files: [String]? = nil,
        commitSha: String? = nil,
        at date: Date = Date()
    ) throws -> RemarkItem {
        let remarkID = try Self.parse(id)
        return try writer.write { db in
            let (stored, project) = try Self.fetch(db, remarkID)
            var remark = stored
            let previous = remark.status
            try TransitionRules.validate(
                remark: remarkID.description, from: previous, to: status, by: author, message: message
            )
            if previous == status {
                return RemarkItem(remark: remark, projectKey: project.key)
            }
            remark.status = status
            remark.updatedAt = date
            remark.closedAt = status.isClosed ? date : nil
            try remark.update(db)

            let changedFiles = files?.filter { !$0.isEmpty }
            var event = RemarkEvent(
                id: nil, remarkId: remark.id!, author: author, kind: .statusChange,
                body: message.trimmedNonEmpty, fromStatus: previous, toStatus: status,
                files: changedFiles?.isEmpty == false ? changedFiles : nil,
                commitSha: commitSha.trimmedNonEmpty, createdAt: date
            )
            try event.insert(db)
            try Self.enqueue(db, [.event(event.uuid)])
            return RemarkItem(remark: remark, projectKey: project.key)
        }
    }

    /// Adds a comment to the history, without changing the status.
    @discardableResult
    public func addComment(
        to id: String,
        by author: Author,
        message: String,
        at date: Date = Date()
    ) throws -> RemarkEvent {
        let remarkID = try Self.parse(id)
        guard let body = Optional(message).trimmedNonEmpty else { throw StoreError.emptyMessage }
        return try writer.write { db in
            var remark = try Self.fetch(db, remarkID).0
            remark.updatedAt = date
            try remark.update(db)
            var event = RemarkEvent(
                id: nil, remarkId: remark.id!, author: author, kind: .comment,
                body: body, fromStatus: nil, toStatus: nil, files: nil, commitSha: nil,
                createdAt: date
            )
            try event.insert(db)
            try Self.enqueue(db, [.event(event.uuid)])
            return event
        }
    }

    /// The remarks of a capture, by number.
    public func remarks(captureId: String) throws -> [RemarkItem] {
        try writer.read { db in
            guard let capture = try Capture.fetchOne(db, key: captureId),
                  let project = try Project.fetchOne(db, id: capture.projectId) else { return [] }
            return try Remark
                .filter(Column("capture_id") == captureId)
                .order(Column("number"))
                .fetchAll(db)
                .map { RemarkItem(remark: $0, projectKey: project.key) }
        }
    }

    /// How many remarks wait for the user: a question to answer, or a fix to check.
    public func waitingCount() throws -> Int {
        try writer.read { db in
            try Remark
                .filter([RemarkStatus.needsInfo.rawValue, RemarkStatus.readyForReview.rawValue].contains(Column("status")))
                .fetchCount(db)
        }
    }

    /// The ID of the latest event. It grows with every change, which is all the app needs
    /// to know when to read the database again.
    public func lastEventID() throws -> Int64 {
        try writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT MAX(id) FROM remark_event") ?? 0
        }
    }

    // MARK: - Internals

    private static func fetchItems(
        _ db: Database,
        projectKey: String?,
        statuses: Set<RemarkStatus>?,
        limit: Int?
    ) throws -> [RemarkItem] {
        let projects = try Project.fetchAll(db)
        let keys = Dictionary(uniqueKeysWithValues: projects.compactMap { p in p.id.map { ($0, p.key) } })
        var request = Remark.order(Column("id"))
        if let projectKey {
            let key = projectKey.uppercased()
            guard let project = projects.first(where: { $0.key == key }) else {
                throw StoreError.projectNotFound(key)
            }
            request = request.filter(Column("project_id") == project.id)
        }
        if let statuses {
            request = request.filter(statuses.map(\.rawValue).contains(Column("status")))
        }
        if let limit {
            request = request.limit(limit)
        }
        return try request.fetchAll(db).map { remark in
            RemarkItem(remark: remark, projectKey: keys[remark.projectId] ?? "?")
        }
    }

    static func parse(_ id: String) throws -> RemarkID {
        guard let remarkID = RemarkID(id) else { throw StoreError.invalidRemarkID(id) }
        return remarkID
    }

    static func fetch(_ db: Database, _ remarkID: RemarkID) throws -> (Remark, Project) {
        guard let project = try Project.filter(Column("key") == remarkID.projectKey).fetchOne(db),
              let remark = try Remark
                .filter(Column("project_id") == project.id && Column("sequence") == remarkID.sequence)
                .fetchOne(db)
        else {
            throw StoreError.remarkNotFound(remarkID.description)
        }
        return (remark, project)
    }
}
