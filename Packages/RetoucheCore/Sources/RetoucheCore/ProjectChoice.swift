import Foundation

/// The project the note panel proposes for a new capture, and why.
public struct ProjectChoice: Hashable, Sendable {
    public enum Reason: Hashable, Sendable {
        /// A detection rule of the project matches the capture.
        case rule(DetectionRule)
        /// No rule matches: the project the user filed the last capture under.
        case lastUsed
        /// No rule matches and no project was used before, or it no longer exists.
        case none
    }

    public var projectId: Int64?
    public var reason: Reason

    public init(projectId: Int64?, reason: Reason) {
        self.projectId = projectId
        self.reason = reason
    }

    /// The rules first, then the last project used, then the first project.
    public static func initial(
        for context: CaptureContext,
        projects: [Project],
        lastUsedProjectId: Int64?
    ) -> ProjectChoice {
        if let match = ProjectMatcher.bestMatch(for: context, among: projects) {
            return ProjectChoice(projectId: match.projectId, reason: .rule(match.rule))
        }
        if let lastUsedProjectId, projects.contains(where: { $0.id == lastUsedProjectId }) {
            return ProjectChoice(projectId: lastUsedProjectId, reason: .lastUsed)
        }
        return ProjectChoice(projectId: projects.first?.id, reason: .none)
    }

    /// The rule to offer to remember when the user files this capture under `projectId`:
    /// `nil` when the rules already lead there, when there is nothing to suggest,
    /// or when the suggested rule would not be enough to win over another project's rule.
    public static func ruleToRemember(
        for context: CaptureContext,
        projectId: Int64,
        projects: [Project]
    ) -> DetectionRule? {
        if ProjectMatcher.bestMatch(for: context, among: projects)?.projectId == projectId {
            return nil
        }
        guard let rule = DetectionRule.suggestion(for: context),
              let index = projects.firstIndex(where: { $0.id == projectId }),
              !projects[index].rules.contains(rule)
        else { return nil }
        var withRule = projects
        withRule[index].rules.append(rule)
        guard ProjectMatcher.bestMatch(for: context, among: withRule)?.projectId == projectId else {
            return nil
        }
        return rule
    }
}

extension DetectionRule {
    /// How the rule reads in the interface: `URL localhost:3000`, `App com.example.myapp`, `Title /Admin/`.
    public var label: String {
        switch self {
        case let .url(pattern): "URL \(pattern)"
        case let .bundleId(pattern): "App \(pattern)"
        case let .title(pattern): "Title /\(pattern)/"
        }
    }
}
