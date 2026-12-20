import AppKit
import RetoucheCore
import SwiftUI

/// The projects: add one, change its name, its repository and its detection rules, delete one.
struct ProjectsSettingsView: View {
    @State private var projects: [Project] = []
    @State private var selection: Int64?
    @State private var isAdding = false
    @State private var deleting: Project?
    @State private var errorMessage: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(projects, selection: $selection) { project in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(project.name)
                        Text(project.key).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(project.id)
                    .contextMenu {
                        Button("Delete…", role: .destructive) { deleting = project }
                    }
                }
                .listStyle(.sidebar)
                Divider()
                HStack {
                    Button {
                        isAdding = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("New Project")
                    Button {
                        deleting = projects.first { $0.id == selection }
                    } label: {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(.borderless)
                    .disabled(selection == nil)
                    .help("Delete the Project")
                    Spacer()
                }
                .padding(8)
            }
            .frame(width: 190)

            Divider()

            Group {
                if let project = projects.first(where: { $0.id == selection }) {
                    ProjectEditor(project: project, save: save)
                        .id(project.id)
                } else {
                    VStack(spacing: 8) {
                        Text(projects.isEmpty ? "No project yet" : "Select a project")
                            .foregroundStyle(.secondary)
                        if let errorMessage {
                            Text(errorMessage).foregroundStyle(.red).font(.callout)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $isAdding) {
            NewProjectView(context: CaptureContext()) { key, name, repoPath in
                let project = try SharedStore.open().createProject(key: key, name: name, repoPath: repoPath)
                reload()
                selection = project.id
            }
        }
        .alert(
            "Delete “\(deleting?.name ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { project in
            Button("Delete", role: .destructive) { delete(project) }
            Button("Cancel", role: .cancel) {}
        } message: { project in
            Text(deletionMessage(project))
        }
    }

    private func deletionMessage(_ project: Project) -> String {
        let count = (try? SharedStore.open().statusCounts(projectKey: project.key).values.reduce(0, +)) ?? 0
        let remarks = count == 1 ? "Its remark" : "Its \(count) remarks"
        let where_ = SyncStatus.shared.isEnabled ? "from this Mac and from your other Macs" : "from this Mac"
        return "\(remarks), with their captures and history, will be deleted \(where_). "
            + "You can’t undo this. Its key, \(project.key), can serve again for a new project."
    }

    private func delete(_ project: Project) {
        do {
            try SharedStore.open().deleteProject(key: project.key)
            selection = nil
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func reload() {
        do {
            projects = try SharedStore.open().projects()
            if selection == nil { selection = projects.first?.id }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save(_ project: Project) throws {
        try SharedStore.open().updateProject(project)
        reload()
    }
}

/// A rule being edited: its type and its pattern.
private struct RuleRow: Identifiable, Hashable {
    enum Kind: String, CaseIterable, Identifiable {
        case url = "URL"
        case bundleId = "App"
        case title = "Title"
        var id: Self { self }

        var prompt: String {
            switch self {
            case .url: "localhost:3000 or *.example.com/admin/*"
            case .bundleId: "com.example.myapp"
            case .title: "Regular expression, such as ^My App"
            }
        }
    }

    let id = UUID()
    var kind: Kind
    var pattern: String

    init(kind: Kind, pattern: String) {
        self.kind = kind
        self.pattern = pattern
    }

    init(_ rule: DetectionRule) {
        switch rule {
        case let .url(pattern): self.init(kind: .url, pattern: pattern)
        case let .bundleId(pattern): self.init(kind: .bundleId, pattern: pattern)
        case let .title(pattern): self.init(kind: .title, pattern: pattern)
        }
    }

    var rule: DetectionRule {
        let pattern = pattern.trimmingCharacters(in: .whitespaces)
        return switch kind {
        case .url: .url(pattern)
        case .bundleId: .bundleId(pattern)
        case .title: .title(pattern)
        }
    }
}

private struct ProjectEditor: View {
    let project: Project
    let save: (Project) throws -> Void

    @State private var name: String
    @State private var repoPath: String?
    @State private var rules: [RuleRow]
    @State private var errorMessage: String?

    init(project: Project, save: @escaping (Project) throws -> Void) {
        self.project = project
        self.save = save
        _name = State(initialValue: project.name)
        _repoPath = State(initialValue: project.repoPath)
        _rules = State(initialValue: project.rules.map(RuleRow.init))
    }

    private var edited: Project {
        var edited = project
        edited.name = name.trimmingCharacters(in: .whitespaces)
        edited.repoPath = repoPath
        edited.rules = rules.map(\.rule)
        return edited
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Key", value: project.key)
                TextField("Name", text: $name)
                LabeledContent("Repository") {
                    HStack {
                        Text(repoPath.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "None")
                            .foregroundStyle(repoPath == nil ? .secondary : .primary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Button("Choose…", action: chooseFolder)
                    }
                }
            }

            Section {
                ForEach($rules) { $row in
                    HStack {
                        Picker("Type", selection: $row.kind) {
                            ForEach(RuleRow.Kind.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                        TextField("Pattern", text: $row.pattern, prompt: Text(row.kind.prompt))
                            .labelsHidden()
                        Button {
                            rules.removeAll { $0.id == row.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Remove the rule")
                    }
                }
                Button("Add Rule") { rules.append(RuleRow(kind: .url, pattern: "")) }
            } header: {
                Text("Detection rules")
            } footer: {
                Text("A capture goes to the project whose rule matches: URL first, then title, then app. * stands for any text.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
            }

            HStack {
                Spacer()
                Button("Revert") {
                    name = project.name
                    repoPath = project.repoPath
                    rules = project.rules.map(RuleRow.init)
                    errorMessage = nil
                }
                .disabled(edited == project)
                Button("Save") {
                    do {
                        try save(edited)
                        errorMessage = nil
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(edited == project || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .formStyle(.grouped)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "The project's repository"
        if let repoPath { panel.directoryURL = URL(fileURLWithPath: repoPath) }
        if panel.runModal() == .OK, let url = panel.url {
            repoPath = url.standardizedFileURL.path
        }
    }
}
