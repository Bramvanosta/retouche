import AppKit
import RetoucheCore
import SwiftUI

/// A new project: its key, its name, its repository.
struct NewProjectView: View {
    var context: CaptureContext
    var create: (_ key: String, _ name: String, _ repoPath: String?) throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var name = ""
    @State private var repoPath: String?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("New Project").font(.headline)
            Form {
                TextField("Key", text: $key, prompt: Text("MA"))
                    .onChange(of: key) { _, value in key = value.uppercased() }
                TextField("Name", text: $name, prompt: Text(context.appName ?? "My App"))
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
            Text("Remark IDs start with the key: \(key.isEmpty ? "MA" : key)-1. The repository lets Claude Code find the project's remarks.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red).font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create") { submit() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!ProjectKey.isValid(key) || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "The project's repository"
        if panel.runModal() == .OK, let url = panel.url {
            repoPath = url.standardizedFileURL.path
            if name.isEmpty { name = url.lastPathComponent }
        }
    }

    private func submit() {
        do {
            try create(key, name.trimmingCharacters(in: .whitespaces), repoPath)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
