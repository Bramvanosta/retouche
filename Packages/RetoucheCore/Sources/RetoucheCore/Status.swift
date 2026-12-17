import Foundation

/// The status of a remark. Raw values are the ones stored in the database and used by the MCP server.
public enum RemarkStatus: String, Codable, CaseIterable, Hashable, Sendable {
    /// To be fixed.
    case open
    /// Claude is working on it.
    case inProgress = "in_progress"
    /// Claude is waiting for an answer from the user.
    case needsInfo = "needs_info"
    /// Fixed by Claude, waiting for the user to check it.
    case readyForReview = "ready_for_review"
    /// Checked by the user: closed.
    case validated
    /// Dropped by the user: closed.
    case discarded

    /// A validated or discarded remark is closed.
    public var isClosed: Bool { self == .validated || self == .discarded }

    /// Label shown in the app.
    public var label: String {
        switch self {
        case .open: "To do"
        case .inProgress: "In progress"
        case .needsInfo: "Question"
        case .readyForReview: "To review"
        case .validated: "Validated"
        case .discarded: "Discarded"
        }
    }
}

/// Who acts on a remark: the user from the app, or Claude through the MCP server.
public enum Author: String, Codable, CaseIterable, Hashable, Sendable {
    case user
    case claude
}
