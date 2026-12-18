#if canImport(CoreGraphics) && canImport(CoreText) && canImport(ImageIO)
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws the remarks on a capture, for the images the MCP server sends to Claude:
/// `focus-<n>.png`, the whole capture with remark `n` highlighted and the others faded,
/// and `crop-<n>.png`, the area remark `n` points at, at full resolution.
public enum AnnotationRenderer {
    public enum RenderError: Error, CustomStringConvertible {
        case drawingFailed
        case encodingFailed

        public var description: String {
            switch self {
            case .drawingFailed: "The annotated image could not be drawn."
            case .encodingFailed: "The image could not be saved as PNG."
            }
        }
    }

    /// The focus and close-up images of every remark that has a shape, by path relative to the data folder.
    /// A remark on the whole window has none: the server sends the original capture.
    public static func remarkImages(
        captureId: String,
        image: CGImage,
        shapes: [Shape],
        scale: Double
    ) throws -> [String: Data] {
        var files: [String: Data] = [:]
        for (index, shape) in shapes.enumerated() where shape != .window {
            let number = index + 1
            let focus = try render(image, shapes: shapes, highlighted: index, scale: scale)
            files[CaptureFiles.focus(captureId: captureId, number: number)] = try pngData(focus, scale: scale)
            if let rect = shape.cropRect(pixelWidth: image.width, pixelHeight: image.height, scale: scale),
               let crop = focus.cropping(to: CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height)) {
                files[CaptureFiles.crop(captureId: captureId, number: number)] = try pngData(crop, scale: scale)
            }
        }
        return files
    }

    /// The capture with its shapes drawn. With `highlighted`, the other shapes are faded.
    public static func render(_ image: CGImage, shapes: [Shape], highlighted: Int? = nil, scale: Double) throws -> CGImage {
        let width = image.width, height = image.height
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw RenderError.drawingFailed }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        // From here on, y goes down, as in the shapes.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)

        // The highlighted shape last, above the others.
        let order = shapes.indices.filter { $0 != highlighted } + (highlighted.map { [$0] } ?? [])
        for index in order {
            context.saveGState()
            if let highlighted, highlighted != index {
                context.setAlpha(AnnotationStyle.fadedOpacity)
            }
            draw(
                shapes[index].layout(width: Double(width), height: Double(height), unit: scale),
                number: index + 1, unit: scale, in: context
            )
            context.restoreGState()
        }
        guard let result = context.makeImage() else { throw RenderError.drawingFailed }
        return result
    }

    /// PNG data, with the density that tells the scale (144 dpi for a Retina capture).
    public static func pngData(_ image: CGImage, scale: Double) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw RenderError.encodingFailed
        }
        let dpi = 72 * scale
        let properties = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { throw RenderError.encodingFailed }
        return data as Data
    }

    // MARK: - Drawing

    static let accent = CGColor(
        srgbRed: AnnotationStyle.color.red, green: AnnotationStyle.color.green,
        blue: AnnotationStyle.color.blue, alpha: 1
    )
    static let halo = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85)

    static func draw(_ layout: ShapeLayout, number: Int, unit: Double, in context: CGContext) {
        let path = CGMutablePath()
        switch layout.figure {
        case let .rect(rect):
            path.addRect(CGRect(x: rect.x, y: rect.y, width: rect.width, height: rect.height))
        case let .arrow(from, to, wings):
            path.move(to: CGPoint(x: from.x, y: from.y))
            path.addLine(to: CGPoint(x: to.x, y: to.y))
            for wing in wings {
                path.move(to: CGPoint(x: to.x, y: to.y))
                path.addLine(to: CGPoint(x: wing.x, y: wing.y))
            }
        case let .pin(center, ringRadius, stemFrom):
            path.addEllipse(in: CGRect(
                x: center.x - ringRadius, y: center.y - ringRadius, width: ringRadius * 2, height: ringRadius * 2
            ))
            path.move(to: CGPoint(x: stemFrom.x, y: stemFrom.y))
            // The stem stops at the ring, so the spot itself stays visible.
            let dx = center.x - stemFrom.x, dy = center.y - stemFrom.y
            let length = max(hypot(dx, dy), 0.0001)
            let stop = max(length - ringRadius, 0) / length
            path.addLine(to: CGPoint(x: stemFrom.x + dx * stop, y: stemFrom.y + dy * stop))
        case .window:
            break
        }

        context.setLineCap(.round)
        context.setLineJoin(.round)
        // A light halo under the line keeps it visible on any background.
        context.addPath(path)
        context.setStrokeColor(halo)
        context.setLineWidth(layout.lineWidth + 2 * unit)
        context.strokePath()
        context.addPath(path)
        context.setStrokeColor(accent)
        context.setLineWidth(layout.lineWidth)
        context.strokePath()

        drawBadge(number, at: layout.badgeCenter, radius: layout.badgeRadius, unit: unit, in: context)
    }

    static func drawBadge(_ number: Int, at center: Point2D, radius: Double, unit: Double, in context: CGContext) {
        let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
        context.setFillColor(accent)
        context.fillEllipse(in: circle)
        context.setStrokeColor(halo)
        context.setLineWidth(1.5 * unit)
        context.strokeEllipse(in: circle)

        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, AnnotationStyle.badgeFontSize * unit, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, AnnotationStyle.badgeFontSize * unit, nil)
        let attributes = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
        ] as CFDictionary
        guard let text = CFAttributedStringCreate(nil, "\(number)" as CFString, attributes) else { return }
        let line = CTLineCreateWithAttributedString(text)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        context.saveGState()
        // Text is drawn with y going up: flip it back around the badge.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(
            x: center.x - bounds.midX,
            y: center.y + bounds.midY
        )
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
#endif
