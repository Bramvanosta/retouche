import Foundation

/// Where the images of a capture live, relative to the data folder.
///
/// The app writes them when it saves a capture; the MCP server only reads them.
public enum CaptureFiles {
    /// `captures/<id>`
    public static func folder(captureId: String) -> String {
        "captures/\(captureId)"
    }

    /// `captures/<id>/original.png`: the whole window, at full resolution.
    public static func original(captureId: String) -> String {
        "\(folder(captureId: captureId))/original.png"
    }

    /// `captures/<id>/focus-<n>.png`: the whole capture, remark `n` highlighted, the other shapes faded.
    public static func focus(captureId: String, number: Int) -> String {
        "\(folder(captureId: captureId))/focus-\(number).png"
    }

    /// `captures/<id>/attachment.png`: a capture attached to a remark, with what the user drew on it.
    public static func attachment(captureId: String) -> String {
        "\(folder(captureId: captureId))/attachment.png"
    }

    /// `captures/<id>/clip.mp4`: the window during the seconds before the capture.
    public static func clip(captureId: String) -> String {
        "\(folder(captureId: captureId))/clip.mp4"
    }

    /// `captures/<id>/storyboard.png`: the clip in a few images, for Claude.
    public static func storyboard(captureId: String) -> String {
        "\(folder(captureId: captureId))/storyboard.png"
    }

    /// `captures/<id>/crop-<n>.png`: the area remark `n` points at, at full resolution.
    public static func crop(captureId: String, number: Int) -> String {
        "\(folder(captureId: captureId))/crop-\(number).png"
    }
}

/// A shape in pixels of the captured image, as Claude needs it to find the spot on the image.
public enum PixelShape: Hashable, Sendable {
    case rect(x: Int, y: Int, width: Int, height: Int)
    case arrow(fromX: Int, fromY: Int, toX: Int, toY: Int)
    case pin(x: Int, y: Int)
    case window(width: Int, height: Int)
}

extension Shape {
    /// The shape on an image of this size, in pixels.
    public func pixels(width: Int, height: Int) -> PixelShape {
        let w = Double(width), h = Double(height)
        func px(_ value: Double, _ size: Double) -> Int { Int((value * size).rounded()) }
        switch self {
        case let .rect(x, y, rectWidth, rectHeight):
            return .rect(x: px(x, w), y: px(y, h), width: px(rectWidth, w), height: px(rectHeight, h))
        case let .arrow(fromX, fromY, toX, toY):
            return .arrow(fromX: px(fromX, w), fromY: px(fromY, h), toX: px(toX, w), toY: px(toY, h))
        case let .pin(x, y):
            return .pin(x: px(x, w), y: px(y, h))
        case .window:
            return .window(width: width, height: height)
        }
    }
}

extension Capture {
    /// Width of the captured image, in pixels.
    public var pixelWidth: Int { Int((windowWidth * scale).rounded()) }

    /// Height of the captured image, in pixels.
    public var pixelHeight: Int { Int((windowHeight * scale).rounded()) }
}

/// The size and density of a PNG image, read from its header.
public struct PNGInfo: Hashable, Sendable {
    public var width: Int
    public var height: Int
    /// Pixels per point, from the image's density (`pHYs`): 2 for a Retina screenshot,
    /// `nil` when the file does not say.
    public var scale: Double?

    private static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    public init(width: Int, height: Int, scale: Double?) {
        self.width = width
        self.height = height
        self.scale = scale
    }

    /// Reads a PNG file's header. Returns `nil` when the data is not a PNG image.
    public init?(data: Data) {
        let bytes = [UInt8](data.prefix(4096))
        guard bytes.count >= 24, Array(bytes[0..<8]) == Self.signature,
              Self.string(bytes, at: 12) == "IHDR" else { return nil }
        width = Int(Self.uint32(bytes, at: 16))
        height = Int(Self.uint32(bytes, at: 20))
        guard width > 0, height > 0 else { return nil }
        scale = nil

        // Chunks: length (4), type (4), data (length), CRC (4). pHYs comes before the image data.
        var offset = 8
        while offset + 8 <= bytes.count {
            let length = Int(Self.uint32(bytes, at: offset))
            let type = Self.string(bytes, at: offset + 4)
            if type == "IDAT" || type == "IEND" { break }
            if type == "pHYs", length == 9, offset + 17 <= bytes.count {
                let perMeterX = Double(Self.uint32(bytes, at: offset + 8))
                let unitIsMeter = bytes[offset + 16] == 1
                if unitIsMeter, perMeterX > 0 {
                    // 72 dots per inch is one pixel per point.
                    let dpi = perMeterX * 0.0254
                    let value = (dpi / 72 * 4).rounded() / 4
                    scale = value >= 1 ? value : nil
                }
                break
            }
            offset += 12 + length
        }
    }

    private static func uint32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private static func string(_ bytes: [UInt8], at offset: Int) -> String? {
        guard offset + 4 <= bytes.count else { return nil }
        return String(bytes: bytes[offset..<offset + 4], encoding: .ascii)
    }
}
