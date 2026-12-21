import AppKit
import ImageIO
import RetoucheCore

/// A remark from an image file rather than a window: a screenshot taken on a Mac without
/// Retouche (⇧⌘4, then Space, then a click on the window), brought over on a USB key.
enum ImageImport {
    enum Failure: LocalizedError {
        case unreadable(String)

        var errorDescription: String? {
            switch self {
            case let .unreadable(name): "“\(name)” is not an image Retouche can read."
            }
        }
    }

    static func pending(from url: URL) throws -> PendingCapture {
        guard let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw Failure.unreadable(url.lastPathComponent) }
        let scale = scale(of: data, source: source)
        // The capture keeps a PNG: one already is stays as it is, density included.
        let png = PNGInfo(data: data) != nil ? data : try AnnotationRenderer.pngData(image, scale: scale)
        return PendingCapture(
            id: UUID().uuidString.lowercased(),
            image: image,
            pngData: png,
            context: CaptureContext(),
            pointSize: CGSize(width: Double(image.width) / scale, height: Double(image.height) / scale),
            scale: scale,
            sourcePID: nil,
            startedAt: .now
        )
    }

    /// Pixels per point: 2 for a screenshot of a Retina screen, from the density the file records.
    private static func scale(of data: Data, source: CGImageSource) -> Double {
        if let scale = PNGInfo(data: data)?.scale, scale > 0 { return scale }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        if let dpi = properties?[kCGImagePropertyDPIWidth] as? Double, dpi >= 72 {
            return (dpi / 72).rounded()
        }
        return 1
    }
}
