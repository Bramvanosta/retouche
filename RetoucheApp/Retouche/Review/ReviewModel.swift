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

    private(set) var projects: [Project] = []
    /// Remarks that are not closed, by project key.
    private(set) var activeCounts: [String: Int] = [:]
    private(set) var waitingCount = 0

    var source: Source = .waiting { didSet { if source != oldValue { reloadList() } } }
    var scope: Scope = .active { didSet { if scope != oldValue { reloadList() } } }
    /// Keeps the remarks whose ID or note holds it.
    var searchText = "" { didSet { if searchText != oldValue { reloadList() } } }
    private(set) var summaries: [RemarkSummary] = []
    var selectedID: String? { didSet { if selectedID != oldValue { reloadShown() } } }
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
        }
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
            try $0.setStatus(of: id, to: action.to, by: .user, message: text.isEmpty ? nil : text)
        }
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
            guard force || latest != lastEventID || projects != self.projects else { return }
            lastEventID = latest
            self.projects = projects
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
            switch source {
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
