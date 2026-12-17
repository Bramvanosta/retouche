import Foundation
import Observation
import RetoucheCore

/// The state of the note panel: the capture, the project it goes to, the note.
@MainActor
@Observable
final class NoteModel {
    let pending: PendingCapture
    private let store: RetoucheStore

    private(set) var projects: [Project] = []
    var projectId: Int64?
    /// Why the panel proposed this project.
    private(set) var reason: ProjectChoice.Reason = .none
    var note = ""
    var rememberRule = true
    var isCreatingProject = false
    private(set) var errorMessage: String?

    /// Called once, with the saved capture, or `nil` when the user cancels.
    var onFinish: (SavedCapture?) -> Void = { _ in }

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

    var canSave: Bool {
        projectId != nil && !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

    func save() {
        guard canSave, let project else { return }
        errorMessage = nil
        do {
            if rememberRule, let rule = ruleToRemember {
                var updated = project
                updated.rules.append(rule)
                try store.updateProject(updated)
            }
            let saved = try store.saveCapture(
                CaptureDraft(
                    id: pending.id,
                    projectId: project.id!,
                    context: pending.context,
                    windowWidth: Double(pending.pointSize.width),
                    windowHeight: Double(pending.pointSize.height),
                    scale: pending.scale,
                    generalNote: note,
                    imagePath: CaptureFiles.original(captureId: pending.id),
                    remarks: []
                ),
                imageData: pending.pngData
            )
            UserDefaults.standard.set(project.id, forKey: Self.lastProjectKey)
            onFinish(saved)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func cancel() {
        onFinish(nil)
    }
}
