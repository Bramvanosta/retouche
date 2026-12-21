import Foundation
import MCP
import RetoucheCore

/// The tools Claude uses to read the remarks, move them forward, and tell the user what to check.
///
/// Every tool acts as Claude: the transition rules let it start, hand back, ask or
/// hand over a remark, never close one.
public struct RetoucheTools: Sendable {
    public let store: RetoucheStore
    /// The data folder, which holds the capture images.
    public let dataDirectory: URL
    /// Where the project is looked for when a call does not name one.
    public let workingDirectory: URL?
    /// Time zone of the dates sent to Claude.
    public var timeZone: TimeZone
    /// An image larger than this is not sent: its path is, so Claude can open it.
    public var maxImageBytes: Int
    /// Most remarks that `list_remarks` returns.
    public var listLimit: Int

    public init(
        store: RetoucheStore,
        dataDirectory: URL,
        workingDirectory: URL?,
        timeZone: TimeZone = .current,
        maxImageBytes: Int = 3_500_000,
        listLimit: Int = 50
    ) {
        self.store = store
        self.dataDirectory = dataDirectory
        self.workingDirectory = workingDirectory
        self.timeZone = timeZone
        self.maxImageBytes = maxImageBytes
        self.listLimit = listLimit
    }

    /// Runs a tool. A refused call returns an error result whose text says why, so Claude can correct it.
    public func call(_ name: String, _ arguments: [String: Value]) -> CallTool.Result {
        do {
            switch name {
            case "list_projects": return try listProjects()
            case "list_remarks": return try listRemarks(Arguments(arguments))
            case "get_remark": return try getRemark(Arguments(arguments))
            case "set_status": return try setStatus(Arguments(arguments))
            case "add_comment": return try addComment(Arguments(arguments))
            case "create_checklist": return try createChecklist(Arguments(arguments))
            case "list_checklists": return try listChecklists(Arguments(arguments))
            default: return .error("Unknown tool: \(name).")
            }
        } catch {
            return .error(Self.message(for: error))
        }
    }

    // MARK: - Tools

    func listProjects() throws -> CallTool.Result {
        let projects = try store.projects()
        let entries = try projects.map { project in
            ProjectListOutput.Entry(
                key: project.key,
                name: project.name,
                repo: project.repoPath,
                remarks: .init(try store.statusCounts(projectKey: project.key))
            )
        }
        let current = projects.isEmpty ? nil : try? store.resolveProject(explicit: nil, directory: workingDirectory)
        return .text(JSONOutput.encode(ProjectListOutput(
            projects: entries,
            currentProject: current?.project.key,
            currentProjectSource: current?.source.description
        )))
    }

    func listRemarks(_ arguments: Arguments) throws -> CallTool.Result {
        let resolved = try store.resolveProject(explicit: arguments.string("project"), directory: workingDirectory)
        let statuses = try arguments.statuses("status") ?? [.open, .inProgress]
        // The most urgent first, then the oldest.
        let summaries = try store.summaries(projectKey: resolved.project.key, statuses: statuses).enumerated()
            .sorted { a, b in
                (a.element.item.remark.priorityRank, a.offset) < (b.element.item.remark.priorityRank, b.offset)
            }
            .map(\.element)
        let shown = summaries.prefix(listLimit)
        let output = RemarkListOutput(
            project: resolved.project.key,
            projectSource: resolved.source.description,
            statuses: RemarkStatus.allCases.filter(statuses.contains).map(\.rawValue),
            remarks: shown.map { summary in
                RemarkListOutput.Entry(
                    id: summary.id,
                    status: summary.item.remark.status.rawValue,
                    nature: summary.item.remark.triage?.nature?.rawValue,
                    category: summary.item.remark.triage?.category?.rawValue,
                    priority: summary.item.remark.triage?.priority?.rawValue,
                    note: Self.excerpt(summary.item.remark.note),
                    where_: summary.capture.url ?? summary.capture.appName,
                    createdAt: format(summary.item.remark.createdAt),
                    comments: summary.commentCount
                )
            },
            more: summaries.count > shown.count ? summaries.count - shown.count : nil
        )
        return .text(JSONOutput.encode(output))
    }

