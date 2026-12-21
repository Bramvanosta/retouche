import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Hides areas of a capture before it is saved: personal data, a customer's name, a key.
///
/// A blur, or a mosaic of the pixels underneath, can sometimes be undone. This mosaic is not made
/// from them: its pattern depends on the area only, and all it keeps is the area's average color.
public enum Redaction {
    /// The side of a cell, in points of the capture.
    static let cellSize = 8.0

    public struct Cell: Hashable, Sendable {
        public var rect: Rect2D
        /// From -1, darker, to 1, lighter.
        public var shade: Double
    }

    /// The mosaic that covers a rectangle, in a drawing space `width` × `height`.
    /// `unit`: the size of a point of the capture in that space. No cell for another shape.
    public static func cells(for area: Shape, width: Double, height: Double, unit: Double) -> [Cell] {
        guard let rect = bounds(of: area, width: width, height: height), unit > 0 else { return [] }
        let columns = max(1, Int((rect.width / (cellSize * unit)).rounded()))
        let rows = max(1, Int((rect.height / (cellSize * unit)).rounded()))
        let w = rect.width / Double(columns), h = rect.height / Double(rows)
        return (0..<rows).flatMap { row in
            (0..<columns).map { column in
                let hash = (column &* 73_856_093) ^ (row &* 19_349_663) ^ (column &* row &* 83_492_791)
                return Cell(
                    rect: Rect2D(x: rect.x + Double(column) * w, y: rect.y + Double(row) * h, width: w, height: h),
                    shade: Double(abs(hash >> 3) % 9) / 4 - 1
                )
            }
        }
    }

    /// The area in a drawing space, grown to whole units so no edge shows through.
    static func bounds(of area: Shape, width: Double, height: Double) -> Rect2D? {
        guard case let .rect(x, y, w, h) = area else { return nil }
        let left = max(0, (x * width).rounded(.down)), top = max(0, (y * height).rounded(.down))
        let right = min(width, ((x + w) * width).rounded(.up)), bottom = min(height, ((y + h) * height).rounded(.up))
        guard right > left, bottom > top else { return nil }
        return Rect2D(x: left, y: top, width: right - left, height: bottom - top)
    }

    #if canImport(CoreGraphics)
    /// The capture with these areas hidden, for good.
    public static func apply(_ areas: [Shape], to image: CGImage, scale: Double) throws -> CGImage {
        guard !areas.isEmpty else { return image }
        let width = Double(image.width), height = Double(image.height)
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw AnnotationRenderer.RenderError.drawingFailed }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: 0, y: height)
        context.scaleBy(x: 1, y: -1)
        // Cells replace the pixels, edges included: nothing is blended with what was there.
        context.setShouldAntialias(false)
        context.setBlendMode(.copy)
        for area in areas {
            guard let bounds = bounds(of: area, width: width, height: height) else { continue }
            let average = averageColor(of: area, in: image)
            context.setFillColor(color(average, shade: 0))
            context.fill(CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height))
            for cell in cells(for: area, width: width, height: height, unit: scale) {
                context.setFillColor(color(average, shade: cell.shade))
                context.fill(CGRect(x: cell.rect.x, y: cell.rect.y, width: cell.rect.width, height: cell.rect.height))
            }
        }
        guard let result = context.makeImage() else { throw AnnotationRenderer.RenderError.drawingFailed }
        return result
    }

    /// The average color of an area, in sRGB between 0 and 1: gray when it cannot be read.
    public static func averageColor(of area: Shape, in image: CGImage) -> (red: Double, green: Double, blue: Double) {
        let gray = (red: 0.5, green: 0.5, blue: 0.5)
        guard let bounds = bounds(of: area, width: Double(image.width), height: Double(image.height)),
              let part = image.cropping(to: CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height))
        else { return gray }
        // Small enough to add up at each move of the mouse, large enough for a fair average.
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(part, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return gray }
        func mean(_ channel: Int) -> Double {
            let sum = stride(from: channel, to: pixels.count, by: 4).reduce(0) { $0 + Int(pixels[$1]) }
            return Double(sum) / Double(side * side * 255)
        }
        return (mean(0), mean(1), mean(2))
    }

    /// A cell's color: the average, a little darker or lighter.
    public static func color(_ average: (red: Double, green: Double, blue: Double), shade: Double) -> CGColor {
        func shaded(_ value: Double) -> Double { min(max(value + shade * 0.09, 0), 1) }
        return CGColor(srgbRed: shaded(average.red), green: shaded(average.green), blue: shaded(average.blue), alpha: 1)
    }
    #endif
}
