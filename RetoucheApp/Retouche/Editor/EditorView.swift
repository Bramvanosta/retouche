import RetoucheCore
import SwiftUI

/// The editor: the capture to draw on, and beside it the project, the remarks and the note.
/// ⌘↩ saves, Esc cancels.
struct EditorView: View {
    @Bindable var model: EditorModel
    @FocusState private var focus: Field?

    enum Field: Hashable {
        case note
        case remark(UUID)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                toolbar
                Divider()
                AnnotationCanvasView(model: model)
                    .padding(16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background.secondary)
            }
            Divider()
            sidebar
                .frame(width: 320)
        }
        .onAppear { focus = model.isCreatingProject ? nil : .note }
        .onChange(of: model.focusRequest) { _, id in
            if let id { focus = .remark(id) }
        }
        .sheet(isPresented: $model.isCreatingProject, onDismiss: { focus = .note }) {
            NewProjectView(context: model.pending.context) { key, name, repoPath in
                try model.createProject(key: key, name: name, repoPath: repoPath)
            }
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: 12) {
            Picker("Tool", selection: $model.tool) {
                Label("Rectangle", systemImage: "rectangle").tag(AnnotationTool.rect)
                Label("Arrow", systemImage: "arrow.up.right").tag(AnnotationTool.arrow)
                Label("Pin", systemImage: "mappin").tag(AnnotationTool.pin)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("Draw on the capture: each shape is a remark with its own note. ⌘1, ⌘2, ⌘3")
            // The shortcuts, without stealing letters from the note fields.
            .background {
                Group {
                    Button("") { model.tool = .rect }.keyboardShortcut("1")
                    Button("") { model.tool = .arrow }.keyboardShortcut("2")
                    Button("") { model.tool = .pin }.keyboardShortcut("3")
                }
                .hidden()
            }
            Text(model.canvas.items.isEmpty
                 ? "Draw to point at something, or just write a note."
                 : "Drag a shape to move it, Delete to remove it.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            contextLine
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private var contextLine: some View {
        let context = model.pending.context
        let parts = [context.appName, context.url ?? context.windowTitle].compactMap { $0 }
        let size = "\(Int(model.pending.pointSize.width))×\(Int(model.pending.pointSize.height)) pt @\(model.pending.scale.formatted())x"
        return Text((parts + [size]).joined(separator: " · "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(maxWidth: 420, alignment: .trailing)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    projectSection
                    if !model.canvas.items.isEmpty {
                        remarksSection
                    }
                    noteSection
                }
                .padding(16)
            }
            Divider()
            footer
                .padding(16)
        }
    }

    private var projectSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Project", selection: $model.projectId) {
                    if model.projects.isEmpty {
                        Text("No project yet").tag(Int64?.none)
                    }
                    ForEach(model.projects) { project in
                        Text("\(project.key) · \(project.name)").tag(project.id)
                    }
                }
                .labelsHidden()
                Button {
                    model.isCreatingProject = true
                } label: {
                    Image(systemName: "plus")
                }
                .help("New Project…")
            }
            reasonLabel
            if let rule = model.ruleToRemember, let project = model.project {
                Toggle("Remember: \(rule.label) goes to \(project.key)", isOn: $model.rememberRule)
                    .font(.callout)
            }
        }
    }

    @ViewBuilder
    private var reasonLabel: some View {
        switch model.reason {
        case let .rule(rule) where model.projectId != nil:
            Text("Matched by \(rule.label)").font(.caption).foregroundStyle(.secondary)
        case .lastUsed:
            Text("Last project used").font(.caption).foregroundStyle(.secondary)
        default:
            EmptyView()
        }
    }

    private var remarksSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Remarks").font(.headline)
            ForEach(Array($model.canvas.items.enumerated()), id: \.element.id) { index, $item in
                HStack(alignment: .top, spacing: 8) {
                    Text("\(index + 1)")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(AnnotationCanvasView.accent))
                        .padding(.top, 3)
                    TextField("What is wrong here", text: $item.note, axis: .vertical)
                        .lineLimit(1...6)
                        .textFieldStyle(.roundedBorder)
                        .focused($focus, equals: .remark(item.id))
                    Button {
                        model.remove(item.id)
                    } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .help("Remove remark \(index + 1)")
                    .padding(.top, 4)
                }
                .padding(4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(item.id == model.canvas.selectedID ? Color.accentColor.opacity(0.12) : .clear)
                )
                .onTapGesture { model.canvas.selectedID = item.id }
            }
        }
        .onChange(of: focus) { _, field in
            if case let .remark(id) = field { model.canvas.selectedID = id }
        }
    }

    private var noteSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.canvas.items.isEmpty ? "Note" : "Context (optional)").font(.headline)
            TextEditor(text: $model.note)
                .font(.body)
                .focused($focus, equals: .note)
                .frame(minHeight: 80, maxHeight: 200)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .overlay(alignment: .topLeading) {
                    if model.note.isEmpty {
                        Text(model.canvas.items.isEmpty
                             ? "What is wrong, or what you want, on the whole window"
                             : "What all the remarks have in common")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red).font(.callout)
            } else if let missing = model.missing, model.hasContent {
                Text(missing).foregroundStyle(.secondary).font(.callout)
            }
            HStack {
                Text("⌘↩ to save, Esc to cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.isSaving {
                    ProgressView().controlSize(.small)
                }
                Button("Cancel", role: .cancel) { model.requestCancel() }
                Button("Save") { model.save() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(model.missing != nil || model.isSaving)
            }
        }
    }
}
