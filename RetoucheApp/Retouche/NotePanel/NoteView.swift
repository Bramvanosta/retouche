import RetoucheCore
import SwiftUI

/// The note panel: the capture, its project, the note. ⌘↩ saves, Esc cancels.
struct NoteView: View {
    @Bindable var model: NoteModel
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            preview
            contextLine
            projectRow
            if let rule = model.ruleToRemember, let project = model.project {
                Toggle("Remember: \(rule.label) goes to \(project.key)", isOn: $model.rememberRule)
                    .font(.callout)
            }
            TextEditor(text: $model.note)
                .font(.body)
                .focused($noteFocused)
                .frame(minHeight: 80, maxHeight: 160)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .overlay(alignment: .topLeading) {
                    if model.note.isEmpty {
                        Text("What is wrong, or what you want")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
            if let error = model.errorMessage {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Text("⌘↩ to save, Esc to cancel")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") { model.save() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!model.canSave)
            }
        }
        .padding(16)
        .frame(width: 520)
        .onAppear { noteFocused = !model.isCreatingProject }
        .sheet(isPresented: $model.isCreatingProject, onDismiss: { noteFocused = true }) {
            NewProjectView(context: model.pending.context) { key, name, repoPath in
                try model.createProject(key: key, name: name, repoPath: repoPath)
            }
        }
    }

    private var preview: some View {
        Image(decorative: model.pending.image, scale: model.pending.scale)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(maxWidth: .infinity, maxHeight: 240)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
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
    }

    private var projectRow: some View {
        HStack {
            Picker("Project", selection: $model.projectId) {
                if model.projects.isEmpty {
                    Text("No project yet").tag(Int64?.none)
                }
                ForEach(model.projects) { project in
                    Text("\(project.key) · \(project.name)").tag(project.id)
                }
            }
            .fixedSize()
            Button("New Project…") { model.isCreatingProject = true }
            Spacer()
            reasonLabel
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
}
