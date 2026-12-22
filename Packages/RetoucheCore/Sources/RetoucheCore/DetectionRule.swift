import Foundation

/// What the app knows about the captured window, to find its project.
public struct CaptureContext: Codable, Hashable, Sendable {
    public var appName: String?
    public var bundleId: String?
    public var windowTitle: String?
    /// The URL of the active tab, for a browser.
    public var url: String?

    public init(appName: String? = nil, bundleId: String? = nil, windowTitle: String? = nil, url: String? = nil) {
        self.appName = appName
        self.bundleId = bundleId
        self.windowTitle = windowTitle
        self.url = url
    }
}

/// A rule that ties a capture to a project.
public enum DetectionRule: Hashable, Sendable {
    /// Pattern on the host, port and path of the URL, where `*` stands for any run of characters.
    ///
    /// Without a `/`, the pattern only covers the host and port: `localhost:3000` matches every page.
    /// The scheme (`https://`), the query and the fragment are ignored, and so is case.
    case url(String)
    /// Pattern on the app identifier (bundle id), where `*` stands for any run of characters.
    case bundleId(String)
    /// Regular expression searched in the window title.
    case title(String)

    /// The rule's pattern, whatever its type.
    public var pattern: String {
        switch self {
        case let .url(pattern), let .bundleId(pattern), let .title(pattern): pattern
        }
    }

    /// True when the rule applies to this capture.
    public func matches(_ context: CaptureContext) -> Bool {
        switch self {
        case let .url(pattern):
            guard let url = context.url, let target = URLTarget(url) else { return false }
            let normalized = URLTarget.normalizePattern(pattern)
            let subject = normalized.contains("/") ? target.hostPortAndPath : target.hostPort
            return Glob.matches(normalized, subject)
        case let .bundleId(pattern):
            guard let bundleId = context.bundleId else { return false }
            return Glob.matches(pattern.lowercased(), bundleId.lowercased())
        case let .title(pattern):
            guard let title = context.windowTitle, let regex = try? Regex(pattern) else { return false }
            return title.firstMatch(of: regex) != nil
        }
    }

    /// Throws a `RuleError` when the pattern is blank, or when the regular expression does not compile.
    public func validate() throws {
        guard !pattern.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw RuleError.emptyPattern
        }
        if case let .title(pattern) = self {
            do {
                _ = try Regex(pattern)
            } catch {
                throw RuleError.invalidRegex(pattern)
            }
        }
    }

    /// How precise the rule is, to choose between several matching projects.
    ///
    /// A URL rule beats a title rule, which beats an app rule.
    /// For the same type, the pattern with the most fixed characters wins.
    var specificity: Specificity {
        switch self {
        case let .url(pattern):
            Specificity(rank: 3, literalCount: URLTarget.normalizePattern(pattern).filter { $0 != "*" }.count)
        case let .title(pattern):
            Specificity(rank: 2, literalCount: pattern.count)
        case let .bundleId(pattern):
            Specificity(rank: 1, literalCount: pattern.filter { $0 != "*" }.count)
        }
    }

    /// The rule to offer when the user files a capture by hand: the URL host, otherwise the bundle id.
    /// Nothing for a browser whose URL is unknown, since it serves every project.
    public static func suggestion(for context: CaptureContext) -> DetectionRule? {
        if let url = context.url, let target = URLTarget(url), !target.hostPort.isEmpty {
            return .url(target.hostPort)
        }
        guard let bundleId = context.bundleId, !bundleId.isEmpty else { return nil }
        if BrowserKind(bundleId: bundleId) != nil { return nil }
        return .bundleId(bundleId)
    }
}

struct Specificity: Comparable {
    let rank: Int
    let literalCount: Int

    static func < (lhs: Specificity, rhs: Specificity) -> Bool {
        (lhs.rank, lhs.literalCount) < (rhs.rank, rhs.literalCount)
    }
}

extension DetectionRule: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, pattern
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let pattern = try container.decode(String.self, forKey: .pattern)
        switch try container.decode(String.self, forKey: .type) {
        case "url": self = .url(pattern)
        case "bundle_id": self = .bundleId(pattern)
        case "title": self = .title(pattern)
        case let type:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unknown rule type: \(type)"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let type = switch self {
        case .url: "url"
        case .bundleId: "bundle_id"
        case .title: "title"
        }
        try container.encode(type, forKey: .type)
        try container.encode(pattern, forKey: .pattern)
    }
}

