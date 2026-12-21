import RetoucheCore
import SwiftUI

/// The editor: the capture to draw on, the tools and Save in the window's toolbar, and in the
/// inspector the project, the remarks and the note. ⌘↩ saves, Esc cancels.
struct EditorView: View {
    @Bindable var model: EditorModel
    @FocusState private var focus: Field?
    @State private var showsInspector = true

    enum Field: Hashable {
        case note
        case remark(UUID)
    }

    var body: some View {
        AnnotationCanvasView(model: model)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.background.secondary)
            .navigationTitle(model.targetRemark.map { "Add to \($0.id)" } ?? "New Remark")
            .navigationSubtitle(contextLine)
            .toolbar { toolbar }
            .inspector(isPresented: $showsInspector) {
                inspector
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 440)
            }
            .onAppear { focus = model.isCreatingProject ? nil : .note }
            .onChange(of: model.focusRequest) { _, id in
                if let id {
                    showsInspector = true
                    focus = .remark(id)
                }
            }
            .sheet(isPresented: $model.isCreatingProject, onDismiss: { focus = .note }) {
                NewProjectView(context: model.pending.context) { key, name, repoPath in
                    try model.createProject(key: key, name: name, repoPath: repoPath)
                }
            }
    }

    /// Where the capture comes from: the app, the page or the window, and its size.
    private var contextLine: String {
        let context = model.pending.context
        let parts = [context.appName, context.url ?? context.windowTitle].compactMap { $0 }
        let size = "\(Int(model.pending.pointSize.width))×\(Int(model.pending.pointSize.height)) pt @\(model.pending.scale.formatted())x"
        return (parts + [size]).joined(separator: " · ")
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Picker("Tool", selection: $model.tool) {
                Label("Rectangle", systemImage: "rectangle").tag(AnnotationTool.rect)
                    .help("Rectangle ⌘1")
                Label("Arrow", systemImage: "arrow.up.right").tag(AnnotationTool.arrow)
                    .help("Arrow ⌘2")
                Label("Pin", systemImage: "mappin").tag(AnnotationTool.pin)
                    .help("Pin ⌘3")
                Label("Hide", systemImage: "eye.slash").tag(AnnotationTool.hide)
                    .help("Hide ⌘4: cover private data, for good, before the capture is saved")
            }
            .pickerStyle(.segmented)
            .help("Draw on the capture: each shape is a remark with its own note")
            // The shortcuts, without stealing letters from the note fields.
            .background {
                Group {
                    Button("") { model.tool = .rect }.keyboardShortcut("1")
                    Button("") { model.tool = .arrow }.keyboardShortcut("2")
                    Button("") { model.tool = .pin }.keyboardShortcut("3")
                    Button("") { model.tool = .hide }.keyboardShortcut("4")
                }
                .hidden()
            }
        }
        ToolbarItem(placement: .cancellationAction) {
            Button("Cancel", role: .cancel) { model.requestCancel() }
                .help("Discard this capture (Esc)")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Save") { model.save() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.missing != nil || model.isSaving)
                .help(model.missing ?? (model.targetRemark.map { "Add the capture to \($0.id) (⌘↩)" } ?? "Save the remarks (⌘↩)"))
        }
        ToolbarItem(placement: .primaryAction) {
            Button {
                showsInspector.toggle()
            } label: {
                Label("Inspector", systemImage: "sidebar.trailing")
            }
            .help(showsInspector ? "Hide the Remarks" : "Show the Remarks")
        }
    }

    // MARK: - Inspector

    private var inspector: some View {
        Form {
            projectSection
            destinationSection
            if model.destination == .newRemarks, !model.canvas.items.isEmpty {
                remarksSection
            }
            noteSection
            if !model.consoleErrors.isEmpty {
                consoleSection
            }
            if let clip = model.pending.clip {
                ClipSection(model: model, clip: clip)
            }
        }
        .onChange(of: model.projectId) { _, _ in model.reloadRemarkChoices() }
        .formStyle(.grouped)
        .safeAreaInset(edge: .bottom) { status }
    }

    private var projectSection: some View {
        Section {
            Picker("Project", selection: $model.projectId) {
                if model.projects.isEmpty {
                    Text("No project yet").tag(Int64?.none)
                }
                ForEach(model.projects) { project in
                    Text("\(project.name) · \(project.key)").tag(project.id)
                }
            }
            if model.destination == .newRemarks, let rule = model.ruleToRemember, let project = model.project {
                Toggle("Send \(rule.label) to \(project.key) next time", isOn: $model.rememberRule)
            }
            Button("New Project…") { model.isCreatingProject = true }
        } footer: {
            reasonLabel
        }
    }

    /// New remarks, or the capture added to a remark already there: to show a fix that still
    /// does not work, without a new remark.
    private var destinationSection: some View {
        Section {
            Picker("Add to", selection: $model.destination) {
                Text("New Remarks").tag(EditorModel.Destination.newRemarks)
                Text("Existing Remark").tag(EditorModel.Destination.existingRemark)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if model.destination == .existingRemark {
                if model.remarkChoices.isEmpty {
                    Text("This project has no remark yet.").foregroundStyle(.secondary)
                } else {
                    Picker("Remark", selection: $model.remarkID) {
                        ForEach(model.remarkChoices) { summary in
                            Text("\(summary.id) · \(summary.item.remark.status.label) · \(Self.excerpt(summary.item.remark.note))")
                                .tag(Optional(summary.id))
                        }
                    }
                }
                if let label = model.reopenLabel {
                    Toggle(label, isOn: $model.reopen)
                }
            }
        } footer: {
            if model.destination == .existingRemark {
                Text("The capture, with what you draw on it, joins the remark's history; the note below is your comment. Claude sees it with the remark.")
            }
        }
    }

    private static func excerpt(_ note: String) -> String {
        let line = note.split(whereSeparator: \.isNewline).first.map(String.init) ?? note
        return line.count > 40 ? line.prefix(39) + "…" : line
    }

    @ViewBuilder
    private var reasonLabel: some View {
        switch model.reason {
        case let .rule(rule) where model.projectId != nil:
            Text("Picked by its rule: \(rule.label)")
        case .lastUsed:
            Text("The last project you used")
        default:
            EmptyView()
        }
    }

    private var remarksSection: some View {
        Section {
            ForEach(Array($model.canvas.items.enumerated()), id: \.element.id) { index, $item in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(index + 1)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(ShapeDrawing.accent))
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                        .accessibilityLabel("Remark \(index + 1)")
                    VStack(alignment: .leading, spacing: 6) {
                        TextField("Remark \(index + 1)", text: $item.note, prompt: Text("What should change here"), axis: .vertical)
                            .lineLimit(1...6)
                            .returnInsertsNewline()
                            .labelsHidden()
                            .focused($focus, equals: .remark(item.id))
                        TriageMenu(triage: $item.triage)
                        if let element = model.element(for: item.shape) {
                            ElementLabel(element: element)
                        }
                    }
                    Button {
                        model.remove(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove remark \(index + 1)")
                    .help("Remove remark \(index + 1)")
                }
                .padding(.vertical, 2)
                .listRowBackground(
                    item.id == model.canvas.selectedID ? Color.accentColor.opacity(0.12) : nil
                )
                .contentShape(Rectangle())
                .onTapGesture { model.canvas.selectedID = item.id }
            }
        } header: {
            Text("Remarks")
        } footer: {
            Text("Drag a shape to move it. Delete removes the one selected.")
        }
        .onChange(of: focus) { _, field in
            if case let .remark(id) = field { model.canvas.selectedID = id }
        }
    }

    private var noteTitle: String {
        if model.destination == .existingRemark { return "Comment" }
        return model.canvas.items.isEmpty ? "Note" : "Context"
    }

    private var notePrompt: String {
        if model.destination == .existingRemark { return "Optional: what still does not work" }
        return model.canvas.items.isEmpty ? "What should change in this window" : "Optional: what the remarks have in common"
    }

    private var noteSection: some View {
        Section {
            TextField(
                noteTitle,
                text: $model.note,
                prompt: Text(notePrompt),
                axis: .vertical
            )
            .lineLimit(4...12)
            .returnInsertsNewline()
            .labelsHidden()
            .focused($focus, equals: .note)
            if model.canvas.items.isEmpty, model.destination == .newRemarks {
                TriageMenu(triage: $model.noteTriage)
            }
        } header: {
            Text(noteTitle)
        } footer: {
            if model.canvas.items.isEmpty, model.destination == .newRemarks {
                Text("Or draw on the capture to point at what needs work.")
            }
        }
    }

    private var consoleSection: some View {
        Section {
            ForEach(Array(model.consoleErrors.enumerated()), id: \.offset) { index, error in
                HStack(alignment: .firstTextBaseline) {
                    Text(error.message)
                        .font(.system(.caption, design: .monospaced))
                        .lineLimit(3)
                        .help(error.source ?? error.message)
                    Spacer(minLength: 0)
                    Button {
                        model.consoleErrors.remove(at: index)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove this error")
                }
            }
        } header: {
            Text("Console Errors")
        } footer: {
            Text("Saved with the capture, for Claude. Remove the ones that have nothing to do with it.")
        }
    }

    /// What still stops Save, or why saving failed, under the form.
    @ViewBuilder
    private var status: some View {
        if let error = model.errorMessage {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .statusStyle()
        } else if model.isSaving {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Saving…")
            }
            .statusStyle()
        } else if let missing = model.missing, model.hasContent {
            Text(missing)
                .foregroundStyle(.secondary)
                .statusStyle()
        }
    }
}

private extension View {
    func statusStyle() -> some View {
        font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
    }
}

/// The element of the page a remark points at: its component, or its selector.
struct ElementLabel: View {
    let element: PageElement

    var body: some View {
        Label {
            Text([element.components?.first.map { "<\($0)>" } ?? element.selector, element.source].compactMap { $0 }.joined(separator: " · "))
                .lineLimit(1)
                .truncationMode(.middle)
        } icon: {
            Image(systemName: "chevron.left.forwardslash.chevron.right")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help([element.components?.joined(separator: " in "), element.selector, element.source].compactMap { $0 }.joined(separator: "\n"))
    }
}
