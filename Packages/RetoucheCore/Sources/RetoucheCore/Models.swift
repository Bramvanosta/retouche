import Foundation
import GRDB

/// A project: an app or a website under review, tied to its repository.
public struct Project: Codable, Hashable, Sendable, Identifiable {
    public var id: Int64?
    /// Short upper-case key (`MA`), the prefix of remark IDs (`MA-12`).
    public var key: String
    public var name: String
    /// Absolute path of the repository, so the MCP server can find the project from a Claude Code session.
    public var repoPath: String?
    public var rules: [DetectionRule]
    /// Number of the last remark created in the project.
    public var remarkCounter: Int
    public var createdAt: Date
    /// When its name or its rules last changed: with iCloud sync, the latest change wins.
    public var updatedAt: Date
}

/// A window capture, which holds one or more remarks.
public struct Capture: Codable, Hashable, Sendable, Identifiable {
    /// Lower-case UUID, chosen before saving so it can name the image folder.
    public var id: String
    public var projectId: Int64
    public var createdAt: Date
    public var appName: String?
    public var bundleId: String?
    public var windowTitle: String?
    public var url: String?
    /// Window width, in points.
    public var windowWidth: Double
    /// Window height, in points.
    public var windowHeight: Double
    /// Pixels per point: 2 on a Retina display.
    public var scale: Double
    /// Optional context for the whole capture.
    public var generalNote: String?
    /// Path of the original image, relative to the data folder (`captures/<id>/original.png`).
    public var imagePath: String
    /// The areas the user hid before saving, as rectangles: the image never held them.
    public var hiddenAreas: [Shape]? = nil
    /// What the user did in the window before capturing it.
    public var steps: [ReproStep]? = nil
    /// What the page logged as errors before it, from the browser extension.
    public var consoleErrors: [ConsoleError]? = nil

    public var context: CaptureContext {
        CaptureContext(appName: appName, bundleId: bundleId, windowTitle: windowTitle, url: url)
    }
}

/// A remark: a shape on a capture, a note, a status.
public struct Remark: Codable, Hashable, Sendable, Identifiable {
    public var id: Int64?
    /// The same on every Mac, unlike `id` and `sequence`.
    public var uuid: String = UUID().uuidString.lowercased()
    public var projectId: Int64
    /// Number within the project: 12 for `MA-12`.
    public var sequence: Int
    public var captureId: String
    /// Number shown on the capture, starting at 1.
    public var number: Int
    public var shape: Shape
    public var note: String
    public var status: RemarkStatus
    public var createdAt: Date
    public var updatedAt: Date
    /// When the remark was validated or discarded.
    public var closedAt: Date?
    /// How the user sorts it: the latest one in its history.
    public var triage: RemarkTriage? = nil
    /// The element of the page it points at, from the browser extension.
    public var element: PageElement? = nil
}

public enum EventKind: String, Codable, Hashable, Sendable {
    case created
    case comment
    case statusChange = "status_change"
    /// The remark got a new number: another Mac had given its number to an earlier remark.
    /// `body` holds the former ID.
    case renumbered
    /// The user attached a capture to the remark, say while checking a fix: `captureId` names it,
    /// `shapes` what they drew on it, `body` their comment.
    case attachment
    /// The user changed how the remark is sorted: `triage` holds the whole of it.
    case triage
}

/// What an attached capture is for, when it is not just more to look at.
public enum AttachmentRole: String, Codable, Hashable, Sendable {
    /// The same window as the remark's capture, taken again while checking the fix.
    case after
}

/// One entry in a remark's history.
public struct RemarkEvent: Codable, Hashable, Sendable, Identifiable {
    public var id: Int64?
    /// The same on every Mac, unlike `id`.
    public var uuid: String = UUID().uuidString.lowercased()
    public var remarkId: Int64
    public var author: Author
    public var kind: EventKind
    public var body: String?
    public var fromStatus: RemarkStatus?
    public var toStatus: RemarkStatus?
    /// Files changed, when Claude hands a remark over for review.
    public var files: [String]?
    public var commitSha: String?
    public var createdAt: Date
    /// A status change that did not apply: on another Mac, an earlier change had already
    /// moved the remark to a status this one cannot follow.
    public var overridden: Bool = false
    /// The capture an attachment adds to the remark.
    public var captureId: String? = nil
    /// What the user drew on the attached capture.
    public var shapes: [Shape]? = nil
    /// What the attached capture is for.
    public var role: AttachmentRole? = nil
    /// How the remark is sorted from then on: set when it is created, or changed later.
    public var triage: RemarkTriage? = nil
}

// MARK: - Persistence

extension RemarkStatus: DatabaseValueConvertible {}
extension Author: DatabaseValueConvertible {}
extension EventKind: DatabaseValueConvertible {}
extension AttachmentRole: DatabaseValueConvertible {}

/// snake_case columns in the database, camelCase properties in the code.
public protocol SnakeCaseRecord: FetchableRecord, EncodableRecord {}

extension SnakeCaseRecord {
    public static var databaseColumnDecodingStrategy: DatabaseColumnDecodingStrategy { .convertFromSnakeCase }
    public static var databaseColumnEncodingStrategy: DatabaseColumnEncodingStrategy { .convertToSnakeCase }
}

extension Project: SnakeCaseRecord, MutablePersistableRecord {
    public static let databaseTableName = "project"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension Capture: SnakeCaseRecord, PersistableRecord {
    public static let databaseTableName = "capture"
}

extension Remark: SnakeCaseRecord, MutablePersistableRecord {
    public static let databaseTableName = "remark"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension RemarkEvent: SnakeCaseRecord, MutablePersistableRecord {
    public static let databaseTableName = "remark_event"

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
