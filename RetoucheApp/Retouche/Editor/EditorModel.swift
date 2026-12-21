import CoreGraphics
import Foundation
import Observation
import RetoucheCore

/// The state of the editor: the capture, its shapes and their notes, the project it goes to.
///
/// Without any shape, the note is one remark on the whole window, as in a quick capture.
/// With shapes, each one is a remark with its own note, and the note gives context to all of them.
@MainActor
@Observable
final class EditorModel {
    let pending: PendingCapture
    private let store: RetoucheStore

    private(set) var projects: [Project] = []
    var projectId: Int64?
    /// Why the editor proposed this project.
    private(set) var reason: ProjectChoice.Reason = .none
    var rememberRule = true
    var isCreatingProject = false

    var canvas = AnnotationCanvas()
    var tool: AnnotationTool = .rect
    /// The note on the whole window, or the context of the remarks when there are shapes.
    var note = ""
    /// How the remark on the whole window is sorted, when there is no shape.
    var noteTriage = RemarkTriage()
    /// The errors of the page's console, without the ones the user removed.
    var consoleErrors: [ConsoleError]
    /// Save the seconds before the capture with it.
    var includesClip = true
    /// What the user did in them, without the steps they removed.
    var steps: [ReproStep]
    /// The clip is not covered by the areas hidden on the capture: it would give them away.
    var savesClip: Bool { pending.clip != nil && includesClip && canvas.hidden.isEmpty }
    /// The remark whose note should take the focus: the one just drawn.
    var focusRequest: UUID?

    /// New remarks from the capture, or the capture added to a remark that already exists.
    enum Destination: Hashable {
        case newRemarks
        case existingRemark
    }
    var destination: Destination = .newRemarks
    /// The remark the capture goes to, such as `MA-12`.
    var remarkID: String? { didSet { if remarkID != oldValue { reopen = true } } }
    /// The project's remarks the capture can go to: those waiting for the user first.
    private(set) var remarkChoices: [RemarkSummary] = []
    /// Reopen the remark, or answer its question, with the capture.
    var reopen = true

    private(set) var isSaving = false
    private(set) var errorMessage: String?

    /// Called once, with the saved capture, or `nil` when the user cancels.
    var onFinish: (SavedCapture?) -> Void = { _ in }
    /// Esc, Cancel or the close button: the window asks first when there is something to lose.
    var requestCancel: () -> Void = {}

    private static let lastProjectKey = "lastProjectId"

    /// `suggested`: the remark the review window shows, offered first; with `attach`, chosen.
    init(pending: PendingCapture, store: RetoucheStore, suggested: RemarkItem? = nil, attach: Bool = false) {
        self.pending = pending
        self.store = store
        steps = pending.clip?.steps ?? []
        consoleErrors = pending.page?.errors ?? []
        reloadProjects()
        let lastUsed = UserDefaults.standard.object(forKey: Self.lastProjectKey) as? Int64
        let choice = ProjectChoice.initial(for: pending.context, projects: projects, lastUsedProjectId: lastUsed)
        projectId = choice.projectId
        reason = choice.reason
        isCreatingProject = projects.isEmpty
        if let suggested, attach, let project = projects.first(where: { $0.id == suggested.remark.projectId }) {
            projectId = project.id
            reason = .none
            destination = .existingRemark
        }
        reloadRemarkChoices(preferring: suggested?.id)
    }

    /// The remarks of the project, for the capture to go to: those waiting for the user first,
    /// then the ones in progress, then the closed ones; the latest first in each.
    func reloadRemarkChoices(preferring preferred: String? = nil) {
        guard let project else {
            remarkChoices = []
            remarkID = nil
            return
        }
        let statuses = Set(RemarkStatus.allCases).subtracting([.discarded])
        let rank: [RemarkStatus: Int] = [.readyForReview: 0, .needsInfo: 0, .inProgress: 1, .open: 1, .validated: 2]
        remarkChoices = ((try? store.summaries(projectKey: project.key, statuses: statuses)) ?? [])
            .sorted {
                let (a, b) = ($0.item.remark, $1.item.remark)
                return (rank[a.status] ?? 3, b.updatedAt) < (rank[b.status] ?? 3, a.updatedAt)
            }
        let ids = remarkChoices.map(\.id)
        if let preferred, ids.contains(preferred) {
            remarkID = preferred
        } else if remarkID.map(ids.contains) != true {
            remarkID = ids.first
        }
    }

    /// The remark the capture goes to, when it goes to one.
    var targetRemark: RemarkSummary? {
        guard destination == .existingRemark else { return nil }
        return remarkChoices.first { $0.id == remarkID }
    }

    /// What reopening means for the remark chosen: `nil` when its status has nothing to reopen.
    var reopenLabel: String? {
        guard let target = targetRemark else { return nil }
        switch target.item.remark.status {
        case .readyForReview, .validated: return "Reopen \(target.id)"
        case .needsInfo: return "Send as the answer to \(target.id)"
        default: return nil
        }
    }

    var project: Project? {
        projects.first { $0.id == projectId }
    }

    /// The rule to offer when the user picks a project the rules did not lead to.
    var ruleToRemember: DetectionRule? {
        guard let projectId else { return nil }
        return ProjectChoice.ruleToRemember(for: pending.context, projectId: projectId, projects: projects)
    }