    func getRemark(_ arguments: Arguments) throws -> CallTool.Result {
        let detail = try store.detail(of: try arguments.required("id"))
        let remark = detail.item.remark
        let capture = detail.capture
        let images = imageFiles(for: remark, in: capture) + storyboardFiles(capture.id) + attachmentFiles(detail.events)

        var content: [Tool.Content] = []
        var imageOutputs: [RemarkOutput.Image] = []
        var imageBlocks: [Tool.Content] = []
        for image in images {
            var output = RemarkOutput.Image(kind: image.kind, path: image.url.path, description: image.description)
            if let size = try? image.url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxImageBytes {
                output.notSent = "Too large to send (\(size / 1_000_000) MB): open the file with the Read tool."
            } else if let data = try? Data(contentsOf: image.url) {
                imageBlocks.append(.text("\(image.title): \(image.url.lastPathComponent)"))
                imageBlocks.append(.image(data, mimeType: "image/png"))
            } else {
                output.notSent = "The file cannot be read."
            }
            imageOutputs.append(output)
        }

        let output = RemarkOutput(
            id: detail.item.id,
            status: remark.status.rawValue,
            nature: remark.triage?.nature?.rawValue,
            category: remark.triage?.category?.rawValue,
            priority: remark.triage?.priority?.rawValue,
            note: remark.note,
            captureNote: capture.generalNote,
            context: .init(
                app: capture.appName,
                bundleId: capture.bundleId,
                windowTitle: capture.windowTitle,
                url: capture.url,
                window: "\(capture.windowWidth.compact)×\(capture.windowHeight.compact) pt, scale \(capture.scale.compact)"
            ),
            shape: remark.shape.pixels(width: capture.pixelWidth, height: capture.pixelHeight).output,
            hiddenAreas: capture.hiddenAreas?.map {
                $0.pixels(width: capture.pixelWidth, height: capture.pixelHeight).output
            },
            element: remark.element.map {
                .init(selector: $0.selector, tag: $0.tag, components: $0.components, source: $0.source)
            },
            consoleErrors: capture.consoleErrors?.map {
                .init(at: String(format: "%.1f s", $0.at), message: $0.message, source: $0.source)
            },
            steps: capture.steps?.map { step in
                .init(at: String(format: "%.1f s", step.at), did: step.text)
            },
            clip: file(CaptureFiles.clip(captureId: capture.id))?.path,
            history: detail.events.map { event in
                var output = self.event(event)
                output.image = event.captureId.flatMap(attachmentFile)?.path
                return output
            },
            images: imageOutputs
        )
        content.append(.text(JSONOutput.encode(output)))
        if images.isEmpty {
            content.append(.text("No image found for this capture in \(dataDirectory.path)."))
        }
        content.append(contentsOf: imageBlocks)
        return CallTool.Result(content: content)
    }

    func setStatus(_ arguments: Arguments) throws -> CallTool.Result {
        let id = try arguments.required("id")
        let statusName = try arguments.required("status")
        guard let status = RemarkStatus(rawValue: statusName) else {
            throw ArgumentError.invalidValue(
                name: "status", value: statusName,
                allowed: ["in_progress", "needs_info", "ready_for_review", "open"]
            )
        }
        let previous = try store.detail(of: id).item.remark.status
        let item = try store.setStatus(
            of: id,
            to: status,
            by: .claude,
            message: arguments.string("message"),
            files: try arguments.strings("files"),
            commitSha: arguments.string("commit")
        )
        guard previous != status else {
            return .text("\(item.id) is already \(status.rawValue).")
        }
        let next: String = switch status {
        case .inProgress: "Read it with get_remark."
        case .readyForReview: "The user will check it and validate it or reopen it."
        case .needsInfo: "The user will answer in Retouche; the remark then goes back to open."
        case .open: "It is back in the user's list."
        case .validated, .discarded: ""
        }
        return .text("\(item.id): \(previous.rawValue) → \(status.rawValue). \(next)")
    }

    func addComment(_ arguments: Arguments) throws -> CallTool.Result {
        let id = try arguments.required("id")
        try store.addComment(to: id, by: .claude, message: try arguments.required("message"))
        return .text("Comment added to \(RemarkID(id)?.description ?? id).")
    }

