import ArgumentParser
import Foundation
import RetoucheCore

/// `retouche`: the user's side of Retouche, from the terminal.
///
/// Until the macOS app can capture and review, it adds remarks from screenshots and closes the loop:
/// validate, reopen, answer, discard. It works on the same database as the app and the MCP server.
@main
struct RetoucheCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "retouche",
        abstract: "Add and review Retouche remarks from the terminal.",
        discussion: """
            Works on the same data as the Retouche app and the MCP server: $RETOUCHE_HOME, \
            or ~/Library/Application Support/Retouche.
            """,
        version: "0.1.0",
        subcommands: [
            ProjectCommand.self,
            AddCommand.self,
            ListCommand.self,
            ShowCommand.self,
            ValidateCommand.self,
            ReopenCommand.self,
            CommentCommand.self,
            DiscardCommand.self,
        ]
    )
}

// MARK: - Projects

struct ProjectCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "project",
        abstract: "List or add projects.",
        subcommands: [ProjectListCommand.self, ProjectAddCommand.self],
        defaultSubcommand: ProjectListCommand.self
    )
}

struct ProjectListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List the projects.")

    func run() throws {
        let store = try RetoucheStore.openDefault()
        let projects = try store.projects()
        if projects.isEmpty {
            print("No projects yet. Add one with: retouche project add <KEY> <name> --repo <path>")
            return
        }
        for project in projects {
            let counts = try store.statusCounts(projectKey: project.key)
            let summary = RemarkStatus.allCases
                .filter { counts[$0, default: 0] > 0 }
                .map { "\(counts[$0, default: 0]) \($0.rawValue)" }
                .joined(separator: ", ")
            print("\(project.key.padding(6))  \(project.name)\(project.repoPath.map { "  (\($0))" } ?? "")")
            if !summary.isEmpty {
                print("        \(summary)")
            }
        }
    }
}

struct ProjectAddCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Add a project.",
        discussion: """
            The key prefixes remark IDs: MA gives MA-1, MA-2… The repository path lets the MCP server \
            find the project from a Claude Code session started in it.
            """
    )

    @Argument(help: "Short key: one letter, then up to five letters or digits (MA, SHOP2).")
    var key: String

    @Argument(help: "Name of the project.")
    var name: String

    @Option(help: "Path of the repository.")
    var repo: String?

    @Option(name: .customLong("url"), help: "Detection rule: URL pattern, * for any text (localhost:3000, *.myapp.com).")
    var urls: [String] = []

    @Option(name: .customLong("bundle-id"), help: "Detection rule: app bundle ID pattern (com.example.myapp).")
    var bundleIds: [String] = []

    @Option(name: .customLong("title"), help: "Detection rule: regular expression on the window title.")
    var titles: [String] = []

    func run() throws {
        let store = try RetoucheStore.openDefault()
        let repoPath = repo.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let rules = urls.map(DetectionRule.url) + bundleIds.map(DetectionRule.bundleId) + titles.map(DetectionRule.title)
        let project = try store.createProject(key: key, name: name, repoPath: repoPath, rules: rules)
        print("Project \(project.key) added: \(project.name)\(repoPath.map { ", \($0)" } ?? "").")
    }
}

// MARK: - Remarks

