import Foundation

/// What an allowed transition asks of the message that comes with it.
public enum MessageRequirement: Hashable, Sendable {
    case required
    case optional
}

/// The allowed status transitions, and who may make them.
///
/// Claude moves a remark forward; only the user closes it.
/// Claude can never set `validated` or `discarded`, nor touch a remark
/// that is waiting for the user.
public enum TransitionRules {
    /// Returns `nil` when the transition is not allowed for this author.
    public static func requirement(
        from: RemarkStatus,
        to: RemarkStatus,
        by author: Author
    ) -> MessageRequirement? {
        switch author {
        case .claude:
            switch (from, to) {
            // Take a remark, or resume one left in progress.
            case (.open, .inProgress), (.inProgress, .inProgress):
                return .optional
            // Ask a question, hand the remark over for review, or give it back.
            case (.inProgress, .needsInfo), (.inProgress, .readyForReview), (.inProgress, .open):
                return .required
            default:
                return nil
            }
        case .user:
            switch (from, to) {
            // Put back a remark left in progress, restore a discarded remark.
            case (.inProgress, .open), (.discarded, .open):
                return .optional
            // Answer a question, reopen a remark under review or already validated.
            case (.needsInfo, .open), (.readyForReview, .open), (.validated, .open):
                return .required
            case (.readyForReview, .validated):
                return .optional
            case (.open, .discarded), (.inProgress, .discarded), (.needsInfo, .discarded), (.readyForReview, .discarded):
                return .optional
            default:
                return nil
            }
        }
    }

    /// Throws a `TransitionError` when the transition is not allowed, or when its message is missing.
    public static func validate(
        remark remarkID: String,
        from: RemarkStatus,
        to: RemarkStatus,
        by author: Author,
        message: String?
    ) throws {
        guard let requirement = requirement(from: from, to: to, by: author) else {
            throw TransitionError.notAllowed(remark: remarkID, from: from, to: to, by: author)
        }
        if requirement == .required, message.trimmedNonEmpty == nil {
            throw TransitionError.messageRequired(remark: remarkID, from: from, to: to, by: author)
        }
    }
}

/// A refused transition. The text is written to be read as is, by Claude or by the user.
public enum TransitionError: Error, Hashable, Sendable {
    case notAllowed(remark: String, from: RemarkStatus, to: RemarkStatus, by: Author)
    case messageRequired(remark: String, from: RemarkStatus, to: RemarkStatus, by: Author)
}

extension TransitionError: CustomStringConvertible, LocalizedError {
    public var errorDescription: String? { description }

    public var description: String {
        switch self {
        case let .notAllowed(remark, from, to, author):
            if author == .claude {
                if to.isClosed {
                    return "Only the user can set \(remark) to \(to.rawValue)."
                }
                switch from {
                case .validated, .discarded:
                    return "\(remark) is \(from.rawValue): only the user can reopen it."
                case .needsInfo:
                    return "\(remark) is waiting for the user's answer (needs_info)."
                case .readyForReview:
                    return "\(remark) is waiting for the user to check it (ready_for_review)."
                case .open where to != .inProgress:
                    return "Set \(remark) to in_progress first."
                default:
                    break
                }
            }
            return "Transition not allowed for \(remark): \(from.rawValue) → \(to.rawValue)."

        case let .messageRequired(remark, from, to, author):
            switch (author, to) {
            case (.claude, .readyForReview):
                return "A message is required to set \(remark) to ready_for_review: what changed, and how to check it."
            case (.claude, .needsInfo):
                return "A message is required to set \(remark) to needs_info: the question to ask."
            case (.claude, .open):
                return "A message is required to give \(remark) back: why it could not be done."
            case (.user, .open) where from == .needsInfo:
                return "An answer is required to reply to the question on \(remark)."
            case (.user, .open):
                return "A comment is required to reopen \(remark)."
            default:
                return "A message is required to set \(remark) to \(to.rawValue)."
            }
        }
    }
}

extension Optional where Wrapped == String {
    /// The string without surrounding whitespace, or `nil` when it is missing or blank.
    var trimmedNonEmpty: String? {
        guard let trimmed = self?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