    func createChecklist(_ arguments: Arguments) throws -> CallTool.Result {
        let resolved = try store.resolveProject(explicit: arguments.string("project"), directory: workingDirectory)
        guard let values = arguments.values["items"]?.arrayValue, !values.isEmpty else { throw ArgumentError.missing("items") }
        let items = try values.map { value -> ChecklistItem in
            if let text = value.stringValue { return ChecklistItem(text: text) }
            guard let object = value.objectValue else { throw ArgumentError.missing("items[].text") }
            let item = Arguments(object)
            return ChecklistItem(text: try item.required("text"), how: item.string("how"), url: item.string("url"))
        }
        let checklist = try store.createChecklist(
            projectKey: resolved.project.key, title: try arguments.required("title"),
            summary: arguments.string("summary"), source: arguments.string("source"), items: items
        )
        return .text("""
            Checklist "\(checklist.title)" added to \(resolved.project.key), with \(checklist.items.count) items. \
            The user goes through it in the review window of Retouche; what fails becomes a remark.
            """)
    }

    func listChecklists(_ arguments: Arguments) throws -> CallTool.Result {
        let resolved = try store.resolveProject(explicit: arguments.string("project"), directory: workingDirectory)
        let checklists = try store.checklists(projectKey: resolved.project.key)
        return .text(JSONOutput.encode(ChecklistsOutput(
            project: resolved.project.key,
            checklists: try checklists.map { checklist in
                ChecklistsOutput.Entry(
                    title: checklist.title, source: checklist.source, createdAt: format(checklist.createdAt),
                    remaining: checklist.remaining,
                    items: try checklist.items.map { item in
                        .init(
                            text: item.text, result: item.result?.rawValue,
                            remark: try item.remark.flatMap { try store.remark(uuid: $0)?.id }
                        )
                    }
                )
            }
        )))
    }

    // MARK: - Images

    struct ImageFile {
        var kind: String
        var title: String
        var description: String
        var url: URL
    }