struct AddCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "add",
        abstract: "Add a remark from a screenshot of a window.",
        discussion: """
            The remark targets the whole window, with your note. Without --project, the project comes \
            from the detection rules (with --url, --app or --bundle-id), then from the current directory.
            """
    )

    @Argument(help: "PNG screenshot of the window.")
    var image: String

    @Option(name: [.short, .long], help: "What is wrong, or what you want.")
    var note: String

    @Option(name: [.short, .long], help: "Project key.")
    var project: String?

    @Option(help: "URL of the page.")
    var url: String?

    @Option(help: "Name of the app.")
    var app: String?

    @Option(name: .customLong("bundle-id"), help: "Bundle ID of the app.")
    var bundleId: String?

    @Option(help: "Title of the window.")
    var title: String?

    @Option(help: "Pixels per point. Default: read from the image, else 1.")
    var scale: Double?

    @Option(help: "bug, to be fixed, or impression, for which Claude proposes options first.")
    var nature: RemarkNature?

    @Option(help: "What it is about.")
    var category: RemarkCategory?

    @Option(help: "How urgent it is: Claude takes high ones first.")
    var priority: RemarkPriority?

    func run() throws {
        let store = try RetoucheStore.openDefault()
        let imageURL = URL(fileURLWithPath: image)
        let data = try Data(contentsOf: imageURL)
        guard let info = PNGInfo(data: data) else {
            throw ValidationError("\(image) is not a PNG image.")
        }
        let scale = self.scale ?? info.scale ?? 1
        guard scale > 0 else { throw ValidationError("--scale must be positive.") }

        let context = CaptureContext(appName: app, bundleId: bundleId, windowTitle: title, url: url)
        let target = try findProject(store: store, context: context)

        let captureId = UUID().uuidString.lowercased()
        let saved = try store.saveCapture(
            CaptureDraft(
                id: captureId,
                projectId: target.id!,
                context: context,
                windowWidth: Double(info.width) / scale,
                windowHeight: Double(info.height) / scale,
                scale: scale,
                generalNote: note,
                imagePath: CaptureFiles.original(captureId: captureId),
                remarks: [],
                triage: RemarkTriage(nature: nature, category: category, priority: priority)
            ),
            imageData: data
        )
        print("\(saved.remarks[0].id) added to \(target.name).")
    }

    private func findProject(store: RetoucheStore, context: CaptureContext) throws -> Project {
        if let project {
            return try store.resolveProject(explicit: project, directory: nil).project
        }
        if let match = try store.matchProject(for: context),
           let matched = try store.projects().first(where: { $0.id == match.projectId }) {
            return matched
        }
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        return try store.resolveProject(explicit: nil, directory: directory).project
    }
}

struct ListCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "List remarks.",
        discussion: "Default: the remarks that are not closed, in every project."
    )

    @Option(name: [.short, .long], help: "Project key.")
    var project: String?

    @Option(name: [.short, .long], help: "Status to list; repeat it for several.")
    var status: [String] = []

    @Flag(help: "List closed remarks too.")
    var all = false

    func run() throws {
        let store = try RetoucheStore.openDefault()
        var statuses = Set(RemarkStatus.allCases.filter { !$0.isClosed })
        if all {
            statuses = Set(RemarkStatus.allCases)
        } else if !status.isEmpty {
            statuses = try Set(status.map { raw in
                guard let status = RemarkStatus(rawValue: raw) else {
                    throw ValidationError(
                        "Unknown status: \(raw). Use \(RemarkStatus.allCases.map(\.rawValue).joined(separator: ", "))."
                    )
                }
                return status
            })
        }
        let summaries = try store.summaries(projectKey: project, statuses: statuses)
        if summaries.isEmpty {
            print("No remarks.")
            return
        }
        for summary in summaries {
            let remark = summary.item.remark
            let place = summary.capture.url ?? summary.capture.appName ?? ""
            let comments = summary.commentCount == 0 ? "" : "  [\(summary.commentCount) comments]"
            print("\(summary.id.padding(8))  \(remark.status.rawValue.padding(16))  \(excerpt(remark.note))  \(place)\(comments)")
        }
    }
}

