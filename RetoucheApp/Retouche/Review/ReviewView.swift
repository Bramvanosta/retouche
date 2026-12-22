import AppKit
import RetoucheCore
import SwiftUI

/// Where a remark added with the review window's + button comes from.
enum NewRemarkSource {
    case windowBehind, image, device
}

/// The review window: what waits for you, the remarks of each project, and the remark shown,
/// with its capture, its history and what you can do with it.
struct ReviewView: View {
    @Bindable var model: ReviewModel
    var onNewRemark: (NewRemarkSource) -> Void = { _ in }

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 180, ideal: 210)
        } content: {
            Group {
                if let checklist = model.checklist {
                    ChecklistItemList(model: model, checklist: checklist)
                } else {
                    list
                }
            }
            // Each column holds its own buttons, so that they stay above it.
            .toolbar { ToolbarItem { newRemarkMenu } }
            .navigationSplitViewColumnWidth(min: 260, ideal: 320)
        } detail: {
            Group {
                if let checklist = model.checklist, let item = model.item {
                    ChecklistItemView(model: model, checklist: checklist, item: item)
                        .id(item.id)
                } else if let shown = model.shown {
                    RemarkDetailView(model: model, shown: shown)
                        .id(shown.detail.item.id)
                } else {
                    ContentUnavailableView(model.summaries.isEmpty ? "Nothing Here" : "No Remark Selected",
                                           systemImage: "rectangle.and.pencil.and.ellipsis")
                }
            }
            .toolbar { remarkButtons }
        }
        .navigationTitle(model.sourceTitle)
        .navigationSubtitle(subtitle)
        .searchable(text: $model.searchText, prompt: "ID or note")
        .frame(minWidth: 1000, minHeight: 620)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    private var subtitle: String {
        if let checklist = model.checklist {
            return "\(model.projectName(of: checklist)) · \(checklist.remaining) of \(checklist.items.count) to check"
        }
        return model.summaries.count == 1 ? "1 remark" : "\(model.summaries.count) remarks"
    }

    private var newRemarkMenu: some View {
        Menu {
            Button { onNewRemark(.windowBehind) } label: {
                Label("New Remark from Window Behind", systemImage: "camera.viewfinder")
            }
            Button { onNewRemark(.image) } label: {
                Label("New Remark from Image…", systemImage: "photo")
            }
            Button { onNewRemark(.device) } label: {
                Label("New Remark from Device…", systemImage: "iphone")
            }
        } label: {
            Label("New Remark", systemImage: "plus")
        }
        .help("Add a remark: from the window behind this one, an image or a device")
    }

    /// Always in the toolbar, disabled without a remark shown: the filter beside them stays put.
    @ToolbarContentBuilder
    private var remarkButtons: some ToolbarContent {
        let id = model.checklist == nil ? model.shown?.detail.item.id : nil
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                guard let id else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("/retouche \(id)", forType: .string)
            } label: {
                Label(id.map { "Copy /retouche \($0)" } ?? "Copy /retouche", systemImage: "doc.on.doc")
            }
            .help(id.map { "Copy /retouche \($0), to paste in Claude Code" } ?? "Copy the /retouche command of the remark shown")
            .disabled(id == nil)
            Button {
                model.openImage()
            } label: {
                Label("Open Capture", systemImage: "photo")
            }
            .help("Open the capture in Preview")
            .disabled(id == nil)
        }
    }

    private var sidebar: some View {
        List(selection: Binding(get: { model.source }, set: { model.source = $0 ?? .waiting })) {
            Label("Waiting for You", systemImage: "tray")
                .badge(model.waitingCount)
                .tag(ReviewModel.Source.waiting)
            Section("Projects") {
                ForEach(model.projects) { project in
                    Label(project.name, systemImage: "folder")
                        .badge(model.activeCounts[project.key] ?? 0)
                        .help(project.repoPath ?? project.key)
                        .tag(ReviewModel.Source.project(project.key))
                }
            }
            if !model.checklists.isEmpty {
                Section("Checklists") {
                    ForEach(model.checklists) { checklist in
                        Label(checklist.title, systemImage: "checklist")
                            .badge(checklist.remaining)
                            .help("\(model.projectName(of: checklist)): \(checklist.title)")
                            .tag(ReviewModel.Source.checklist(checklist.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var list: some View {
        List(model.summaries, selection: $model.selectedID) { summary in
            RemarkRow(summary: summary).tag(summary.id)
        }
        .overlay {
            if model.summaries.isEmpty {
                if !model.searchText.isEmpty {
                    ContentUnavailableView.search(text: model.searchText)
                } else if model.source == .waiting {
                    ContentUnavailableView("Nothing Waits for You", systemImage: "checkmark.circle",
                                           description: Text("Questions from Claude and fixes to check show up here."))
                } else {
                    ContentUnavailableView("No Remarks", systemImage: "tray")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            // Above the list rather than in the toolbar, which has no room for it over this column.
            if case .project = model.source {
                Picker("Show", selection: $model.scope) {
                    ForEach(ReviewModel.Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Which remarks of the project to show")
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(.bar)
            }
        }
    }
}

/// A remark in the list: its ID and status, its note, where it was taken.
private struct RemarkRow: View {
    let summary: RemarkSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(summary.id).font(.system(.body, design: .monospaced)).fontWeight(.semibold)
                StatusBadge(status: summary.item.remark.status)
                if summary.item.remark.sorting.priority == .high {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .help("High priority")
                        .accessibilityLabel("High priority")
                }
                Spacer()
                if summary.commentCount > 0 {
                    Label("\(summary.commentCount)", systemImage: "text.bubble")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Text(summary.item.remark.note)
                .lineLimit(2)
            Text(place)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 3)
    }

    private var place: String {
        let capture = summary.capture
        let where_ = [capture.appName, capture.url ?? capture.windowTitle].compactMap { $0 }.joined(separator: " · ")
        let when = summary.item.remark.updatedAt.formatted(.relative(presentation: .named))
        return where_.isEmpty ? when : "\(where_) · \(when)"
    }
}

struct StatusBadge: View {
    let status: RemarkStatus

    var body: some View {
        Text(status.label)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }

    private var color: Color {
        switch status {
        case .open: .gray
        case .inProgress: .orange
        case .needsInfo: .purple
        case .readyForReview: .blue
        case .validated: .green
        case .discarded: .secondary
        }
    }
}

/// One remark: the capture with its shape, the note, the context, the history, the actions.
private struct RemarkDetailView: View {
    let model: ReviewModel
    let shown: ReviewModel.Shown
    @State private var message = ""
    @State private var confirmsDiscard = false

    private var detail: RemarkDetail { shown.detail }
    private var remark: Remark { detail.item.remark }
    private var actions: [UserAction] { TransitionRules.userActions(from: remark.status) }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    captures
                    Text(remark.note)
                        .font(.title3)
                        .textSelection(.enabled)
                    if let generalNote = detail.capture.generalNote, generalNote != remark.note {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Context").font(.headline)
                            Text(generalNote).textSelection(.enabled)
                        }
                    }
                    if ClipView.exists(for: detail.capture) {
                        ClipView(capture: detail.capture)
                    }
                    contextGrid
                    history
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            actionBar
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
        }
    }

    /// The capture; next to it, the same window as it is now, while checking a fix.
    @ViewBuilder
    private var captures: some View {
        let before = CaptureWithShapes(shown: shown)
            .onTapGesture(count: 2) { model.openImage() }
            .contextMenu {
                Button("Open Capture") { model.openImage() }
                Button("Show in Finder") { model.revealImage() }
            }
        if let after = model.after {
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Before").font(.headline)
                    before
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Now").font(.headline)
                    Image(nsImage: after.image)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(maxHeight: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                if let place = differentPlace(after) {
                    Label("This window now shows \(place), not the same page.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                if detail.capture.hiddenAreas != nil {
                    Label("The areas you hid are hidden here too. Check that nothing private shows elsewhere.", systemImage: "eye.slash")
                }
                HStack {
                    Text("Validate or Reopen keeps it in the history.").foregroundStyle(.secondary)
                    Button("Capture Again") { model.compareWithNow() }.disabled(model.isComparing)
                    Button("Remove") { model.removeAfter() }
                }
            }
            .font(.callout)
        } else {
            before
            if remark.status == .readyForReview, detail.capture.bundleId != nil {
                HStack {
                    Button {
                        model.compareWithNow()
                    } label: {
                        Label("Compare with Now", systemImage: "rectangle.split.2x1")
                    }
                    .disabled(model.isComparing)
                    .help("Capture the same window again, and show it next to this one")
                    if model.isComparing { ProgressView().controlSize(.small) }
                }
            }
        }
    }

    /// The page the window shows now, when it is another one than on the capture.
    private func differentPlace(_ after: ReviewModel.After) -> String? {
        guard let before = detail.capture.url.flatMap(URLComponents.init(string:)),
              let url = after.pending.context.url, let now = URLComponents(string: url),
              (before.host, before.port) != (now.host, now.port) || before.path != now.path
        else { return nil }
        return (now.host ?? "") + now.path
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(detail.item.id)
                .font(.system(.title, design: .monospaced))
                .fontWeight(.bold)
                .textSelection(.enabled)
            StatusBadge(status: remark.status)
            Spacer()
            TriageMenu(triage: Binding(get: { remark.sorting }, set: { model.sort($0) }))
        }
    }

    private var contextGrid: some View {
        let capture = detail.capture
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            if let app = capture.appName {
                row("App", Text(app))
            }
            if let url = capture.url {
                if let link = URL(string: url), link.scheme != nil {
                    row("URL", Link(url, destination: link))
                } else {
                    row("URL", Text(url))
                }
            }
            if let title = capture.windowTitle {
                row("Window", Text(title))
            }
            if let element = remark.element {
                row("Element", Text(([element.components?.joined(separator: " in ")].compactMap { $0 } + [element.selector]).joined(separator: " · ")))
                if let source = element.source { row("Source", Text(source)) }
            }
            ForEach(Array((capture.consoleErrors ?? []).enumerated()), id: \.offset) { _, error in
                row("Error", Text(error.message).font(.system(.callout, design: .monospaced)))
            }
            row("Size", Text("\(Int(capture.windowWidth))×\(Int(capture.windowHeight)) pt @\(capture.scale.formatted())x"))
            row("Taken", Text(capture.createdAt.formatted(date: .abbreviated, time: .shortened)))
        }
        .font(.callout)
    }

    private func row(_ label: String, _ value: some View) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            value.lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        }
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("History").font(.headline)
            ForEach(detail.events) { event in
                EventRow(event: event)
            }
        }
    }

    // MARK: - Actions

    private var placeholder: String {
        switch remark.status {
        case .needsInfo: "Your answer to Claude's question"
        case .readyForReview: "What still does not work, to reopen it"
        case .validated: "Why it needs work again"
        default: "A comment"
        }
    }

    private var actionBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            TextField(placeholder, text: $message, axis: .vertical)
                .lineLimit(2...5)
                .returnInsertsNewline()
                .textFieldStyle(.roundedBorder)
            HStack {
                // Discard stays apart, on the left, and asks first: never the button at hand.
                if let discard = actions.first(where: { $0.kind == .discard }) {
                    Button(discard.title, role: .destructive) { confirmsDiscard = true }
                        .confirmationDialog(
                            "Discard \(detail.item.id)?",
                            isPresented: $confirmsDiscard
                        ) {
                            Button(discard.title, role: .destructive) {
                                model.perform(discard, message: message)
                                message = ""
                            }
                        } message: {
                            Text("It leaves the active remarks and Claude's list. You can restore it from Closed.")
                        }
                }
                Spacer()
                let others = actions.filter { $0.kind != .discard }
                let comment = Button("Comment") {
                    model.comment(message)
                    message = ""
                }
                .disabled(trimmed.isEmpty)
                if others.isEmpty {
                    // Nothing else to do here: commenting is the main action.
                    comment.buttonStyle(.borderedProminent)
                        .keyboardShortcut(.return, modifiers: .command)
                } else {
                    comment
                }
                ForEach(Array(others.reversed())) { action in
                    let button = Button(action.title) {
                        model.perform(action, message: message)
                        message = ""
                    }
                    .disabled(action.message == .required && trimmed.isEmpty)
                    if action.id == others.first?.id {
                        button.buttonStyle(.borderedProminent)
                            .keyboardShortcut(.return, modifiers: .command)
                    } else {
                        button
                    }
                }
            }
        }
    }

    private var trimmed: String {
        message.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The capture, this remark's shape drawn, the others of the same capture faded.
private struct CaptureWithShapes: View {
    let shown: ReviewModel.Shown

    var body: some View {
        if let image = shown.image {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .overlay {
                    Canvas { context, size in
                        for sibling in shown.siblings {
                            let remark = sibling.remark
                            var layer = context
                            if remark.id != shown.detail.item.remark.id {
                                layer.opacity = AnnotationStyle.fadedOpacity
                            }
                            ShapeDrawing.draw(
                                remark.shape.layout(width: size.width, height: size.height),
                                number: remark.number, selected: false, in: &layer
                            )
                        }
                    }
                    .allowsHitTesting(false)
                }
                .frame(maxHeight: 420)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .help("Double-click to open the capture")
        } else {
            Text("The capture's image is missing.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 120)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        }
    }
}

/// One entry of the history.
private struct EventRow: View {
    let event: RemarkEvent

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: event.author == .claude ? "sparkle" : "person.fill")
                .foregroundStyle(event.author == .claude ? .orange : .secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).fontWeight(.medium)
                        .strikethrough(event.overridden)
                    Text(event.createdAt.formatted(.relative(presentation: .named)))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                if event.overridden {
                    Text("Not applied: a change made on another Mac came first.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let body = event.body, event.kind != .renumbered {
                    Text(body).textSelection(.enabled)
                }
                if let files = event.files, !files.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(files, id: \.self) { file in
                            Text(file).font(.system(.caption, design: .monospaced))
                        }
                    }
                    .textSelection(.enabled)
                }
                if let commit = event.commitSha {
                    Text("Commit \(String(commit.prefix(12)))")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                if let captureId = event.captureId {
                    AttachmentThumbnail(captureId: captureId)
                }
            }
        }
    }

    private var title: String {
        let who = event.author == .claude ? "Claude" : "You"
        switch event.kind {
        case .created:
            return "\(who) created it"
        case .comment:
            return "\(who) commented"
        case .renumbered:
            return "Renumbered: it was \(event.body ?? "another number"), which another Mac had given first"
        case .attachment:
            return event.role == .after ? "\(who) captured it again, after the fix" : "\(who) attached a capture"
        case .triage:
            let labels = event.triage?.labels ?? []
            return labels.isEmpty ? "\(who) cleared how it is sorted" : "\(who) sorted it: \(labels.joined(separator: " · "))"
        case .statusChange:
            guard let to = event.toStatus else { return who }
            switch (event.author, to) {
            case (.claude, .inProgress): return "Claude took it"
            case (.claude, .needsInfo): return "Claude asked a question"
            case (.claude, .readyForReview): return "Claude fixed it"
            case (.claude, .open): return "Claude gave it back"
            case (.user, .validated): return "You validated it"
            case (.user, .discarded): return "You discarded it"
            case (.user, .open) where event.fromStatus == .needsInfo: return "You answered"
            case (.user, .open): return "You reopened it"
            default: return "\(who): \(to.label)"
            }
        }
    }
}

/// A capture attached to the remark, with what the user drew on it: a click opens it full size.
private struct AttachmentThumbnail: View {
    let captureId: String
    @State private var image: NSImage?

    private var url: URL? {
        let directory = RetoucheStore.defaultDirectory()
        return [CaptureFiles.attachment(captureId: captureId), CaptureFiles.original(captureId: captureId)]
            .map { directory.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    var body: some View {
        Group {
            if let image {
                Button {
                    if let url { NSWorkspace.shared.open(url) }
                } label: {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 320, maxHeight: 200, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
                }
                .buttonStyle(.plain)
                .help("Open the capture")
            } else {
                Label("The capture is not on this Mac yet", systemImage: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .task(id: captureId) {
            image = url.flatMap(NSImage.init(contentsOf:))
        }
    }
}