    /// True when cancelling would lose something the user wrote or drew.
    var hasContent: Bool {
        !canvas.items.isEmpty || !canvas.hidden.isEmpty || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What is missing before saving, as the user should read it; `nil` when the capture can be saved.
    var missing: String? {
        if projectId == nil { return "Choose a project." }
        if destination == .existingRemark {
            return targetRemark == nil ? "Choose the remark to add the capture to." : nil
        }
        if canvas.items.isEmpty {
            return note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Write a note." : nil
        }
        if let index = canvas.items.firstIndex(where: { $0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return "Remark \(index + 1) needs a note."
        }
        return nil
    }

    func reloadProjects() {
        projects = (try? store.projects()) ?? []
    }

    func createProject(key: String, name: String, repoPath: String?) throws {
        let project = try store.createProject(key: key, name: name, repoPath: repoPath)
        reloadProjects()
        projectId = project.id
        reason = .none
        isCreatingProject = false
    }

    /// The element of the page under a shape.
    func element(for shape: Shape) -> PageElement? {
        pending.page?.element(
            for: shape, windowWidth: Double(pending.pointSize.width), windowHeight: Double(pending.pointSize.height),
            scale: pending.scale
        )
    }

    func remove(_ id: UUID) {
        canvas.selectedID = id
        canvas.removeSelected()
    }

    func save() {
        guard missing == nil, !isSaving, let project, let projectId = project.id else { return }
        if let target = targetRemark {
            attach(to: target, projectId: projectId)
            return
        }
        errorMessage = nil
        isSaving = true
        let pending = pending
        let items = canvas.items
        let hidden = canvas.hidden.map(\.shape)
        let draft = CaptureDraft(
            id: pending.id,
            projectId: projectId,
            context: pending.context,
            windowWidth: Double(pending.pointSize.width),
            windowHeight: Double(pending.pointSize.height),
            scale: pending.scale,
            generalNote: note,
            imagePath: CaptureFiles.original(captureId: pending.id),
            remarks: items.map { RemarkDraft(shape: $0.shape, note: $0.note, triage: $0.triage, element: element(for: $0.shape)) },
            triage: noteTriage,
            hiddenAreas: hidden,
            steps: savesClip ? steps : [],
            consoleErrors: consoleErrors
        )
        let clip = savesClip ? pending.clip : nil

        Task {
            do {
                // Drawing and encoding the images takes a moment on a large capture: off the main thread.
                let (imageData, files) = try await Task.detached(priority: .userInitiated) {
                    let (image, data) = try Self.image(of: pending, hiding: hidden)
                    return (data, try AnnotationRenderer.remarkImages(
                        captureId: pending.id, image: image, shapes: items.map(\.shape), scale: pending.scale
                    ))
                }.value
                let clipFiles = try await Self.files(of: clip, captureId: pending.id)
                if rememberRule, let rule = ruleToRemember {
                    var updated = project
                    updated.rules.append(rule)
                    try store.updateProject(updated)
                }
                let saved = try store.saveCapture(draft, imageData: imageData, files: files.merging(clipFiles) { a, _ in a })
                UserDefaults.standard.set(projectId, forKey: Self.lastProjectKey)
                isSaving = false
                onFinish(saved)
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private nonisolated static func files(of clip: RecordedClip?, captureId: String) async throws -> [String: Data] {
        guard let clip else { return [:] }
        return try await ClipWriter.files(for: clip, captureId: captureId)
    }

    /// The capture to save: with areas to hide, one that never held what they cover.
    private nonisolated static func image(of pending: PendingCapture, hiding areas: [Shape]) throws -> (CGImage, Data) {
        guard !areas.isEmpty else { return (pending.image, pending.pngData) }
        let image = try Redaction.apply(areas, to: pending.image, scale: pending.scale)
        return (image, try AnnotationRenderer.pngData(image, scale: pending.scale))
    }

    /// Adds the capture to the remark, with what was drawn on it and the note as a comment.
    private func attach(to target: RemarkSummary, projectId: Int64) {
        errorMessage = nil
        isSaving = true
        let draft = CaptureDraft(
            id: pending.id,
            projectId: projectId,
            context: pending.context,
            windowWidth: Double(pending.pointSize.width),
            windowHeight: Double(pending.pointSize.height),
            scale: pending.scale,
            imagePath: CaptureFiles.original(captureId: pending.id),
            remarks: [],
            hiddenAreas: canvas.hidden.map(\.shape),
            steps: savesClip ? steps : [],
            consoleErrors: consoleErrors
        )
        let clip = savesClip ? pending.clip : nil
        let pending = pending, shapes = canvas.items.map(\.shape), message = note
        let reopens = reopen && reopenLabel != nil
        Task {
            do {
                let imageData = try await Task.detached(priority: .userInitiated) {
                    try Self.image(of: pending, hiding: draft.hiddenAreas).1
                }.value
                let attached = try store.attachCapture(
                    draft, imageData: imageData, files: try await Self.files(of: clip, captureId: pending.id), to: target.id, shapes: shapes, message: message, reopen: reopens
                )
                UserDefaults.standard.set(projectId, forKey: Self.lastProjectKey)
                isSaving = false
                onFinish(SavedCapture(capture: attached.capture, remarks: [attached.item]))
            } catch {
                isSaving = false
                errorMessage = error.localizedDescription
            }
        }
    }

    func cancel() {
        onFinish(nil)
    }
}
