import AppKit
import Foundation
import Observation
import RetoucheCore

/// The review window's state: the projects, the remarks of the list, the remark shown.
/// It reads the database again whenever its history changes, so Claude's work shows up by itself.
@MainActor
@Observable
final class ReviewModel {
    enum Source: Hashable {
        /// Questions to answer and fixes to check, in every project.
        case waiting
        case project(String)
        case checklist(String)
    }

    enum Scope: String, CaseIterable, Identifiable {
        case active = "Active"
        case closed = "Closed"
        case all = "All"
        var id: Self { self }

        var statuses: Set<RemarkStatus>? {
            switch self {
            case .active: Set(RemarkStatus.allCases.filter { !$0.isClosed })
            case .closed: [.validated, .discarded]
            case .all: nil
            }
        }
    }

    struct Shown {
        var detail: RemarkDetail
        /// The other remarks of the same capture, drawn faded around this one.
        var siblings: [RemarkItem]
        var image: NSImage?
    }

    /// The window as it is now, next to the capture, until the user validates or reopens the remark.
    struct After {
        var remarkID: String
        var pending: PendingCapture
        var image: NSImage
    }

    private(set) var after: After?
    private(set) var isComparing = false

    private(set) var projects: [Project] = []
    /// Remarks that are not closed, by project key.
    private(set) var activeCounts: [String: Int] = [:]
    private(set) var waitingCount = 0
    /// The checklists not put away, the latest first.
    private(set) var checklists: [Checklist] = []
    var selectedItemID: String? { didSet { if selectedItemID != oldValue { reloadFailedRemark() } } }
    /// The remark of the item shown, when it failed.
    private(set) var failedRemark: RemarkItem?

    var source: Source = .waiting { didSet { if source != oldValue { reloadList() } } }
    var scope: Scope = .active { didSet { if scope != oldValue { reloadList() } } }
    /// Keeps the remarks whose ID or note holds it.
    var searchText = "" { didSet { if searchText != oldValue { reloadList() } } }
    private(set) var summaries: [RemarkSummary] = []
    var selectedID: String? {
        didSet {
            guard selectedID != oldValue else { return }
            if after?.remarkID != selectedID { after = nil }
            errorMessage = nil
            reloadShown()
        }
    }
    private(set) var shown: Shown?
    private(set) var errorMessage: String?

    private var lastEventID: Int64 = -1
    private var timer: Timer?

