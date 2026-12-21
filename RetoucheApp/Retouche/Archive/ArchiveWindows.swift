import AppKit
import RetoucheCore
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A `.retouche` archive, declared in Info.plist.
    static let retoucheArchive = UTType(exportedAs: "app.retouche.archive", conformingTo: .data)
}

/// Export and import by hand: projects carried in a `.retouche` file, from one Mac to another
/// whatever their iCloud account.
@MainActor
enum ArchiveWindows {
    static func showExport() {
        WindowPresenter.shared.show(id: "export", title: "Export Remarks") {
            ExportView { WindowPresenter.shared.close(id: "export") }
        }
    }

    static func chooseImport() {
        let panel = NSOpenPanel()
        panel.title = "Import Remarks"
        panel.prompt = "Open"
        panel.allowedContentTypes = [.retoucheArchive]
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        showImport(url)
    }

    /// Opens an archive, from the open panel or a double-click in the Finder.
    static func showImport(_ url: URL) {
        let archive: RetoucheArchive
        let previews: [ImportPreview]
        do {
            archive = try RetoucheArchive(contentsOf: url)
            previews = try SharedStore.open().importPreview(archive)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Retouche could not open “\(url.lastPathComponent)”"
            alert.informativeText = error.localizedDescription
            NSApp.activate()
            alert.runModal()
            return
        }
        // One archive at a time: another one takes the window's place.
        WindowPresenter.shared.close(id: "import")
        WindowPresenter.shared.show(id: "import", title: "Import “\(url.deletingPathExtension().lastPathComponent)”") {
            ImportView(archive: archive, previews: previews) { WindowPresenter.shared.close(id: "import") }
        }
    }
}

// MARK: - Export

private struct ExportView: View {
    let close: () -> Void
    @State private var projects: [Project] = []
    @State private var chosen: Set<String> = []
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    if projects.isEmpty {
                        Text("No project yet").foregroundStyle(.secondary)
                    }
                    ForEach(projects) { project in
                        Toggle(isOn: binding(project.key)) {
                            Text(project.name)
                            Text(remarkCount(project))
                        }
                    }
                } header: {
                    HStack {
                        Text("Projects")
                        Spacer()
                        Button(chosen.count == projects.count ? "Select None" : "Select All") {
                            chosen = chosen.count == projects.count ? [] : Set(projects.map(\.key))
                        }
                        .buttonStyle(.link)
                        .font(.callout)
                    }
                } footer: {
                    Text("The archive holds each project's captures, remarks and history. Import it in Retouche on another Mac: it adds what that Mac lacks, and overwrites nothing.")
                }
            }
            .formStyle(.grouped)
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Export…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
            .padding(20)
        }
        .frame(width: 460, height: 420)
        .onAppear {
            projects = (try? SharedStore.open().projects()) ?? []
            chosen = Set(projects.map(\.key))
        }
    }

    private func binding(_ key: String) -> Binding<Bool> {
        Binding(get: { chosen.contains(key) }, set: { if $0 { chosen.insert(key) } else { chosen.remove(key) } })
    }

    private func remarkCount(_ project: Project) -> String {
        let count = (try? SharedStore.open().statusCounts(projectKey: project.key).values.reduce(0, +)) ?? 0
        return "\(project.key) · \(count == 1 ? "1 remark" : "\(count) remarks")"
    }

    private func export() {
        let keys = projects.map(\.key).filter(chosen.contains)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.retoucheArchive]
        let day = Date().formatted(.iso8601.year().month().day())
        panel.nameFieldStringValue = keys.count == 1 ? "Retouche \(keys[0]) \(day)" : "Retouche \(day)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try SharedStore.open().exportArchive(to: url, projectKeys: keys.count == projects.count ? nil : keys)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            close()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Import

private struct ImportView: View {
    let archive: RetoucheArchive
    let close: () -> Void
    @State private var rows: [Row]
    @State private var result: ImportResult?
    @State private var errorMessage: String?

    struct Row: Identifiable {
        var preview: ImportPreview
        var included = true
        var targetKey: String
        var id: String { preview.key }
    }

    init(archive: RetoucheArchive, previews: [ImportPreview], close: @escaping () -> Void) {
        self.archive = archive
        self.close = close
        _rows = State(initialValue: previews.map { Row(preview: $0, included: $0.newRemarks > 0 || $0.localName == nil, targetKey: $0.key) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let result {
                done(result)
            } else {
                choices
            }
        }
        .frame(width: 560, height: 460)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    ForEach($rows) { $row in
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle(isOn: $row.included) {
                                Text(row.preview.name)
                                Text(counts(row.preview))
                            }
                            if row.included {
                                HStack {
                                    TextField("Key here", text: $row.targetKey)
                                        .frame(width: 140)
                                    Text(outcome(row)).font(.callout).foregroundStyle(.secondary)
                                }
                                .padding(.leading, 20)
                            }
                        }
                    }
                } header: {
                    Text("Exported \(archive.manifest.exportedAt.formatted(date: .abbreviated, time: .shortened))")
                } footer: {
                    Text("Importing adds the captures, remarks and history this Mac lacks, and changes nothing it has: its projects keep their name, its remarks their number. Give a project another key to keep it apart from an unrelated project with the same key here.")
                }
            }
            .formStyle(.grouped)
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout).padding(.horizontal, 20)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: close)
                    .keyboardShortcut(.cancelAction)
                Button("Import", action: performImport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!rows.contains(where: \.included))
            }
            .padding(20)
        }
    }

    private func counts(_ preview: ImportPreview) -> String {
        let total = preview.remarks == 1 ? "1 remark" : "\(preview.remarks) remarks"
        let new = preview.newRemarks == preview.remarks ? "all new here" : "\(preview.newRemarks) new here"
        return "\(preview.key) · \(total), \(new)"
    }

    private func outcome(_ row: Row) -> String {
        let key = row.targetKey.uppercased()
        guard ProjectKey.isValid(key) else { return "Up to \(ProjectKey.maxLength) letters or digits, starting with a letter" }
        if key == row.preview.key, let deleted = row.preview.deletedHere {
            return "Deleted here \(deleted.formatted(date: .abbreviated, time: .omitted)): its remarks from before stay deleted"
        }
        let local = key == row.preview.key
            ? row.preview.localName
            : (try? SharedStore.open().project(key: key))?.name
        return local.map { "Merges into “\($0)”" } ?? "A new project"
    }

    private func performImport() {
        let choices = rows.filter(\.included).map { ImportChoice(key: $0.preview.key, targetKey: $0.targetKey) }
        do {
            result = try SharedStore.open().importArchive(archive, choices: choices)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func done(_ result: ImportResult) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section("Imported") {
                    LabeledContent("Remarks added", value: "\(result.remarksAdded)")
                    LabeledContent("Already here", value: "\(result.remarksAlreadyHere)")
                    if !result.projectsCreated.isEmpty {
                        LabeledContent("New projects", value: result.projectsCreated.joined(separator: ", "))
                    }
                    if result.leftAside > 0 {
                        LabeledContent("Left aside", value: "\(result.leftAside)")
                    }
                }
                if !result.renumbered.isEmpty {
                    Section {
                        ForEach(result.renumbered.sorted(by: { $0.key < $1.key }), id: \.key) { old, new in
                            LabeledContent(old, value: new)
                        }
                    } header: {
                        Text("New numbers")
                    } footer: {
                        Text("These numbers were taken here: the remarks got the next free ones. Their history keeps the former ID.")
                    }
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
    }
}