    /// A file of the data folder, when it exists.
    func file(_ path: String) -> URL? {
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : dataDirectory.appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// The seconds before a capture, as a few dated images.
    func storyboardFiles(_ captureId: String) -> [ImageFile] {
        guard let url = file(CaptureFiles.storyboard(captureId: captureId)) else { return [] }
        return [ImageFile(
            kind: "storyboard",
            title: "Before the capture",
            description: "The window in the seconds before the capture, when it changed, each image with its time. The last one is the capture.",
            url: url
        )]
    }

    /// The close-up first, then the whole capture: the files that exist, as the app wrote them.
    func imageFiles(for remark: Remark, in capture: Capture) -> [ImageFile] {
        var files: [ImageFile] = []
        if remark.shape != .window, let crop = file(CaptureFiles.crop(captureId: capture.id, number: remark.number)) {
            files.append(ImageFile(
                kind: "close_up",
                title: "Close-up",
                description: "The area the remark points at, at full resolution.",
                url: crop
            ))
        }
        if let focus = file(CaptureFiles.focus(captureId: capture.id, number: remark.number)) {
            files.append(ImageFile(
                kind: "capture",
                title: "Whole capture",
                description: "The whole window, this remark highlighted, the other shapes faded.",
                url: focus
            ))
        } else if let original = file(capture.imagePath) {
            files.append(ImageFile(
                kind: "capture",
                title: "Whole capture",
                description: remark.shape == .window
                    ? "The whole window, as captured. The remark is about the whole window."
                    : "The whole window, as captured, without the shape drawn: shape.px gives the spot.",
                url: original
            ))
        }
        return files
    }

    /// The captures the user attached to the remark later, oldest first: each with what they drew on it.
    func attachmentFiles(_ events: [RemarkEvent]) -> [ImageFile] {
        events.filter { $0.kind == .attachment }.flatMap { event -> [ImageFile] in
            guard let captureId = event.captureId, let url = attachmentFile(captureId) else { return [] }
            let comment = event.body.map { " Their comment: \($0)" } ?? ""
            if event.role == .after {
                return [ImageFile(
                    kind: "after",
                    title: "After, \(format(event.createdAt))",
                    description: "The same window, captured again by the user while checking the fix.\(comment)",
                    url: url
                )]
            }
            return [ImageFile(
                kind: "attachment",
                title: "Capture attached \(format(event.createdAt))",
                description: "A capture the user attached to this remark later, with what they drew on it.\(comment)",
                url: url
            )] + storyboardFiles(captureId)
        }
    }

    /// An attached capture's image: with the shapes drawn, else as captured.
    func attachmentFile(_ captureId: String) -> URL? {
        [CaptureFiles.attachment(captureId: captureId), CaptureFiles.original(captureId: captureId)]
            .map { dataDirectory.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Formatting

    func event(_ event: RemarkEvent) -> RemarkOutput.Event {
        RemarkOutput.Event(
            by: event.author.rawValue,
            at: format(event.createdAt),
            event: event.kind.rawValue,
            from: event.fromStatus?.rawValue,
            to: event.kind == .statusChange ? event.toStatus?.rawValue : nil,
            text: event.body,
            files: event.files,
            commit: event.commitSha,
            notApplied: event.overridden ? true : nil,
            nature: event.triage?.nature?.rawValue,
            category: event.triage?.category?.rawValue,
            priority: event.triage?.priority?.rawValue
        )
    }

    /// `2026-12-17T10:42:00+01:00`
    func format(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        return formatter.string(from: date)
    }

    /// The first line of a note, cut at 100 characters.
    static func excerpt(_ note: String, length: Int = 100) -> String {
        let firstLine = note.split(whereSeparator: \.isNewline).first.map(String.init) ?? note
        let cut = firstLine.count > length || firstLine.count < note.count
        return cut ? String(firstLine.prefix(length)).trimmingCharacters(in: .whitespaces) + "…" : firstLine
    }

    static func message(for error: any Error) -> String {
        if let error = error as? any LocalizedError, let text = error.errorDescription {
            return text
        }
        return String(describing: error)
    }
}

extension Remark {
    var priorityRank: Int { (triage?.priority ?? .normal).rank }
}

// MARK: - Arguments

/// A refused argument. The text is written to be read as is, by Claude.
enum ArgumentError: Error, CustomStringConvertible, LocalizedError {
    case missing(String)
    case notText(String)
    case invalidValue(name: String, value: String, allowed: [String])

    var description: String {
        switch self {
        case let .missing(name):
            "Missing argument: \(name)."
        case let .notText(name):
            "\(name) must be text, or a list of texts."
        case let .invalidValue(name, value, allowed):
            "\(name) cannot be \"\(value)\": use \(allowed.joined(separator: ", "))."
        }
    }

    var errorDescription: String? { description }
}

/// The arguments of a call, read leniently: blank texts count as missing.
struct Arguments {
    var values: [String: Value]

    init(_ values: [String: Value]) {
        self.values = values
    }

    func string(_ name: String) -> String? {
        guard let text = values[name]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    func required(_ name: String) throws -> String {
        guard let text = string(name) else { throw ArgumentError.missing(name) }
        return text
    }

    /// A list of texts. A single text counts as a list of one.
    func strings(_ name: String) throws -> [String]? {
        guard let value = values[name], !value.isNull else { return nil }
        if let text = value.stringValue {
            return [text]
        }
        guard let array = value.arrayValue else { throw ArgumentError.notText(name) }
        return try array.map { item in
            guard let text = item.stringValue else { throw ArgumentError.notText(name) }
            return text
        }
    }

    /// Statuses, by their raw values. `all` stands for every status.
    func statuses(_ name: String) throws -> Set<RemarkStatus>? {
        guard let names = try strings(name)?.map({ $0.trimmingCharacters(in: .whitespaces) }), !names.isEmpty else {
            return nil
        }
        if names.contains("all") {
            return Set(RemarkStatus.allCases)
        }
        return try Set(names.map { raw in
            guard let status = RemarkStatus(rawValue: raw) else {
                throw ArgumentError.invalidValue(
                    name: name, value: raw, allowed: RemarkStatus.allCases.map(\.rawValue) + ["all"]
                )
            }
            return status
        })
    }
}