    func start() {
        refreshIfChanged(force: true)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshIfChanged() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// The list's name: the window's title.
    var sourceTitle: String {
        switch source {
        case .waiting: "Waiting for You"
        case let .project(key): projects.first { $0.key == key }?.name ?? key
        case .checklist: checklist?.title ?? "Checklist"
        }
    }

    // MARK: - Checklists

    var checklist: Checklist? {
        guard case let .checklist(id) = source else { return nil }
        return checklists.first { $0.id == id }
    }

    var item: ChecklistItem? {
        checklist?.items.first { $0.id == selectedItemID }
    }

    func projectName(of checklist: Checklist) -> String {
        projects.first { $0.id == checklist.projectId }?.name ?? ""
    }

    /// Records what the user found, then goes to the next item to check. A failure stays shown, for
    /// the user to capture it.
    func check(_ result: CheckResult?) {
        guard let checklist, let item else { return }
        run { try $0.setResult(result, item: item.id, in: checklist.id) }
        guard errorMessage == nil, result == .passed || result == .skipped, let current = self.checklist,
              let index = current.items.firstIndex(where: { $0.id == item.id }) else { return }
        let following = current.items[(index + 1)...] + current.items[..<index]
        if let next = following.first(where: { $0.result == nil }) { selectedItemID = next.id }
    }

    /// The failed item shown, still without a remark: the next new remark of its project tells what failed.
    func linkFailure(to saved: SavedCapture) {
        guard let checklist, let item, item.result == .failed, item.remark == nil,
              let remark = saved.remarks.first, remark.remark.projectId == checklist.projectId else { return }
        run { try $0.setResult(.failed, item: item.id, in: checklist.id, remark: remark.id) }
    }

    func archive(_ checklist: Checklist) {
        run { try $0.archiveChecklist(checklist.id) }
    }

    private func reloadFailedRemark() {
        failedRemark = item?.remark.flatMap { try? SharedStore.open().remark(uuid: $0) }
    }

    func reveal(checklist id: String) {
        source = .checklist(id)
    }

    /// Shows a remark that waits for the user, from the menu bar menu.
    func revealWaiting(_ id: String) {
        source = .waiting
        searchText = ""
        selectedID = id
    }

    /// Shows one remark, from anywhere: its project, every status.
    func reveal(_ id: String) {
        guard let remarkID = RemarkID(id) else { return }
        source = .project(remarkID.projectKey)
        scope = .all
        selectedID = remarkID.description
    }

    // MARK: - Actions

    func perform(_ action: UserAction, message: String) {
        guard let id = shown?.detail.item.id else { return }
        run {
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if let after, after.remarkID == id, let projectId = shown?.detail.item.remark.projectId,
               action.kind == .validate || action.kind == .reopen {
                try Self.attach(after.pending, to: id, projectId: projectId, hiddenAreas: shown?.detail.capture.hiddenAreas, in: $0)
                self.after = nil
            }
            try $0.setStatus(of: id, to: action.to, by: .user, message: text.isEmpty ? nil : text)
        }
    }

    /// Captures the same window again, to show it next to the capture. Nothing is saved until the
    /// user validates or reopens the remark.
    func compareWithNow() {
        guard let detail = shown?.detail, !isComparing else { return }
        isComparing = true
        errorMessage = nil
        Task {
            defer { isComparing = false }
            do {
                show(after: try await WindowRecapture.capture(like: detail.capture), for: detail.item.id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func show(after pending: PendingCapture, for id: String) {
        guard selectedID == id else { return }
        after = After(remarkID: id, pending: pending, image: NSImage(cgImage: pending.image, size: pending.pointSize))
    }

    func removeAfter() {
        after = nil
    }

    private static func attach(
        _ pending: PendingCapture, to id: String, projectId: Int64, hiddenAreas: [RetoucheCore.Shape]?, in store: RetoucheStore
    ) throws {
        try store.attachCapture(
            CaptureDraft(
                id: pending.id, projectId: projectId, context: pending.context,
                windowWidth: Double(pending.pointSize.width), windowHeight: Double(pending.pointSize.height),
                scale: pending.scale, imagePath: CaptureFiles.original(captureId: pending.id),
                remarks: [], hiddenAreas: hiddenAreas ?? []
            ),
            imageData: pending.pngData, to: id, role: .after
        )
    }

    func comment(_ message: String) {
        guard let id = shown?.detail.item.id else { return }
        run { try $0.addComment(to: id, by: .user, message: message) }
    }

    func sort(_ triage: RemarkTriage) {
        guard let id = shown?.detail.item.id else { return }
        run { try $0.setTriage(of: id, to: triage) }
    }

    func openImage() {
        guard let detail = shown?.detail else { return }
        NSWorkspace.shared.open(Self.url(of: detail.capture.imagePath))
    }

    func revealImage() {
        guard let detail = shown?.detail else { return }
        NSWorkspace.shared.activateFileViewerSelecting([Self.url(of: detail.capture.imagePath)])
    }

    // MARK: - Reading

    private func run(_ change: (RetoucheStore) throws -> Void) {
        do {
            try change(try SharedStore.open())
            errorMessage = nil
            refreshIfChanged(force: true)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshIfChanged(force: Bool = false) {
        do {
            let store = try SharedStore.open()
            let latest = try store.lastEventID()
            let projects = try store.projects()
            let checklists = try store.checklists()
            guard force || latest != lastEventID || projects != self.projects || checklists != self.checklists else { return }
            lastEventID = latest
            self.projects = projects
            self.checklists = checklists
            if case .checklist = source, checklist == nil {
                // Put away, here or on another Mac.
                source = .waiting
            }
            if case let .project(key) = source, !projects.contains(where: { $0.key == key }) {
                // Deleted, here or on another Mac.
                source = .waiting
            }
            var counts: [String: Int] = [:]
            for project in projects {
                counts[project.key] = try store.statusCounts(projectKey: project.key)
                    .filter { !$0.key.isClosed }.values.reduce(0, +)
            }
            activeCounts = counts
            waitingCount = try store.waitingCount()
            reloadList()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reloadList() {
        do {
            let store = try SharedStore.open()
            if case .checklist = source {
                summaries = []
                shown = nil
                if item == nil {
                    selectedItemID = checklist?.items.first { $0.result == nil }?.id ?? checklist?.items.first?.id
                }
                reloadFailedRemark()
                return
            }
            switch source {
            case .checklist: break
            case .waiting:
                summaries = try store.summaries(statuses: [.needsInfo, .readyForReview])
            case let .project(key):
                summaries = projects.contains { $0.key == key }
                    ? try store.summaries(projectKey: key, statuses: scope.statuses)
                    : []
            }
            let query = searchText.trimmingCharacters(in: .whitespaces)
            if !query.isEmpty {
                summaries = summaries.filter {
                    $0.id.localizedCaseInsensitiveContains(query) || $0.item.remark.note.localizedCaseInsensitiveContains(query)
                }
            }
            // The latest first.
            summaries.sort { $0.item.remark.updatedAt > $1.item.remark.updatedAt }
            if let selectedID, !summaries.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
            }
            if selectedID == nil { selectedID = summaries.first?.id }
            reloadShown()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reloadShown() {
        guard let selectedID else {
            shown = nil
            return
        }
        do {
            let store = try SharedStore.open()
            let detail = try store.detail(of: selectedID)
            let siblings = try store.remarks(captureId: detail.capture.id)
            let image = shown?.detail.capture.id == detail.capture.id
                ? shown?.image
                : NSImage(contentsOf: Self.url(of: detail.capture.imagePath))
            shown = Shown(detail: detail, siblings: siblings, image: image)
        } catch {
            shown = nil
            errorMessage = error.localizedDescription
        }
    }

    private static func url(of path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : RetoucheStore.defaultDirectory().appendingPathComponent(path)
    }
}
