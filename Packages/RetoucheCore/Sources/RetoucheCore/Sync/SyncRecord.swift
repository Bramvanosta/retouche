import Foundation

/// The kinds of records two Macs share through iCloud. The raw values name the CloudKit record types.
public enum SyncRecordType: String, CaseIterable, Codable, Hashable, Sendable {
    /// Whether a record of this type can change once made, on any Mac: its copies are then merged.
    public var isMutable: Bool { self == .project || self == .remark || self == .checklist }

    case project = "Project"
    case capture = "Capture"
    case remark = "Remark"
    case event = "RemarkEvent"
    case checklist = "Checklist"
}

/// A shared record's identity: its type and the ID it has on every Mac.
///
/// A project is known by its key, which never changes, so that two Macs that each created
/// the same project share it. A capture by its ID, a remark and an event by their UUID.
public struct SyncRecordID: Hashable, Sendable, Codable, CustomStringConvertible {
    public var type: SyncRecordType
    public var id: String

    public init(type: SyncRecordType, id: String) {
        self.type = type
        self.id = id
    }

    public static func project(_ key: String) -> Self { Self(type: .project, id: key.uppercased()) }
    public static func capture(_ id: String) -> Self { Self(type: .capture, id: id) }
    public static func remark(_ uuid: String) -> Self { Self(type: .remark, id: uuid) }
    public static func event(_ uuid: String) -> Self { Self(type: .event, id: uuid) }
    public static func checklist(_ id: String) -> Self { Self(type: .checklist, id: id) }

    /// `Remark-<uuid>`: unique in the zone across all types, as CloudKit requires.
    public var recordName: String { "\(type.rawValue)-\(id)" }

    public init?(recordName: String) {
        guard let dash = recordName.firstIndex(of: "-"),
              let type = SyncRecordType(rawValue: String(recordName[..<dash])) else { return nil }
        let id = String(recordName[recordName.index(after: dash)...])
        guard !id.isEmpty else { return nil }
        self.init(type: type, id: id)
    }

    public var description: String { recordName }
}

/// A field value, of a type CloudKit stores as is.
public enum SyncValue: Hashable, Sendable, Codable {
    case string(String)
    case int(Int64)
    case double(Double)
    case date(Date)
    case strings([String])
}

/// A shared record as plain values: the app turns it into a `CKRecord` and back.
///
/// A capture's image is not among its fields: the app sends `original.png` as the record's
/// `image` asset, and writes it into the data folder before handing the record over.
public struct SyncRecord: Hashable, Sendable, Codable {
    public var id: SyncRecordID
    public var fields: [String: SyncValue]

    public init(id: SyncRecordID, fields: [String: SyncValue]) {
        self.id = id
        self.fields = fields
    }

    /// The name of a capture record's image asset.
    public static let imageAsset = "image"
    /// The files a capture record carries as assets, by field: where each goes, for a capture's ID.
    /// All but the image are optional.
    public static let assets: [(field: String, path: @Sendable (String) -> String)] = [
        (imageAsset, CaptureFiles.original(captureId:)),
        ("clip", CaptureFiles.clip(captureId:)),
        ("storyboard", CaptureFiles.storyboard(captureId:)),
    ]

    func string(_ key: String) -> String? {
        if case let .string(value)? = fields[key] { return value }
        return nil
    }

    func int(_ key: String) -> Int? {
        if case let .int(value)? = fields[key] { return Int(value) }
        return nil
    }

    func double(_ key: String) -> Double? {
        switch fields[key] {
        case let .double(value)?: value
        case let .int(value)?: Double(value)
        default: nil
        }
    }

    func date(_ key: String) -> Date? {
        if case let .date(value)? = fields[key] { return value }
        return nil
    }

    func strings(_ key: String) -> [String]? {
        if case let .strings(value)? = fields[key] { return value }
        return nil
    }
}

/// A change waiting to be sent: `seq` orders the changes, and tells a newer change of the same
/// record from the one already handed to the sync engine.
public struct PendingSyncChange: Hashable, Sendable {
    public var seq: Int64
    public var id: SyncRecordID
    /// The record is to be deleted from iCloud, not saved.
    public var isDeletion = false
}

/// What applying received records changed.
public struct SyncApplyResult: Hashable, Sendable {
    /// Captures with new remarks: their focus and close-up images are to be drawn on this Mac.
    public var capturesToRender: Set<String> = []
    /// Remarks that took a new number, by former ID (`MA-13`) and new ID.
    public var renumbered: [String: String] = [:]
    /// Records still waiting for the ones they depend on (a remark before its capture).
    public var waiting = 0
    /// Records that could not be read, or that belong to a deleted project, left aside.
    public var discarded = 0
    /// Captures deleted with their project: their image folders are to be removed.
    public var deletedCaptures: Set<String> = []
    /// True when anything shown changed.
    public var changed = false
}
