import Testing
@testable import RetoucheCore

/// The allowed transitions, copied from the spec. Anything missing here is not allowed.
private let allowed: [Author: [RemarkStatus: [RemarkStatus: MessageRequirement]]] = [
    .claude: [
        .open: [.inProgress: .optional],
        .inProgress: [
            .inProgress: .optional,
            .needsInfo: .required,
            .readyForReview: .required,
            .open: .required,
        ],
    ],
    .user: [
        .open: [.discarded: .optional],
        .inProgress: [.open: .optional, .discarded: .optional],
        .needsInfo: [.open: .required, .discarded: .optional],
        .readyForReview: [.validated: .optional, .open: .required, .discarded: .optional],
        .validated: [.open: .required],
        .discarded: [.open: .optional],
    ],
]

@Suite("Status transitions")
struct TransitionTests {
    @Test("Every transition follows the spec table", arguments: Author.allCases, RemarkStatus.allCases)
    func matrix(author: Author, from: RemarkStatus) {
        for to in RemarkStatus.allCases {
            let expected = allowed[author]?[from]?[to]
            #expect(
                TransitionRules.requirement(from: from, to: to, by: author) == expected,
                "\(author.rawValue): \(from.rawValue) → \(to.rawValue)"
            )
        }
    }

    @Test("Claude can never close a remark", arguments: RemarkStatus.allCases)
    func claudeNeverCloses(from: RemarkStatus) {
        #expect(TransitionRules.requirement(from: from, to: .validated, by: .claude) == nil)
        #expect(TransitionRules.requirement(from: from, to: .discarded, by: .claude) == nil)
    }

    @Test("A blank message counts as missing")
    func blankMessageIsMissing() {
        #expect(throws: TransitionError.messageRequired(
            remark: "MA-1", from: .inProgress, to: .readyForReview, by: .claude
        )) {
            try TransitionRules.validate(
                remark: "MA-1", from: .inProgress, to: .readyForReview, by: .claude, message: " \n "
            )
        }
        #expect(throws: Never.self) {
            try TransitionRules.validate(
                remark: "MA-1", from: .inProgress, to: .readyForReview, by: .claude, message: "Added a margin"
            )
        }
    }

    @Test("Error messages read as is")
    func errorMessages() {
        let cases: [(TransitionError, String)] = [
            (.notAllowed(remark: "MA-12", from: .validated, to: .inProgress, by: .claude),
             "MA-12 is validated: only the user can reopen it."),
            (.notAllowed(remark: "MA-12", from: .readyForReview, to: .validated, by: .claude),
             "Only the user can set MA-12 to validated."),
            (.notAllowed(remark: "MA-12", from: .open, to: .readyForReview, by: .claude),
             "Set MA-12 to in_progress first."),
            (.notAllowed(remark: "MA-12", from: .needsInfo, to: .inProgress, by: .claude),
             "MA-12 is waiting for the user's answer (needs_info)."),
            (.notAllowed(remark: "MA-12", from: .readyForReview, to: .inProgress, by: .claude),
             "MA-12 is waiting for the user to check it (ready_for_review)."),
            (.notAllowed(remark: "MA-12", from: .open, to: .validated, by: .user),
             "Transition not allowed for MA-12: open → validated."),
            (.messageRequired(remark: "MA-12", from: .readyForReview, to: .open, by: .user),
             "A comment is required to reopen MA-12."),
        ]
        for (error, text) in cases {
            #expect(error.description == text)
        }
    }

    @Test("Only validated and discarded close a remark")
    func closedStatuses() {
        #expect(RemarkStatus.allCases.filter(\.isClosed) == [.validated, .discarded])
    }
}
