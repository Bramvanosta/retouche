import AppKit
import RetoucheCore
import SafariServices
import SwiftUI

/// The browsers of this Mac that can take the extension, and what each still needs.
enum BrowserSetup {
    struct Browser: Identifiable {
        var name: String
        var bundleId: String
        var kind = BrowserKind.chromium
        /// The folder in Application Support that holds its `NativeMessagingHosts`: Firefox and
        /// what is made from it share one.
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
        Browser(name: "Firefox", bundleId: "org.mozilla.firefox", kind: .firefox, support: "Mozilla", page: firefoxPage),
        Browser(name: "Zen", bundleId: "app.zen-browser.zen", kind: .firefox, support: "Mozilla", page: firefoxPage),
    ]

    private static let firefoxPage = "about:debugging#/runtime/this-firefox"

    static var extensionFolder: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("BrowserExtension", isDirectory: true)
    }

    static var firefoxExtension: URL? {
        Bundle.main.url(forResource: "Retouche", withExtension: "xpi")
    }

    private static var relay: URL? {
        Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("retouche-mcp")
    }

    private static func manifest(for browser: Browser) throws -> Data? {
        try relay.map { try BrowserLink.manifest(relayPath: $0.path, for: browser.kind) }
    }

    /// Whether the browser knows this copy of Retouche.
    static func isSetUp(_ browser: Browser) -> Bool {
        guard let wanted = try? manifest(for: browser) else { return false }
        return (try? Data(contentsOf: browser.manifestURL)) == wanted
    }

    /// Tells the browser which program the extension may start. Only when the user asks.
    static func setUp(_ browser: Browser) throws {
        guard let data = try manifest(for: browser) else { return }
        try FileManager.default.createDirectory(
            at: browser.manifestURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try data.write(to: browser.manifestURL, options: .atomic)
    }

    static func remove(_ browser: Browser) throws {
        try FileManager.default.removeItem(at: browser.manifestURL)
    }
}

/// The extension the app carries for Safari, which finds it there and lets the user turn it on.
enum SafariExtension {
    static var bundleId: String { "\(Bundle.main.bundleIdentifier ?? "app.retouche.Retouche").Safari" }

    enum State {
        case on, off
        /// Safari lists the extensions of signed apps only.
        case unknown
    }

    static func state() async -> State {
        guard let state = try? await SFSafariExtensionManager.stateOfSafariExtension(withIdentifier: bundleId) else { return .unknown }
        return state.isEnabled ? .on : .off
    }

    /// Opens Safari's settings on the extension.
    static func showSettings() async throws {
        try await SFSafariApplication.showPreferencesForExtension(withIdentifier: bundleId)
    }
}

struct BrowsersSettingsView: View {
    @State private var setUp: Set<String> = []
    @State private var isConnected = false
    @State private var safari: SafariExtension.State?
    @State private var errorMessage: String?

    private var installed: [BrowserSetup.Browser] { BrowserSetup.browsers.filter { $0.appURL != nil } }

    private func ready(_ kind: BrowserKind) -> [BrowserSetup.Browser] {
        installed.filter { $0.kind == kind && setUp.contains($0.id) }
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    if safari == .on { Text("On") }
                    Button("Open Safari Settings…") {
                        errorMessage = nil
                        Task {
                            do { try await SafariExtension.showSettings() } catch { errorMessage = error.localizedDescription }
                        }
                    }
                    .disabled(safari == .unknown)
                } label: {
                    Text("Safari")
                    switch safari {
                    case .off: Text("Turn Retouche on in its extensions, then allow it on the sites you work on.")
                    case .unknown: Text("Safari does not list the extension: this copy of Retouche, or another one on this Mac, is not signed.")
                    case .on, nil: EmptyView()
                    }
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
            if !ready(.chromium).isEmpty {
                Section("Install the Extension in \(names(.chromium))") {
                    pages(.chromium)
                    LabeledContent("2. Turn on Developer mode, then drop this folder on the page") {
                        showButton("Show the Folder", BrowserSetup.extensionFolder)
                    }
                }
            }
            if !ready(.firefox).isEmpty {
                Section {
                    pages(.firefox)
                    LabeledContent("2. Click Load Temporary Add-on, then choose this file") {
                        showButton("Show the File", BrowserSetup.firefoxExtension)
                    }
                } header: {
                    Text("Install the Extension in \(names(.firefox))")
                } footer: {
                    Text("It stays until the browser quits: Firefox keeps only the extensions Mozilla has signed, and this one is not yet.")
                }
            }
            if !setUp.isEmpty {
                Label(
                    isConnected ? "A browser is connected." : "No browser is connected yet.",
                    systemImage: isConnected ? "checkmark.circle.fill" : "circle.dotted"
                )
                .foregroundStyle(isConnected ? .green : .secondary)
            }
        }
        .formStyle(.grouped)
        .task {
            refresh()
            while !Task.isCancelled {
                isConnected = await BrowserBridge.shared.isConnected
                safari = await SafariExtension.state()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func names(_ kind: BrowserKind) -> String {
        ready(kind).map(\.name).formatted(.list(type: .or).locale(Locale(identifier: "en")))
    }

    private func pages(_ kind: BrowserKind) -> some View {
        LabeledContent("1. Open this page in the browser") {
            ForEach(Set(ready(kind).map(\.page)).sorted(), id: \.self) { page in
                Button("Copy \(page)") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(page, forType: .string)
                }
            }
        }
    }

    private func showButton(_ title: String, _ url: URL?) -> some View {
        Button(title) {
            if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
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
