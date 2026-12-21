import AppKit
import RetoucheCore
import SwiftUI

/// The browsers of this Mac that can take the extension, and what each still needs.
enum BrowserSetup {
    static let extensionID = "adelfdppjoaafacddejmjillecaadohc"

    struct Browser: Identifiable {
        var name: String
        var bundleId: String
        /// Its folder in Application Support, which holds `NativeMessagingHosts`.
        var support: String
        /// Where it shows its extensions.
        var page: String
        var id: String { bundleId }

        var appURL: URL? { NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) }

        var manifestURL: URL {
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support/\(support)/NativeMessagingHosts/\(BrowserLink.hostName).json")
        }
    }

    static let browsers = [
        Browser(name: "Google Chrome", bundleId: "com.google.Chrome", support: "Google/Chrome", page: "chrome://extensions"),
        Browser(name: "Arc", bundleId: "company.thebrowser.Browser", support: "Arc/User Data", page: "arc://extensions"),
        Browser(name: "Microsoft Edge", bundleId: "com.microsoft.edgemac", support: "Microsoft Edge", page: "edge://extensions"),
        Browser(name: "Brave", bundleId: "com.brave.Browser", support: "BraveSoftware/Brave-Browser", page: "brave://extensions"),
    ]

    static var extensionFolder: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension", isDirectory: true)
    }

    private static var relay: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("retouche-mcp")
    }

    private static func manifest() throws -> Data? {
        try relay.map { try BrowserLink.manifest(relayPath: $0.path, extensionID: extensionID) }
    }

    /// Whether the browser knows this copy of Retouche.
    static func isSetUp(_ browser: Browser) -> Bool {
        guard let wanted = try? manifest() else { return false }
        return (try? Data(contentsOf: browser.manifestURL)) == wanted
    }

    /// Tells the browser which program the extension may start. Only when the user asks.
    static func setUp(_ browser: Browser) throws {
        guard let data = try manifest() else { return }
        try FileManager.default.createDirectory(
            at: browser.manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: browser.manifestURL, options: .atomic)
    }

    static func remove(_ browser: Browser) throws {
        try FileManager.default.removeItem(at: browser.manifestURL)
    }
}

struct BrowsersSettingsView: View {
    @State private var setUp: Set<String> = []
    @State private var isConnected = false
    @State private var errorMessage: String?

    private var installed: [BrowserSetup.Browser] { BrowserSetup.browsers.filter { $0.appURL != nil } }

    var body: some View {
        Form {
            Section {
                if installed.isEmpty {
                    Text("No supported browser on this Mac: Chrome, Arc, Edge or Brave.").foregroundStyle(.secondary)
                }
                ForEach(installed) { browser in
                    LabeledContent(browser.name) {
                        if setUp.contains(browser.id) {
                            Button("Remove") { change { try BrowserSetup.remove(browser) } }
                        } else {
                            Button("Set Up") { change { try BrowserSetup.setUp(browser) } }
                        }
                    }
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.callout)
                }
            } header: {
                Text("Browsers")
            } footer: {
                Text("With the extension, a remark on a web page says which element it points at: its selector, its component and its source file when the framework tells, and the errors in the console. Never the text of the page.")
            }
            if !setUp.isEmpty {
                Section("Install the Extension") {
                    LabeledContent("1. Open this page in the browser") {
                        ForEach(installed.filter { setUp.contains($0.id) }) { browser in
                            Button("Copy \(browser.page)") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(browser.page, forType: .string)
                            }
                        }
                    }
                    LabeledContent("2. Turn on Developer mode, then drop this folder on the page") {
                        Button("Show the Folder") {
                            if let folder = BrowserSetup.extensionFolder {
                                NSWorkspace.shared.activateFileViewerSelecting([folder])
                            }
                        }
                    }
                    Label(
                        isConnected ? "A browser is connected." : "No browser is connected yet.",
                        systemImage: isConnected ? "checkmark.circle.fill" : "circle.dotted"
                    )
                    .foregroundStyle(isConnected ? .green : .secondary)
                }
            }
        }
        .formStyle(.grouped)
        .task {
            refresh()
            while !Task.isCancelled {
                isConnected = await BrowserBridge.shared.isConnected
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func refresh() {
        setUp = Set(installed.filter(BrowserSetup.isSetUp).map(\.id))
    }

    private func change(_ action: () throws -> Void) {
        errorMessage = nil
        do {
            try action()
        } catch {
            errorMessage = error.localizedDescription
        }
        refresh()
    }
}