struct ShowCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Show a remark and its history.")

    @Argument(help: "Remark ID, such as MA-12.")
    var id: String

    func run() throws {
        let store = try RetoucheStore.openDefault()
        let detail = try store.detail(of: id)
        let remark = detail.item.remark
        let capture = detail.capture
        print("\(detail.item.id)  \(remark.status.label) (\(remark.status.rawValue))")
        if !remark.sorting.labels.isEmpty { print(remark.sorting.labels.joined(separator: " · ")) }
        print()
        print(remark.note)
        if let generalNote = capture.generalNote, generalNote != remark.note {
            print()
            print("Capture: \(generalNote)")
        }
        print()
        for (label, value) in [("App", capture.appName), ("URL", capture.url), ("Window", capture.windowTitle)] {
            if let value { print("\(label): \(value)") }
        }
        print("Image: \(RetoucheStore.defaultDirectory().appendingPathComponent(capture.imagePath).path)")
        print()
        for event in detail.events {
            var line = "\(event.createdAt.formatted(date: .abbreviated, time: .shortened))  \(event.author.rawValue)"
            switch event.kind {
            case .created: line += "  created"
            case .comment: line += "  commented"
            case .renumbered: line += "  renumbered, formerly \(event.body ?? "?")"
            case .attachment: line += "  attached a capture"
            case .triage:
                line += "  sorted: \(event.triage.map { $0.labels.isEmpty ? "nothing set" : $0.labels.joined(separator: " · ") } ?? "?")"
            case .statusChange:
                line += "  \(event.fromStatus?.rawValue ?? "?") → \(event.toStatus?.rawValue ?? "?")"
            }
            if event.overridden { line += "  (not applied: a change made on another Mac came first)" }
            print(line)
            if let body = event.body, event.kind != .renumbered { print("    \(body.replacingOccurrences(of: "\n", with: "\n    "))") }
            if let files = event.files { print("    Files: \(files.joined(separator: ", "))") }
            if let commit = event.commitSha { print("    Commit: \(commit)") }
        }
    }
}

struct ValidateCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "validate",
        abstract: "Validate a remark that Claude handed over: you checked the fix, it is closed."
    )

    @Argument(help: "Remark ID, such as MA-12.")
    var id: String

    @Option(name: [.short, .long], help: "Optional comment.")
    var message: String?

    func run() throws {
        try setStatus(id, .validated, message)
    }
}

struct ReopenCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "reopen",
        abstract: "Send a remark back to Claude: reopen it, answer its question, or restore it.",
        discussion: "The message is required to reopen a remark Claude handed over, and to answer a question."
    )

    @Argument(help: "Remark ID, such as MA-12.")
    var id: String

    @Option(name: [.short, .long], help: "What is still wrong, or your answer.")
    var message: String?

    func run() throws {
        try setStatus(id, .open, message)
    }
}

struct DiscardCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "discard", abstract: "Drop a remark: it will not be done.")

    @Argument(help: "Remark ID, such as MA-12.")
    var id: String

    @Option(name: [.short, .long], help: "Optional reason.")
    var message: String?

    func run() throws {
        try setStatus(id, .discarded, message)
    }
}

struct CommentCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "comment",
        abstract: "Add a comment to a remark, without changing its status."
    )

    @Argument(help: "Remark ID, such as MA-12.")
    var id: String

    @Option(name: [.short, .long], help: "The comment.")
    var message: String

    func run() throws {
        let store = try RetoucheStore.openDefault()
        try store.addComment(to: id, by: .user, message: message)
        print("Comment added to \(RemarkID(id)?.description ?? id).")
    }
}

// MARK: - Helpers

private func setStatus(_ id: String, _ status: RemarkStatus, _ message: String?) throws {
    let store = try RetoucheStore.openDefault()
    let previous = try store.detail(of: id).item.remark.status
    let item = try store.setStatus(of: id, to: status, by: .user, message: message)
    if previous == status {
        print("\(item.id) is already \(status.rawValue).")
    } else {
        print("\(item.id): \(previous.rawValue) → \(status.rawValue).")
    }
}

private func excerpt(_ note: String, length: Int = 60) -> String {
    let firstLine = note.split(whereSeparator: \.isNewline).first.map(String.init) ?? note
    let text = firstLine.count > length ? String(firstLine.prefix(length - 1)) + "…" : firstLine
    return text.padding(length)
}

extension String {
    /// The text, padded with spaces to `width` characters.
    func padding(_ width: Int) -> String {
        count >= width ? self : self + String(repeating: " ", count: width - count)
    }
}

extension RemarkNature: ExpressibleByArgument {}
extension RemarkCategory: ExpressibleByArgument {}
extension RemarkPriority: ExpressibleByArgument {}
