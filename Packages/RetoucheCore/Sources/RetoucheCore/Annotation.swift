import Foundation

/// A point in some drawing space: image pixels, or the points of a view showing the image.
public struct Point2D: Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    func distance(to other: Point2D) -> Double {
        hypot(other.x - x, other.y - y)
    }
}

/// A rectangle in some drawing space, from its top-left corner.
public struct Rect2D: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var center: Point2D { Point2D(x: x + width / 2, y: y + height / 2) }

    func contains(_ point: Point2D) -> Bool {
        point.x >= x && point.x <= maxX && point.y >= y && point.y <= maxY
    }
}

/// A shape laid out in a drawing space, with the badge that carries its number.
///
/// The app draws it on screen and the renderer draws it on the images, so both look the same.
public struct ShapeLayout: Hashable, Sendable {
    public enum Figure: Hashable, Sendable {
        case rect(Rect2D)
        /// The line, then the two ends of the arrowhead's wings.
        case arrow(from: Point2D, to: Point2D, wings: [Point2D])
        /// The ring around the spot, and the stem from the badge to the ring.
        case pin(center: Point2D, ringRadius: Double, stemFrom: Point2D)
        case window
    }

    public var figure: Figure
    public var badgeCenter: Point2D
    public var badgeRadius: Double
    public var lineWidth: Double
}

/// The sizes of the annotations, in points of the capture: the renderer multiplies them by the
/// capture's scale, the editor draws them at a constant size on screen.
public enum AnnotationStyle {
    public static let lineWidth = 3.0
    public static let badgeRadius = 11.0
    public static let badgeFontSize = 13.0
    public static let arrowHeadLength = 16.0
    public static let pinRingRadius = 7.0
    /// Opacity of the other remarks' shapes on a remark's focus image.
    public static let fadedOpacity = 0.3
    /// The accent color, as sRGB components.
    public static let color = (red: 1.0, green: 0.23, blue: 0.19)
}

extension Shape {
    /// The shape in a space of `width` × `height` units, where one point of the style is `unit` units.
    public func layout(width: Double, height: Double, unit: Double = 1) -> ShapeLayout {
        let badgeRadius = AnnotationStyle.badgeRadius * unit
        let lineWidth = AnnotationStyle.lineWidth * unit
        func clampBadge(_ point: Point2D) -> Point2D {
            Point2D(
                x: min(max(point.x, badgeRadius), max(badgeRadius, width - badgeRadius)),
                y: min(max(point.y, badgeRadius), max(badgeRadius, height - badgeRadius))
            )
        }

        switch self {
        case let .rect(x, y, rectWidth, rectHeight):
            let rect = Rect2D(x: x * width, y: y * height, width: rectWidth * width, height: rectHeight * height)
            return ShapeLayout(
                figure: .rect(rect),
                badgeCenter: clampBadge(Point2D(x: rect.x, y: rect.y)),
                badgeRadius: badgeRadius,
                lineWidth: lineWidth
            )

        case let .arrow(fromX, fromY, toX, toY):
            let from = Point2D(x: fromX * width, y: fromY * height)
            let to = Point2D(x: toX * width, y: toY * height)
            let length = max(from.distance(to: to), 0.0001)
            let direction = Point2D(x: (to.x - from.x) / length, y: (to.y - from.y) / length)
            let head = min(AnnotationStyle.arrowHeadLength * unit, length * 0.6)
            let wings = [0.45, -0.45].map { angle in
                // The direction turned back by 180° ± 26°.
                let cosine = cos(.pi + angle), sine = sin(.pi + angle)
                return Point2D(
                    x: to.x + head * (direction.x * cosine - direction.y * sine),
                    y: to.y + head * (direction.x * sine + direction.y * cosine)
                )
            }
            let badge = Point2D(
                x: from.x - direction.x * (badgeRadius + lineWidth),
                y: from.y - direction.y * (badgeRadius + lineWidth)
            )
            return ShapeLayout(
                figure: .arrow(from: from, to: to, wings: wings),
                badgeCenter: clampBadge(badge),
                badgeRadius: badgeRadius,
                lineWidth: lineWidth
            )

        case let .pin(x, y):
            let center = Point2D(x: x * width, y: y * height)
            let ring = AnnotationStyle.pinRingRadius * unit
            let offset = ring + badgeRadius + 6 * unit
            // Above the spot, or below it when there is no room above.
            let above = center.y - offset >= badgeRadius
            let badge = clampBadge(Point2D(x: center.x, y: center.y + (above ? -offset : offset)))
            return ShapeLayout(
                figure: .pin(
                    center: center,
                    ringRadius: ring,
                    stemFrom: Point2D(x: badge.x, y: badge.y + (above ? badgeRadius : -badgeRadius))
                ),
                badgeCenter: badge,
                badgeRadius: badgeRadius,
                lineWidth: lineWidth
            )

        case .window:
            return ShapeLayout(
                figure: .window,
                badgeCenter: clampBadge(Point2D(x: badgeRadius * 2, y: badgeRadius * 2)),
                badgeRadius: badgeRadius,
                lineWidth: lineWidth
            )
        }
    }

