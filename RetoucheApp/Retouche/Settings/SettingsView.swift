import AppKit
import KeyboardShortcuts
import ServiceManagement
import SwiftUI

/// The settings window: its panes are toolbar tabs, as in every Mac app's settings.
@MainActor
enum SettingsWindow {
    static func make() -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(pane("General", systemImage: "gearshape",
                                 GeneralSettingsView().frame(width: 560, height: 520)))
        tabs.addTabViewItem(pane("Projects", systemImage: "folder",
                                 ProjectsSettingsView().frame(width: 700, height: 460)))
        tabs.addTabViewItem(pane("Browsers", systemImage: "globe",
                                 BrowsersSettingsView().frame(width: 640, height: 440)))
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.title = "General"
        window.isReleasedWhenClosed = false
        return window
    }

    private static func pane(_ label: String, systemImage: String, _ view: some View) -> NSTabViewItem {
        let controller = NSHostingController(rootView: view)
        // The window's title follows the pane shown.
        controller.title = label
        // The window takes each pane's size.
        controller.sizingOptions = .preferredContentSize
        let item = NSTabViewItem(viewController: controller)
        item.label = label
        item.image = NSImage(systemSymbolName: systemImage, accessibilityDescription: nil)
        return item
    }
}

struct GeneralSettingsView: View {
    @State private var loginItemStatus = SMAppService.mainApp.status
    @State private var errorMessage: String?
    private let sync = SyncStatus.shared
    private let recorder = WindowRecorder.shared
    @State private var isAccessibilityAllowed = AccessibilityReader.isAllowed

    var body: some View {
        Form {
            Section {
                KeyboardShortcuts.Recorder("New Remark", name: .newRemark)
            } footer: {
                Text("Captures the window in front. Works in every app, without the Accessibility permission.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Open Retouche at login", isOn: Binding(
                    get: { loginItemStatus == .enabled || loginItemStatus == .requiresApproval },
                    // A closure, not `set: setOpenAtLogin`: that method reference crashes the Swift 6.3 compiler.
                    set: { setOpenAtLogin($0) }
                ))
                if loginItemStatus == .requiresApproval {
                    HStack {
                        Text("Allow Retouche in Login Items to finish.")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Open Login Items") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.callout)
                }
            }

            Section {
                Toggle("Sync with iCloud", isOn: Binding(
                    get: { sync.isEnabled },
                    set: { enabled in
                        sync.isEnabled = enabled
                        Task { await SyncController.shared.setEnabled(enabled) }
                    }
                ))
                .disabled(!sync.isAvailable)
                if let problem = sync.problem {
                    Label(problem, systemImage: "exclamationmark.icloud")
                        .foregroundStyle(.red)
                        .font(.callout)
                }
            } footer: {
                Text(syncFooter)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Keep the last \(Int(WindowRecorder.seconds)) seconds", isOn: Binding(
                    get: { recorder.isEnabled },
                    set: { recorder.setEnabled($0) }
                ))
                if recorder.isEnabled {
                    LabeledContent("Name what I click and press") {
                        if isAccessibilityAllowed {
                            Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Button("Allow Accessibility…") { AccessibilityReader.openSystemSettings() }
                        }
                    }
                }
                if let problem = recorder.problem {
                    Text(problem).foregroundStyle(.red).font(.callout)
                }
            } footer: {
                Text("Records the window in front, so a remark can show what led to it, with the steps. It stays in memory, and is forgotten when you change windows, unless you save it with a remark. macOS shows that the screen is being recorded. Password managers are never recorded, nor what you type.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Screen Recording") {
                    if ScreenRecordingPermission.isGranted {
                        Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Open System Settings") { ScreenRecordingPermission.openSystemSettings() }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { loginItemStatus = SMAppService.mainApp.status }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isAccessibilityAllowed = AccessibilityReader.isAllowed
        }
    }

    private var syncFooter: String {
        if !sync.isAvailable {
            return "This build is not signed for iCloud."
        }
        if sync.isEnabled, let lastSync = sync.lastSync {
            return "Last synced \(lastSync.formatted(.relative(presentation: .named)))."
        }
        return "The remarks, their captures and their history, on every Mac signed in to your iCloud account. Each Mac keeps its own repository folders. Retouche must be open to sync."
    }

    private func setOpenAtLogin(_ enabled: Bool) {
        errorMessage = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        loginItemStatus = SMAppService.mainApp.status
    }
}
