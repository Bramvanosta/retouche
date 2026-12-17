import KeyboardShortcuts
import ServiceManagement
import SwiftUI

/// The settings window: the shortcut, the login item, the projects.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            ProjectsSettingsView()
                .tabItem { Label("Projects", systemImage: "folder") }
        }
        .frame(width: 640, height: 460)
    }
}

struct GeneralSettingsView: View {
    @State private var loginItemStatus = SMAppService.mainApp.status
    @State private var errorMessage: String?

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
