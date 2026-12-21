import Foundation

/// A remark's status, worked out from its whole history.
///
/// With two Macs, the history of a remark is the union of what each one wrote, and the
/// same set of events must give the same status everywhere. The events are taken in date
/// order; each status change applies when the transition rules allow it from the status
/// reached so far, whatever status it was made from. One that does not apply stays in the
/// history, marked as overridden: on another Mac, an earlier change got there first.
public enum RemarkReplay {
    public struct Outcome: Hashable, Sendable {
        public var status: RemarkStatus
        public var updatedAt: Date
        public var closedAt: Date?
        public var triage: RemarkTriage?
        /// The UUIDs of the status changes that did not apply.
        public var overridden: Set<String>
    }

    /// The order every Mac agrees on: by date, creation first, then by UUID.
    public static func ordered(_ events: [RemarkEvent]) -> [RemarkEvent] {
        events.sorted { a, b in
            if a.createdAt != b.createdAt { return a.createdAt < b.createdAt }
            let aFirst = a.kind == .created, bFirst = b.kind == .created
            if aFirst != bFirst { return aFirst }
            return a.uuid < b.uuid
        }
    }

    public static func replay(_ events: [RemarkEvent], createdAt: Date) -> Outcome {
        var outcome = Outcome(status: .open, updatedAt: createdAt, closedAt: nil, triage: nil, overridden: [])
        for event in ordered(events) {
            outcome.updatedAt = max(outcome.updatedAt, event.createdAt)
            outcome.triage = event.triage ?? outcome.triage
            guard event.kind == .statusChange, let target = event.toStatus else { continue }
            guard TransitionRules.requirement(from: outcome.status, to: target, by: event.author) != nil else {
                outcome.overridden.insert(event.uuid)
                continue
            }
            if target != outcome.status {
                outcome.status = target
                outcome.closedAt = target.isClosed ? event.createdAt : nil
            }
        }
        return outcome
    }
}
