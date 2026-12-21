import Foundation

/// The shape the editor draws with a drag.
public enum AnnotationTool: String, CaseIterable, Hashable, Sendable {
    case rect
    case arrow
    case pin
    /// Hides an area of the capture. It makes no remark.
    case hide
}

/// A remark being written in the editor: its shape, its note and how it is sorted. Its number is its place in the list.
public struct DraftAnnotation: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var shape: Shape
    public var note: String
    public var triage: RemarkTriage

    public init(id: UUID = UUID(), shape: Shape, note: String = "", triage: RemarkTriage = RemarkTriage()) {
        self.id = id
        self.shape = shape
        self.note = note
        self.triage = triage
    }
}

/// A handle of the selected shape, dragged to change its size or its ends.
public enum ShapeHandle: Hashable, Sendable, CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight
    case arrowStart, arrowEnd
}

/// What the mouse does on the capture in the editor, without the screen: draw a shape, select one,
/// move it, drag a handle. Points are in the space of the image as shown, `width` × `height`.
public struct AnnotationCanvas: Hashable, Sendable {
    public enum Drag: Hashable, Sendable {
        case drawing(AnnotationTool, start: Point2D, current: Point2D)
        case moving(UUID, start: Point2D, original: Shape)
        case resizing(UUID, ShapeHandle, original: Shape)
    }

    public var items: [DraftAnnotation] = []
    /// The areas to hide: selected, moved and resized as the remarks are, without a number or a note.
    public var hidden: [DraftAnnotation] = []
    public var selectedID: UUID?
    public private(set) var drag: Drag?

    /// How close to a line or a handle a click must be to catch it, in points on screen.
    public static let tolerance = 6.0
    /// The smallest rectangle side and arrow length a drag draws, in points on screen.
    public static let minimumDrag = 10.0

    public init(items: [DraftAnnotation] = []) {
        self.items = items
    }

    public var selectedIndex: Int? {
        items.firstIndex { $0.id == selectedID }
    }

    private var selectedShape: Shape? {
        (items + hidden).first { $0.id == selectedID }?.shape
    }

    /// Whether the drag in progress draws an area to hide.
    public var isHiding: Bool {
        if case .drawing(.hide, _, _) = drag { return true }
        return false
    }

    /// The shape being drawn, while the drag is long enough to make one.
    public func preview(width: Double, height: Double) -> Shape? {
        guard case let .drawing(tool, start, current) = drag else { return nil }
        return Self.shape(tool, from: start, to: current, width: width, height: height)
    }

    /// The handles of the selected shape, where they are drawn.
    public func handles(width: Double, height: Double) -> [(handle: ShapeHandle, point: Point2D)] {
        guard let shape = selectedShape else { return [] }
        switch shape {
        case let .rect(x, y, w, h):
            return [
                (.topLeft, Point2D(x: x * width, y: y * height)),
                (.topRight, Point2D(x: (x + w) * width, y: y * height)),
                (.bottomLeft, Point2D(x: x * width, y: (y + h) * height)),
                (.bottomRight, Point2D(x: (x + w) * width, y: (y + h) * height)),
            ]
        case let .arrow(fromX, fromY, toX, toY):
            return [
                (.arrowStart, Point2D(x: fromX * width, y: fromY * height)),
                (.arrowEnd, Point2D(x: toX * width, y: toY * height)),
            ]
        case .pin, .window:
            return []
        }
    }

    /// The shape under `point`, the last drawn first.
    public func hit(_ point: Point2D, width: Double, height: Double) -> UUID? {
        // Remarks are drawn above the hidden areas.
        (hidden + items).last { item in
            item.shape.layout(width: width, height: height).distance(to: point) <= Self.tolerance
        }?.id
    }

    public mutating func mouseDown(at point: Point2D, width: Double, height: Double, tool: AnnotationTool) {
        let point = Self.clamp(point, width: width, height: height)
        if let selectedID, let shape = selectedShape,
           let handle = handles(width: width, height: height)
            .first(where: { $0.point.distance(to: point) <= Self.tolerance + 2 })?.handle {
            drag = .resizing(selectedID, handle, original: shape)
        } else if let id = hit(point, width: width, height: height), let item = (items + hidden).first(where: { $0.id == id }) {
            selectedID = id
            drag = .moving(id, start: point, original: item.shape)
        } else {
            selectedID = nil
            drag = .drawing(tool, start: point, current: point)
        }
    }

