import Foundation

/// The `.retouche.json` file at the root of a repository: `{"project": "MA"}`.
///
/// It ties a repository to its project wherever the repository is checked out,
/// worktrees and clones included.
public struct ProjectLinkFile: Codable, Hashable, Sendable {
    public static let fileName = ".retouche.json"

    /// The project key.
    public var project: String

    public init(project: String) {
        self.project = project
    }
}

/// How a project was found.
public enum ProjectSource: Hashable, Sendable, CustomStringConvertible {
    /// Named by the caller.
    case explicit
    /// Named by a `.retouche.json` file, at this path.
    case linkFile(path: String)
    /// The project's repository, at this path, contains the working directory.
    case repository(path: String)

    public var description: String {
        switch self {
        case .explicit: "named explicitly"
        case let .linkFile(path): "from \(path)"
        case let .repository(path): "from its repository, \(path)"
        }
    }
}

public struct ResolvedProject: Hashable, Sendable {
    public var project: Project
    public var source: ProjectSource

    public init(project: Project, source: ProjectSource) {
        self.project = project
        self.source = source
    }
}

/// No project could be found. The text is written to be read as is, by Claude or by the user.
public enum ProjectResolutionError: Error, Hashable, Sendable, CustomStringConvertible, LocalizedError {
    case noProjects
    case unknownProject(key: String, known: [String])
    case invalidLinkFile(path: String)
    case linkFileUnknownProject(path: String, key: String, known: [String])
    case noProjectForDirectory(path: String?, known: [String])

    public var description: String {
        switch self {
        case .noProjects:
            "Retouche has no projects yet."
        case let .unknownProject(key, known):
            "Project not found: \(key). Known projects: \(known.joined(separator: ", "))."
        case let .invalidLinkFile(path):
            "\(path) is not valid: it should look like {\"project\": \"MA\"}."
        case let .linkFileUnknownProject(path, key, known):
            "\(path) names the project \(key), which Retouche does not know. Known projects: \(known.joined(separator: ", "))."
        case let .noProjectForDirectory(path, known):
            "No Retouche project for \(path ?? "this directory"). Pass a project key, or add a "
                + "\(ProjectLinkFile.fileName) file ({\"project\": \"MA\"}) at the root of the repository. "
                + "Known projects: \(known.joined(separator: ", "))."
        }
    }

    public var errorDescription: String? { description }
}

/// Finds the project a working directory belongs to.
public enum ProjectResolver {
    /// In this order:
    /// 1. the project named by `explicit`;
    /// 2. the project named by a `.retouche.json` file, in `directory` or one of its parents;
    /// 3. the project whose repository contains `directory`, the deepest one when repositories are nested.
    public static func resolve(
        explicit: String?,
        directory: URL?,
        projects: [Project]
    ) throws -> ResolvedProject {
        guard !projects.isEmpty else { throw ProjectResolutionError.noProjects }
        let known = projects.map(describe)

        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            let key = explicit.uppercased()
            guard let project = projects.first(where: { $0.key == key }) else {
                throw ProjectResolutionError.unknownProject(key: key, known: known)
            }
            return ResolvedProject(project: project, source: .explicit)
        }

        guard let directory else {
            throw ProjectResolutionError.noProjectForDirectory(path: nil, known: known)
        }
        let path = normalizedPath(directory)

        if let file = linkFile(from: URL(fileURLWithPath: path, isDirectory: true)) {
            guard let data = FileManager.default.contents(atPath: file.path),
                  let link = try? JSONDecoder().decode(ProjectLinkFile.self, from: data)
            else {
                throw ProjectResolutionError.invalidLinkFile(path: file.path)
            }
            let key = link.project.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            guard let project = projects.first(where: { $0.key == key }) else {
                throw ProjectResolutionError.linkFileUnknownProject(path: file.path, key: key, known: known)
            }
            return ResolvedProject(project: project, source: .linkFile(path: file.path))
        }

        let containing = projects.compactMap { project -> (Project, String)? in
            guard let repoPath = project.repoPath, !repoPath.isEmpty else { return nil }
            let root = normalizedPath(URL(fileURLWithPath: repoPath, isDirectory: true))
            return contains(root: root, path: path) ? (project, root) : nil
        }
        if let (project, root) = containing.max(by: { $0.1.count < $1.1.count }) {
            return ResolvedProject(project: project, source: .repository(path: root))
        }
        throw ProjectResolutionError.noProjectForDirectory(path: path, known: known)
    }

    /// The nearest `.retouche.json` file, in `directory` or one of its parents.
    public static func linkFile(from directory: URL) -> URL? {
        var current = directory.standardizedFileURL
        while true {
            let candidate = current.appendingPathComponent(ProjectLinkFile.fileName)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory), !isDirectory.boolValue {
                return candidate
            }
            let parent = current.deletingLastPathComponent().standardizedFileURL
            if parent.path == current.path { return nil }
            current = parent
        }
    }

    /// `MA (My App, /Users/me/code/myapp)`
    public static func describe(_ project: Project) -> String {
        if let repoPath = project.repoPath, !repoPath.isEmpty {
            return "\(project.key) (\(project.name), \(repoPath))"
        }
        return "\(project.key) (\(project.name))"
    }

    /// An absolute path without symbolic links, `.` or `..`, and without a trailing slash.
    static func normalizedPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// True when `path` is `root` or lies inside it.
    static func contains(root: String, path: String) -> Bool {
        guard root != "/" else { return false }
        return path == root || path.hasPrefix(root + "/")
    }
}
