import CoreGraphics
import Foundation
import ScreenCaptureKit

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

    var errorDescription: String? {
        switch self {
        case .windowGone: "The window closed before Retouche could capture it."
        }
    }
}

enum ScreenCapturer {
    /// The window alone, without its shadow or the cursor, at the full resolution of its display.
    /// `onScreenOnly`: false to reach a window of another Space.
    static func capture(windowID: CGWindowID, onScreenOnly: Bool = true) async throws -> WindowShot {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenOnly)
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
}
