import Foundation
import GRDB

/// What kind of feedback a remark is: it tells Claude whether to fix or to propose.
public enum RemarkNature: String, Codable, CaseIterable, Hashable, Sendable {
    /// Something is broken: Claude fixes it.
    case bug
    /// Something feels off, a matter of taste: Claude proposes options before changing anything.
    case impression

    public var label: String {
        switch self {
        case .bug: "Bug"
        case .impression: "Impression"
        }
    }
}

public enum RemarkCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case layout
    case visual
    case text
    case interaction
    case performance
    case accessibility

    public var label: String {
        switch self {
        case .layout: "Layout"
        case .visual: "Visual"
        case .text: "Text"
        case .interaction: "Interaction"
        case .performance: "Performance"
        case .accessibility: "Accessibility"
        }
    }
}

public enum RemarkPriority: String, Codable, CaseIterable, Hashable, Sendable {
    case high
    case normal
    case low

    public var label: String {
        switch self {
        case .high: "High"
        case .normal: "Normal"
        case .low: "Low"
        }
    }

    /// 0 for the most urgent.
    public var rank: Int {
        switch self {
        case .high: 0
        case .normal: 1
        case .low: 2
        }
    }
}

/// How the user sorts a remark. All of it is optional: a remark needs only its note.
public struct RemarkTriage: Codable, Hashable, Sendable {
    public var nature: RemarkNature?
    public var category: RemarkCategory?
    /// `nil` counts as normal.
    public var priority: RemarkPriority?

    public init(nature: RemarkNature? = nil, category: RemarkCategory? = nil, priority: RemarkPriority? = nil) {
        self.nature = nature
        self.category = category
        self.priority = priority
    }

    public var isEmpty: Bool { self == RemarkTriage() }

    /// What is set, in words: `Bug · Layout · High priority`. A normal priority goes without saying.
    public var labels: [String] {
        [
            nature?.label,
            category?.label,
            priority.flatMap { $0 == .normal ? nil : "\($0.label) priority" },
        ].compactMap { $0 }
    }

    private enum CodingKeys: String, CodingKey {
        case nature, category, priority
    }

    /// A value this version does not know, from a later one on another Mac, counts as not set.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: RawRepresentable>(_ key: CodingKeys) throws -> T? where T.RawValue == String {
            try container.decodeIfPresent(String.self, forKey: key).flatMap(T.init(rawValue:))
        }
        nature = try value(.nature)
        category = try value(.category)
        priority = try value(.priority)
    }
}

extension Remark {
    /// What the user set, or nothing.
    public var sorting: RemarkTriage { triage ?? RemarkTriage() }
}

extension RetoucheStore {
    /// Changes how a remark is sorted, and records it in its history: with iCloud sync, the latest
    /// change wins on every Mac. Setting what is already set changes nothing.
    @discardableResult
    public func setTriage(of id: String, to triage: RemarkTriage, at date: Date = Date()) throws -> RemarkItem {
        let remarkID = try Self.parse(id)
        return try writer.write { db in
            var (remark, project) = try Self.fetch(db, remarkID)
            guard remark.sorting != triage else { return RemarkItem(remark: remark, projectKey: project.key) }
            remark.triage = triage
            remark.updatedAt = date
            try remark.update(db)
            var event = RemarkEvent(
                id: nil, remarkId: remark.id!, author: .user, kind: .triage,
                body: nil, fromStatus: nil, toStatus: nil, files: nil, commitSha: nil, createdAt: date
            )
            event.triage = triage
            try event.insert(db)
            try Self.enqueue(db, [.event(event.uuid)])
            return RemarkItem(remark: remark, projectKey: project.key)
        }
    }
}
