import RetoucheCore
import SwiftUI

/// The devices connected by cable; a click captures one's screen and opens the editor.
struct DevicesView: View {
    let onCapture: (PendingCapture) -> Void
    @State private var devices: [ConnectedDevice] = []
    @State private var capturing: String?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                if devices.isEmpty {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Connect a device with its cable, and unlock it.").foregroundStyle(.secondary)
                    }
                }
                ForEach(devices) { device in
                    LabeledContent {
                        if capturing == device.id {
                            ProgressView().controlSize(.small)
                        } else {
                            Button("Capture") { capture(device) }.disabled(capturing != nil)
                        }
                    } label: {
                        Label(device.name, systemImage: device.kind == .iOS ? "iphone" : "candybarphone")
                    }
                }
                if let errorMessage {
                    Text(errorMessage).foregroundStyle(.red).font(.callout)
                }
            } footer: {
                Text(AndroidDevices.adb == nil
                    ? "iPhone and iPad: macOS asks for the Camera permission, which covers their screens. Android: install adb, from the Android platform tools."
                    : "iPhone and iPad: macOS asks for the Camera permission, which covers their screens. Android: turn on USB debugging on the device.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 260)
        .task {
            IOSDevices.enable()
            while !Task.isCancelled {
                devices = IOSDevices.connected() + (await AndroidDevices.connected())
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func capture(_ device: ConnectedDevice) {
        capturing = device.id
        errorMessage = nil
        Task {
            defer { capturing = nil }
            do {
                onCapture(try await device.kind == .iOS ? IOSDevices.capture(device) : AndroidDevices.capture(device))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
