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
    /// The remark whose note should take the focus: the one just drawn.
    var focusRequest: UUID?

    private(set) var isSaving = false
    private(set) var errorMessage: String?

    /// Called once, with the saved capture, or `nil` when the user cancels.
    var onFinish: (SavedCapture?) -> Void = { _ in }
    /// Esc, Cancel or the close button: the window asks first when there is something to lose.
    var requestCancel: () -> Void = {}

    private static let lastProjectKey = "lastProjectId"

    init(pending: PendingCapture, store: RetoucheStore) {
        self.pending = pending
        self.store = store
        reloadProjects()
        let lastUsed = UserDefaults.standard.object(forKey: Self.lastProjectKey) as? Int64
        let choice = ProjectChoice.initial(for: pending.context, projects: projects, lastUsedProjectId: lastUsed)
        projectId = choice.projectId
        reason = choice.reason
        isCreatingProject = projects.isEmpty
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
        !canvas.items.isEmpty || !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// What is missing before saving, as the user should read it; `nil` when the capture can be saved.
    var missing: String? {
        if projectId == nil { return "Choose a project." }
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

    func remove(_ id: UUID) {
        canvas.selectedID = id
        canvas.removeSelected()
    }

    func save() {
        guard missing == nil, !isSaving, let project, let projectId = project.id else { return }
        errorMessage = nil
        isSaving = true
        let pending = pending
        let items = canvas.items
        let draft = CaptureDraft(
            id: pending.id,
            projectId: projectId,
            context: pending.context,
            windowWidth: Double(pending.pointSize.width),
            windowHeight: Double(pending.pointSize.height),
            scale: pending.scale,
            generalNote: note,
            imagePath: CaptureFiles.original(captureId: pending.id),
            remarks: items.map { RemarkDraft(shape: $0.shape, note: $0.note) }
        )

        Task {
            do {
                // Drawing and encoding the images takes a moment on a large capture: off the main thread.
                let files = try await Task.detached(priority: .userInitiated) {
                    try AnnotationRenderer.remarkImages(
                        captureId: pending.id, image: pending.image, shapes: items.map(\.shape), scale: pending.scale
                    )
                }.value
                if rememberRule, let rule = ruleToRemember {
                    var updated = project
                    updated.rules.append(rule)
                    try store.updateProject(updated)
                }
                let saved = try store.saveCapture(draft, imageData: pending.pngData, files: files)
                UserDefaults.standard.set(projectId, forKey: Self.lastProjectKey)
                isSaving = false
                onFinish(saved)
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
