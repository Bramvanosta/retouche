import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

/// One window, captured with ScreenCaptureKit.
struct WindowShot: @unchecked Sendable {
    var image: CGImage
    /// The window's size, in points.
    var pointSize: CGSize
    /// Pixels per point of the display the window is on: 2 on a Retina display.
    var scale: Double
    var title: String?
}

enum CaptureError: Error, LocalizedError {
    case windowGone
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .windowGone: "The window closed before Retouche could capture it."
        case .encodingFailed: "Retouche could not save the capture as a PNG image."
        }
    }
}

enum ScreenCapturer {
    /// The window alone, without its shadow or the cursor, at the full resolution of its display.
    static func capture(windowID: CGWindowID) async throws -> WindowShot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == windowID }) else {
            throw CaptureError.windowGone
        }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let scale = Double(filter.pointPixelScale)
        let size = filter.contentRect.size

        let configuration = SCStreamConfiguration()
        configuration.width = Int((size.width * scale).rounded())
        configuration.height = Int((size.height * scale).rounded())
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        configuration.captureResolution = .best

        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        return WindowShot(image: image, pointSize: size, scale: scale, title: window.title)
    }

    /// A PNG file whose density says how many pixels make a point, as macOS screenshots do,
    /// so `PNGInfo` and image viewers read the right scale.
    static func pngData(_ image: CGImage, scale: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw CaptureError.encodingFailed
        }
        let dpi = 72 * scale
        let properties = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw CaptureError.encodingFailed }
        return data as Data
    }
}
