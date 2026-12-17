import Foundation

/// The shape that places a remark on its capture.
///
/// Coordinates are normalized between 0 and 1 relative to the capture:
/// (0, 0) is the top-left corner, (1, 1) the bottom-right corner.
public enum Shape: Hashable, Sendable {
    /// An area. The remark targets the whole rectangle.
    case rect(x: Double, y: Double, width: Double, height: Double)
    /// An arrow. The remark targets its tip (`toX`, `toY`).
    case arrow(fromX: Double, fromY: Double, toX: Double, toY: Double)
    /// A marker dropped with one click. The remark targets this point.
    case pin(x: Double, y: Double)
    /// No shape: the remark targets the whole window.
    case window

    /// The type name, as stored and sent to Claude.
    public var typeName: String {
        switch self {
        case .rect: "rect"
        case .arrow: "arrow"
        case .pin: "pin"
        case .window: "window"
        }
    }

    /// True when every coordinate lies within the capture and a rectangle has an area.
    public var isValid: Bool {
        let unit = 0.0...1.0
        switch self {
        case let .rect(x, y, width, height):
            return unit.contains(x) && unit.contains(y)
                && width > 0 && height > 0
                && x + width <= 1 + Self.tolerance && y + height <= 1 + Self.tolerance
        case let .arrow(fromX, fromY, toX, toY):
            return [fromX, fromY, toX, toY].allSatisfy(unit.contains)
                && (fromX != toX || fromY != toY)
        case let .pin(x, y):
            return unit.contains(x) && unit.contains(y)
        case .window:
            return true
        }
    }

    /// Rounding margin allowed on the right and bottom edges.
    static let tolerance = 1e-9
}

extension Shape: Codable {
    private enum CodingKeys: String, CodingKey {
        case type, x, y, w, h, x1, y1, x2, y2
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "rect":
            self = .rect(
                x: try container.decode(Double.self, forKey: .x),
                y: try container.decode(Double.self, forKey: .y),
                width: try container.decode(Double.self, forKey: .w),
                height: try container.decode(Double.self, forKey: .h)
            )
        case "arrow":
            self = .arrow(
                fromX: try container.decode(Double.self, forKey: .x1),
                fromY: try container.decode(Double.self, forKey: .y1),
                toX: try container.decode(Double.self, forKey: .x2),
                toY: try container.decode(Double.self, forKey: .y2)
            )
        case "pin":
            self = .pin(
                x: try container.decode(Double.self, forKey: .x),
                y: try container.decode(Double.self, forKey: .y)
            )
        case "window":
            self = .window
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type, in: container, debugDescription: "Unknown shape type: \(type)"
            )
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(typeName, forKey: .type)
        switch self {
        case let .rect(x, y, width, height):
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
            try container.encode(width, forKey: .w)
            try container.encode(height, forKey: .h)
        case let .arrow(fromX, fromY, toX, toY):
            try container.encode(fromX, forKey: .x1)
            try container.encode(fromY, forKey: .y1)
            try container.encode(toX, forKey: .x2)
            try container.encode(toY, forKey: .y2)
        case let .pin(x, y):
            try container.encode(x, forKey: .x)
            try container.encode(y, forKey: .y)
        case .window:
            break
        }
    }
}