/// A refused rule.
public enum RuleError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    case emptyPattern
    case invalidRegex(String)

    public var description: String {
        switch self {
        case .emptyPattern: "The rule pattern is empty."
        case let .invalidRegex(pattern): "The regular expression \"\(pattern)\" is not valid."
        }
    }

    public var errorDescription: String? { description }
}

/// The project chosen for a capture, and the rule that pointed to it.
public struct ProjectMatch: Hashable, Sendable {
    public let projectId: Int64
    public let rule: DetectionRule
}

public enum ProjectMatcher {
    /// The project whose most specific rule matches the capture.
    /// For equal specificity, the first project in the list wins.
    public static func bestMatch(for context: CaptureContext, among projects: [Project]) -> ProjectMatch? {
        var best: (match: ProjectMatch, specificity: Specificity)?
        for project in projects {
            guard let projectId = project.id else { continue }
            for rule in project.rules where rule.matches(context) {
                let specificity = rule.specificity
                if best == nil || best!.specificity < specificity {
                    best = (ProjectMatch(projectId: projectId, rule: rule), specificity)
                }
            }
        }
        return best?.match
    }
}

/// The part of a URL that rules apply to.
struct URLTarget: Hashable {
    /// `localhost:3000`, `app.example.com`. Empty for a `file://` URL.
    let hostPort: String
    /// `localhost:3000/login`. The path is `/` when empty.
    let hostPortAndPath: String

    init?(_ string: String) {
        guard let components = URLComponents(string: string.trimmingCharacters(in: .whitespaces)),
              components.scheme != nil else { return nil }
        var hostPort = (components.host ?? "").lowercased()
        if let port = components.port {
            hostPort += ":\(port)"
        }
        let path = components.path.isEmpty ? "/" : components.path
        guard !hostPort.isEmpty || path != "/" else { return nil }
        self.hostPort = hostPort
        self.hostPortAndPath = (hostPort + path).lowercased()
    }

    /// The pattern in lower case, without its scheme.
    static func normalizePattern(_ pattern: String) -> String {
        var normalized = pattern.trimmingCharacters(in: .whitespaces).lowercased()
        if let range = normalized.range(of: "://") {
            normalized = String(normalized[range.upperBound...])
        }
        return normalized
    }
}

/// Pattern matching where `*` stands for any run of characters, including none.
enum Glob {
    static func matches(_ pattern: String, _ text: String) -> Bool {
        let pattern = Array(pattern)
        let text = Array(text)
        var p = 0
        var t = 0
        var lastStar: Int?
        var textAtStar = 0
        while t < text.count {
            if p < pattern.count, pattern[p] == "*" {
                lastStar = p
                textAtStar = t
                p += 1
            } else if p < pattern.count, pattern[p] == text[t] {
                p += 1
                t += 1
            } else if let star = lastStar {
                p = star + 1
                textAtStar += 1
                t = textAtStar
            } else {
                return false
            }
        }
        while p < pattern.count, pattern[p] == "*" {
            p += 1
        }
        return p == pattern.count
    }
}

/// The browsers whose URL the app can read, and how to ask for it.
public enum BrowserKind: String, Hashable, Sendable {
    /// `URL of current tab of front window`
    case safari
    /// `URL of active tab of front window`
    case chromium
    /// Firefox and Zen do not expose the URL: it comes from the browser extension, or the app falls
    /// back on the window title.
    case firefox

    public init?(bundleId: String) {
        switch bundleId.lowercased() {
        case "com.apple.safari", "com.apple.safaritechnologypreview":
            self = .safari
        case "com.google.chrome", "com.google.chrome.canary", "com.microsoft.edgemac",
             "com.brave.browser", "company.thebrowser.browser", "com.vivaldi.vivaldi",
             "com.operasoftware.opera", "org.chromium.chromium":
            self = .chromium
        case "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
             "app.zen-browser.zen":
            self = .firefox
        default:
            return nil
        }
    }
}
