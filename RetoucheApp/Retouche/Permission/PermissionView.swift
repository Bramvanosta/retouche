import SwiftUI

/// Shown at first launch, and when the shortcut is pressed without the permission:
/// what the permission is for, how to grant it, and whether it is granted.
struct PermissionView: View {
    var onDone: () -> Void

    @State private var isGranted = ScreenRecordingPermission.isGranted
    @State private var askedOnce = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.dashed.badge.record")
                    .font(.system(size: 32))
                    .foregroundStyle(.tint)
                Text("Allow Retouche to capture windows")
                    .font(.title2.bold())
            }

            Text("When you press the shortcut, Retouche captures the window in front, so you can file a remark on it. macOS asks for the Screen Recording permission for that.")
                .fixedSize(horizontal: false, vertical: true)

            Text("Retouche only captures the window in front, when you press the shortcut. It never records video, and the images stay on this Mac, in the data folder.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Click Open System Settings.", systemImage: "1.circle")
                    Label("Turn on Retouche in Screen & System Audio Recording.", systemImage: "2.circle")
                    Label("Come back here. If macOS asks, quit and reopen Retouche.", systemImage: "3.circle")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            HStack {
                if isGranted {
                    Label("Access granted", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                } else {
                    Label("Waiting for access…", systemImage: "hourglass")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isGranted {
                    Button("Done", action: onDone)
                        .keyboardShortcut(.defaultAction)
                } else {
                    if askedOnce {
                        Button("Quit & Reopen") { ScreenRecordingPermission.relaunch() }
                    }
                    Button("Open System Settings") {
                        askedOnce = true
                        ScreenRecordingPermission.openSystemSettings()
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 480)
        .task {
            while !Task.isCancelled {
                isGranted = ScreenRecordingPermission.isGranted
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}