    public mutating func mouseDragged(to point: Point2D, width: Double, height: Double) {
        let point = Self.clamp(point, width: width, height: height)
        switch drag {
        case let .drawing(tool, start, _):
            drag = .drawing(tool, start: start, current: point)
        case let .moving(id, start, original):
            update(id) { _ in original.moved(dx: (point.x - start.x) / width, dy: (point.y - start.y) / height) }
        case let .resizing(id, handle, original):
            update(id) { current in
                Self.resized(original, handle: handle, to: point, width: width, height: height) ?? current
            }
        case nil:
            break
        }
    }

    /// Ends the drag. Returns the ID of the remark it created, if any: the editor then puts the focus on its note.
    @discardableResult
    public mutating func mouseUp(at point: Point2D, width: Double, height: Double) -> UUID? {
        mouseDragged(to: point, width: width, height: height)
        defer { drag = nil }
        guard case let .drawing(tool, start, current) = drag,
              let shape = Self.shape(tool, from: start, to: current, width: width, height: height)
        else { return nil }
        let item = DraftAnnotation(shape: shape)
        selectedID = item.id
        if tool == .hide {
            hidden.append(item)
            return nil
        }
        items.append(item)
        return item.id
    }

    /// Removes the selected remark, the ones after it taking the numbers down by one, or hidden area.
    public mutating func removeSelected() {
        items.removeAll { $0.id == selectedID }
        hidden.removeAll { $0.id == selectedID }
        selectedID = nil
    }

    // MARK: - Internals

    private mutating func update(_ id: UUID, _ change: (Shape) -> Shape) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].shape = change(items[index].shape)
        } else if let index = hidden.firstIndex(where: { $0.id == id }) {
            hidden[index].shape = change(hidden[index].shape)
        }
    }

    static func clamp(_ point: Point2D, width: Double, height: Double) -> Point2D {
        Point2D(x: min(max(point.x, 0), width), y: min(max(point.y, 0), height))
    }

    static func shape(_ tool: AnnotationTool, from start: Point2D, to end: Point2D, width: Double, height: Double) -> Shape? {
        guard width > 0, height > 0 else { return nil }
        switch tool {
        case .rect, .hide:
            let rect = Rect2D(
                x: min(start.x, end.x), y: min(start.y, end.y),
                width: abs(end.x - start.x), height: abs(end.y - start.y)
            )
            guard rect.width >= minimumDrag, rect.height >= minimumDrag else { return nil }
            return .rect(x: rect.x / width, y: rect.y / height, width: rect.width / width, height: rect.height / height)
        case .arrow:
            guard start.distance(to: end) >= minimumDrag else { return nil }
            return .arrow(fromX: start.x / width, fromY: start.y / height, toX: end.x / width, toY: end.y / height)
        case .pin:
            // A pin goes where the mouse is released.
            return .pin(x: end.x / width, y: end.y / height)
        }
    }

    static func resized(_ shape: Shape, handle: ShapeHandle, to point: Point2D, width: Double, height: Double) -> Shape? {
        let px = point.x / width, py = point.y / height
        switch (shape, handle) {
        case let (.rect(x, y, w, h), _):
            // The opposite corner stays where it is.
            let fixed: (Double, Double)
            switch handle {
            case .topLeft: fixed = (x + w, y + h)
            case .topRight: fixed = (x, y + h)
            case .bottomLeft: fixed = (x + w, y)
            case .bottomRight: fixed = (x, y)
            case .arrowStart, .arrowEnd: return nil
            }
            return self.shape(
                .rect,
                from: Point2D(x: fixed.0 * width, y: fixed.1 * height),
                to: point, width: width, height: height
            )
        case let (.arrow(fromX, fromY, toX, toY), .arrowStart):
            let moved = Shape.arrow(fromX: px, fromY: py, toX: toX, toY: toY)
            return Point2D(x: px * width, y: py * height).distance(to: Point2D(x: toX * width, y: toY * height)) >= minimumDrag
                ? moved : .arrow(fromX: fromX, fromY: fromY, toX: toX, toY: toY)
        case let (.arrow(fromX, fromY, toX, toY), .arrowEnd):
            let moved = Shape.arrow(fromX: fromX, fromY: fromY, toX: px, toY: py)
            return Point2D(x: px * width, y: py * height).distance(to: Point2D(x: fromX * width, y: fromY * height)) >= minimumDrag
                ? moved : .arrow(fromX: fromX, fromY: fromY, toX: toX, toY: toY)
        default:
            return nil
        }
    }
}
