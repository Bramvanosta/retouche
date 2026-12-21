import AVFoundation
import CoreImage
import CoreMediaIO
import Foundation
import RetoucheCore

/// A phone or a tablet connected by cable.
struct ConnectedDevice: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case iOS
        case android
    }

    var id: String
    var name: String
    var kind: Kind
}

enum DeviceError: Error, LocalizedError {
    case cameraDenied
    case gone
    case noImage
    case adb(String)

    var errorDescription: String? {
        switch self {
        case .cameraDenied:
            "macOS counts the screen of an iPhone as a camera: allow Retouche under Privacy & Security, Camera, in System Settings."
        case .gone: "The device is not connected any more."
        case .noImage: "The device sent no image. Unlock it, and trust this Mac if it asks."
        case let .adb(message): "adb could not capture the screen: \(message)"
        }
    }
}

/// The screen of an iPhone or an iPad, over its cable, as QuickTime Player shows it. It works where
/// iPhone Mirroring does not, and with apps under development.
enum IOSDevices {
    /// macOS lists the screens of devices only to the apps that ask for them.
    static func enable() {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyAllowScreenCaptureDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
        )
        var allow: UInt32 = 1
        CMIOObjectSetPropertyData(
            CMIOObjectID(kCMIOObjectSystemObject), &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &allow
        )
    }

    static func connected() -> [ConnectedDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.external], mediaType: .muxed, position: .unspecified)
            .devices.map { ConnectedDevice(id: $0.uniqueID, name: $0.localizedName, kind: .iOS) }
    }

    static func capture(_ device: ConnectedDevice) async throws -> PendingCapture {
        guard await AVCaptureDevice.requestAccess(for: .video) else { throw DeviceError.cameraDenied }
        guard let source = AVCaptureDevice(uniqueID: device.id) else { throw DeviceError.gone }
        let grabber = try FrameGrabber(source)
        guard let image = await grabber.image(timeout: 8) else { throw DeviceError.noImage }
        let scale = DeviceScreen.iOSScale(width: image.width, height: image.height)
        let isPad = min(image.width, image.height) >= 1400
        return try pending(
            image, scale: scale,
            // Not the device's name, which often holds its owner's.
            context: CaptureContext(appName: isPad ? "iPad" : "iPhone", bundleId: isPad ? "device.ipad" : "device.iphone")
        )
    }

    /// Takes the first real image of a device: the stream starts with black ones.
    private final class FrameGrabber: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
        private let session = AVCaptureSession()
        private let queue = DispatchQueue(label: "Retouche.DeviceCapture")
        private let context = CIContext()
        private var finish: ((CGImage?) -> Void)?

        init(_ device: AVCaptureDevice) throws {
            super.init()
            let input = try AVCaptureDeviceInput(device: device)
            let output = AVCaptureVideoDataOutput()
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddInput(input) else { throw DeviceError.gone }
            session.addInput(input)
            guard session.canAddOutput(output) else { throw DeviceError.noImage }
            session.addOutput(output)
        }

        func image(timeout: Double) async -> CGImage? {
            let image = await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                queue.async { [self] in
                    finish = { [weak self] image in
                        self?.finish = nil
                        continuation.resume(returning: image)
                    }
                    session.startRunning()
                }
                queue.asyncAfter(deadline: .now() + timeout) { [self] in finish?(nil) }
            }
            queue.async { [session] in session.stopRunning() }
            return image
        }

        func captureOutput(_ output: AVCaptureOutput, didOutput buffer: CMSampleBuffer, from connection: AVCaptureConnection) {
            guard let finish, let pixels = buffer.imageBuffer else { return }
            let image = CIImage(cvPixelBuffer: pixels)
            guard let frame = context.createCGImage(image, from: image.extent),
                  Storyboard.signature(of: frame).contains(where: { $0 > 8 }) else { return }
            finish(frame)
        }
    }
}

/// The screen of an Android device, through the `adb` the user has.
enum AndroidDevices {
    static let adb: URL? = [
        "\(NSHomeDirectory())/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb", "/usr/local/bin/adb",
    ].map { URL(fileURLWithPath: $0) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }

    static func connected() async -> [ConnectedDevice] {
        guard adb != nil, let output = try? await run(["devices", "-l"]) else { return [] }
        return DeviceScreen.androidDevices(String(decoding: output, as: UTF8.self))
            .map { ConnectedDevice(id: $0.serial, name: $0.model, kind: .android) }
    }

    static func capture(_ device: ConnectedDevice) async throws -> PendingCapture {
        let png = try await run(["-s", device.id, "exec-out", "screencap", "-p"])
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw DeviceError.noImage }
        let density = try? await run(["-s", device.id, "shell", "wm", "density"])
        let activities = try? await run(["-s", device.id, "shell", "dumpsys", "activity", "activities"])
        return try pending(
            image, scale: density.flatMap { DeviceScreen.androidScale(String(decoding: $0, as: UTF8.self)) } ?? 1,
            context: CaptureContext(
                appName: device.name,
                bundleId: activities.flatMap { DeviceScreen.androidApp(String(decoding: $0, as: UTF8.self)) } ?? "device.android"
            )
        )
    }

    private static func run(_ arguments: [String]) async throws -> Data {
        guard let adb else { throw DeviceError.adb("not installed") }
        return try await Task.detached(priority: .userInitiated) { try output(of: adb, arguments) }.value
    }

    /// Runs a program and waits for it: never on the main thread.
    private static func output(of program: URL, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let ended = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in ended.signal() }
        try process.run()
        // A device that does not answer must not hold the window up for good.
        let watchdog = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watchdog)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        ended.wait()
        watchdog.cancel()
        guard process.terminationStatus == 0 else { throw DeviceError.adb("exit code \(process.terminationStatus)") }
        return data
    }
}

private func pending(_ image: CGImage, scale: Double, context: CaptureContext) throws -> PendingCapture {
    PendingCapture(
        id: UUID().uuidString.lowercased(),
        image: image,
        pngData: try AnnotationRenderer.pngData(image, scale: scale),
        context: context,
        pointSize: CGSize(width: Double(image.width) / scale, height: Double(image.height) / scale),
        scale: scale, sourcePID: nil, startedAt: .now
    )
}