    /// The shape moved by `dx`, `dy` (normalized), kept whole inside the capture.
    public func moved(dx: Double, dy: Double) -> Shape {
        func shift(_ low: Double, _ high: Double, by delta: Double) -> Double {
            // The delta that keeps [low, high] inside [0, 1].
            min(max(delta, -low), 1 - high)
        }
        switch self {
        case let .rect(x, y, width, height):
            let mx = shift(x, x + width, by: dx), my = shift(y, y + height, by: dy)
            return .rect(x: x + mx, y: y + my, width: width, height: height)
        case let .arrow(fromX, fromY, toX, toY):
            let mx = shift(min(fromX, toX), max(fromX, toX), by: dx)
            let my = shift(min(fromY, toY), max(fromY, toY), by: dy)
            return .arrow(fromX: fromX + mx, fromY: fromY + my, toX: toX + mx, toY: toY + my)
        case let .pin(x, y):
            return .pin(x: x + shift(x, x, by: dx), y: y + shift(y, y, by: dy))
        case .window:
            return self
        }
    }

    /// The area of the capture to show close up, in pixels of an image of `pixelWidth` × `pixelHeight`
    /// taken at `scale` pixels per point. `nil` for a remark on the whole window.
    ///
    /// A rectangle with a margin around it; the spot an arrow or a pin points at, with what surrounds it.
    /// At least 360 × 240 points when the capture is that large, and never outside it.
    public func cropRect(pixelWidth: Int, pixelHeight: Int, scale: Double) -> Rect2D? {
        let width = Double(pixelWidth), height = Double(pixelHeight)
        var area: Rect2D
        switch layout(width: width, height: height, unit: scale).figure {
        case let .rect(rect):
            let margin = 40 * scale
            area = Rect2D(x: rect.x - margin, y: rect.y - margin,
                          width: rect.width + 2 * margin, height: rect.height + 2 * margin)
        case let .arrow(_, to, _):
            area = Rect2D(x: to.x, y: to.y, width: 0, height: 0)
        case let .pin(center, _, _):
            area = Rect2D(x: center.x, y: center.y, width: 0, height: 0)
        case .window:
            return nil
        }

        // Grow to the minimum size around the same center, then slide inside the capture.
        let center = area.center
        area.width = min(max(area.width, 360 * scale), width)
        area.height = min(max(area.height, 240 * scale), height)
        area.x = min(max(center.x - area.width / 2, 0), width - area.width)
        area.y = min(max(center.y - area.height / 2, 0), height - area.height)
        return Rect2D(
            x: area.x.rounded(.down), y: area.y.rounded(.down),
            width: area.width.rounded(.down), height: area.height.rounded(.down)
        )
    }
}

extension ShapeLayout {
    /// How far `point` is from what the user sees of the shape: its line, its badge, its ring.
    /// Zero inside the badge.
    public func distance(to point: Point2D) -> Double {
        let badge = max(0, point.distance(to: badgeCenter) - badgeRadius)
        let figureDistance: Double
        switch figure {
        case let .rect(rect):
            let edges = [
                (Point2D(x: rect.x, y: rect.y), Point2D(x: rect.maxX, y: rect.y)),
                (Point2D(x: rect.maxX, y: rect.y), Point2D(x: rect.maxX, y: rect.maxY)),
                (Point2D(x: rect.maxX, y: rect.maxY), Point2D(x: rect.x, y: rect.maxY)),
                (Point2D(x: rect.x, y: rect.maxY), Point2D(x: rect.x, y: rect.y)),
            ]
            figureDistance = edges.map { Self.distance(from: point, toSegment: $0.0, $0.1) }.min() ?? .infinity
        case let .arrow(from, to, _):
            figureDistance = Self.distance(from: point, toSegment: from, to)
        case let .pin(center, ringRadius, stemFrom):
            figureDistance = min(
                max(0, point.distance(to: center) - ringRadius),
                Self.distance(from: point, toSegment: stemFrom, center)
            )
        case .window:
            figureDistance = .infinity
        }
        return min(badge, figureDistance)
    }

    static func distance(from point: Point2D, toSegment a: Point2D, _ b: Point2D) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return point.distance(to: a) }
        let t = min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / lengthSquared, 0), 1)
        return point.distance(to: Point2D(x: a.x + t * dx, y: a.y + t * dy))
    }
}
