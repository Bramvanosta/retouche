import Foundation
import Testing
@testable import RetoucheCore

#if canImport(CoreGraphics)
import CoreGraphics
#endif

@Suite("Shape layout")
struct ShapeLayoutTests {
    @Test("A rectangle's badge sits on its top-left corner, inside the capture")
    func rectBadge() {
        let layout = Shape.rect(x: 0.5, y: 0.5, width: 0.2, height: 0.2).layout(width: 1000, height: 500)
        #expect(layout.figure == .rect(Rect2D(x: 500, y: 250, width: 200, height: 100)))
        #expect(layout.badgeCenter == Point2D(x: 500, y: 250))

        let corner = Shape.rect(x: 0, y: 0, width: 0.2, height: 0.2).layout(width: 1000, height: 500)
        #expect(corner.badgeCenter == Point2D(x: AnnotationStyle.badgeRadius, y: AnnotationStyle.badgeRadius))
    }

    @Test("Sizes follow the unit: the renderer draws at the capture's scale")
    func unit() {
        let layout = Shape.pin(x: 0.5, y: 0.5).layout(width: 2000, height: 1000, unit: 2)
        #expect(layout.badgeRadius == AnnotationStyle.badgeRadius * 2)
        #expect(layout.lineWidth == AnnotationStyle.lineWidth * 2)
    }

    @Test("A pin's badge goes above the spot, or below it at the top of the capture")
    func pinBadge() {
        let middle = Shape.pin(x: 0.5, y: 0.5).layout(width: 400, height: 400)
        #expect(middle.badgeCenter.y < 200)
        let top = Shape.pin(x: 0.5, y: 0.01).layout(width: 400, height: 400)
        #expect(top.badgeCenter.y > 4)
    }

    @Test("An arrow's wings start at its tip and point back")
    func arrowWings() throws {
        let layout = Shape.arrow(fromX: 0, fromY: 0.5, toX: 0.5, toY: 0.5).layout(width: 400, height: 400)
        guard case let .arrow(_, to, wings) = layout.figure else {
            Issue.record("Not an arrow")
            return
        }
        #expect(to == Point2D(x: 200, y: 200))
        #expect(wings.count == 2)
        #expect(wings.allSatisfy { $0.x < 200 })
        #expect(wings[0].y != wings[1].y)
    }

    @Test("A click catches a rectangle's edge and its badge, not its inside")
    func distance() {
        let layout = Shape.rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5).layout(width: 400, height: 400)
        #expect(layout.distance(to: Point2D(x: 200, y: 101)) < 2)
        #expect(layout.distance(to: Point2D(x: 100, y: 100)) == 0)
        #expect(layout.distance(to: Point2D(x: 200, y: 200)) > 50)
    }
}

@Suite("Moving and cropping a shape")
struct ShapeGeometryTests {
    @Test("A moved shape stays whole inside the capture")
    func moved() {
        #expect(Shape.rect(x: 0.7, y: 0.1, width: 0.2, height: 0.2).moved(dx: 0.5, dy: -0.5)
            == .rect(x: 0.8, y: 0, width: 0.2, height: 0.2))
        #expect(Shape.pin(x: 0.5, y: 0.5).moved(dx: 0.1, dy: 0.1) == .pin(x: 0.6, y: 0.6))
        #expect(Shape.arrow(fromX: 0.25, fromY: 0.5, toX: 0.5, toY: 0.5).moved(dx: -0.5, dy: 0)
            == .arrow(fromX: 0, fromY: 0.5, toX: 0.25, toY: 0.5))
        #expect(Shape.window.moved(dx: 0.1, dy: 0.1) == .window)
    }

    @Test("A rectangle's close-up keeps a margin around it")
    func rectCrop() throws {
        // 2000 × 1000 pixels at scale 2: a rectangle of 1000 × 500 pixels in the middle.
        let crop = try #require(Shape.rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            .cropRect(pixelWidth: 2000, pixelHeight: 1000, scale: 2))
        #expect(crop == Rect2D(x: 420, y: 170, width: 1160, height: 660))
    }

    @Test("A pin's close-up has the minimum size and slides inside the capture")
    func pinCrop() throws {
        let crop = try #require(Shape.pin(x: 0.99, y: 0.01).cropRect(pixelWidth: 2000, pixelHeight: 1000, scale: 1))
        #expect(crop == Rect2D(x: 1640, y: 0, width: 360, height: 240))
    }

    @Test("A small capture is its own close-up, and the whole window has none")
    func smallCrop() {
        #expect(Shape.arrow(fromX: 0, fromY: 0, toX: 0.5, toY: 0.5).cropRect(pixelWidth: 300, pixelHeight: 200, scale: 1)
            == Rect2D(x: 0, y: 0, width: 300, height: 200))
        #expect(Shape.window.cropRect(pixelWidth: 300, pixelHeight: 200, scale: 1) == nil)
    }
}

@Suite("Drawing on the capture")
struct AnnotationCanvasTests {
    let width = 400.0, height = 200.0

    func drag(_ canvas: inout AnnotationCanvas, _ from: Point2D, _ to: Point2D, tool: AnnotationTool = .rect) -> UUID? {
        canvas.mouseDown(at: from, width: width, height: height, tool: tool)
        canvas.mouseDragged(to: to, width: width, height: height)
        return canvas.mouseUp(at: to, width: width, height: height)
    }

    @Test("A drag draws a rectangle in normalized coordinates and selects it")
    func drawRect() throws {
        var canvas = AnnotationCanvas()
        let id = try #require(drag(&canvas, Point2D(x: 300, y: 150), Point2D(x: 100, y: 50)))
        #expect(canvas.items.map(\.shape) == [.rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)])
        #expect(canvas.selectedID == id)
        #expect(canvas.drag == nil)
    }

    @Test("A short drag draws nothing, except a pin")
    func shortDrag() {
        var canvas = AnnotationCanvas()
        #expect(drag(&canvas, Point2D(x: 10, y: 10), Point2D(x: 14, y: 14)) == nil)
        #expect(drag(&canvas, Point2D(x: 10, y: 10), Point2D(x: 14, y: 14), tool: .arrow) == nil)
        #expect(drag(&canvas, Point2D(x: 100, y: 100), Point2D(x: 100, y: 100), tool: .pin) != nil)
        #expect(canvas.items.map(\.shape) == [.pin(x: 0.25, y: 0.5)])
    }

    @Test("The shape being drawn is shown, clamped to the capture")
    func preview() {
        var canvas = AnnotationCanvas()
        canvas.mouseDown(at: Point2D(x: 0, y: 0), width: width, height: height, tool: .arrow)
        canvas.mouseDragged(to: Point2D(x: 500, y: 100), width: width, height: height)
        #expect(canvas.preview(width: width, height: height) == .arrow(fromX: 0, fromY: 0, toX: 1, toY: 0.5))
    }

    @Test("Grabbing a shape's edge selects it and moves it, without drawing")
    func move() throws {
        var canvas = AnnotationCanvas()
        let id = try #require(drag(&canvas, Point2D(x: 100, y: 50), Point2D(x: 200, y: 150)))
        canvas.selectedID = nil
        _ = drag(&canvas, Point2D(x: 150, y: 50), Point2D(x: 190, y: 70))
        #expect(canvas.items.count == 1)
        #expect(canvas.selectedID == id)
        #expect(canvas.items[0].shape == .rect(x: 0.35, y: 0.35, width: 0.25, height: 0.5))
    }

    @Test("A corner handle resizes the rectangle around the opposite corner")
    func resize() throws {
        var canvas = AnnotationCanvas()
        _ = try #require(drag(&canvas, Point2D(x: 100, y: 50), Point2D(x: 200, y: 150)))
        let handles = canvas.handles(width: width, height: height)
        #expect(handles.map(\.handle) == [.topLeft, .topRight, .bottomLeft, .bottomRight])
        _ = drag(&canvas, Point2D(x: 200, y: 150), Point2D(x: 300, y: 100))
        #expect(canvas.items[0].shape == .rect(x: 0.25, y: 0.25, width: 0.5, height: 0.25))
    }

    @Test("An arrow's end follows its handle")
    func arrowHandle() throws {
        var canvas = AnnotationCanvas()
        _ = try #require(drag(&canvas, Point2D(x: 0, y: 0), Point2D(x: 200, y: 100), tool: .arrow))
        _ = drag(&canvas, Point2D(x: 200, y: 100), Point2D(x: 400, y: 200))
        #expect(canvas.items[0].shape == .arrow(fromX: 0, fromY: 0, toX: 1, toY: 1))
    }

    @Test("Removing a remark renumbers the ones after it, and a click in an empty spot deselects")
    func remove() throws {
        var canvas = AnnotationCanvas()
        _ = drag(&canvas, Point2D(x: 10, y: 10), Point2D(x: 60, y: 60))
        let second = try #require(drag(&canvas, Point2D(x: 100, y: 100), Point2D(x: 100, y: 100), tool: .pin))
        _ = drag(&canvas, Point2D(x: 300, y: 20), Point2D(x: 380, y: 90))
        canvas.selectedID = second
        canvas.removeSelected()
        #expect(canvas.items.count == 2)
        #expect(canvas.items.map(\.shape.typeName) == ["rect", "rect"])
        #expect(canvas.selectedID == nil)

        canvas.selectedID = canvas.items[0].id
        _ = drag(&canvas, Point2D(x: 200, y: 180), Point2D(x: 202, y: 181))
        #expect(canvas.selectedID == nil)
    }
}

@Suite("The user's actions")
struct UserActionTests {
    @Test("Each status offers what the transitions allow the user, the main action first")
    func actions() {
        func kinds(_ status: RemarkStatus) -> [UserAction.Kind] {
            TransitionRules.userActions(from: status).map(\.kind)
        }
        #expect(kinds(.readyForReview) == [.validate, .reopen, .discard])
        #expect(kinds(.needsInfo) == [.answer, .discard])
        #expect(kinds(.inProgress) == [.putBack, .discard])
        #expect(kinds(.open) == [.discard])
        #expect(kinds(.validated) == [.reopen])
        #expect(kinds(.discarded) == [.restore])
    }

    @Test("Reopening and answering need a message")
    func messages() {
        let review = TransitionRules.userActions(from: .readyForReview)
        #expect(review.first { $0.kind == .validate }?.message == .optional)
        #expect(review.first { $0.kind == .reopen }?.message == .required)
        #expect(TransitionRules.userActions(from: .needsInfo).first?.message == .required)
    }
}

@Suite("Remarks of a capture, and what waits for the user")
struct CaptureRemarksTests {
    @Test("A capture's remarks come by number, and questions and fixes to check are counted")
    func remarksAndWaiting() throws {
        let store = try RetoucheStore.inMemory()
        let project = try store.createProject(key: "MA", name: "My App")
        let id = UUID().uuidString.lowercased()
        try store.saveCapture(CaptureDraft(
            id: id, projectId: project.id!, context: CaptureContext(),
            windowWidth: 800, windowHeight: 600, scale: 1, generalNote: nil,
            imagePath: CaptureFiles.original(captureId: id),
            remarks: [
                RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "First"),
                RemarkDraft(shape: .rect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), note: "Second"),
            ]
        ))
        #expect(try store.remarks(captureId: id).map(\.id) == ["MA-1", "MA-2"])
        #expect(try store.remarks(captureId: "missing").isEmpty)

        #expect(try store.waitingCount() == 0)
        try store.setStatus(of: "MA-1", to: .inProgress, by: .claude)
        try store.setStatus(of: "MA-1", to: .readyForReview, by: .claude, message: "Done")
        try store.setStatus(of: "MA-2", to: .inProgress, by: .claude)
        try store.setStatus(of: "MA-2", to: .needsInfo, by: .claude, message: "Which one?")
        #expect(try store.waitingCount() == 2)
        try store.setStatus(of: "MA-1", to: .validated, by: .user)
        #expect(try store.waitingCount() == 1)
    }
}

#if canImport(CoreGraphics)
@Suite("Rendering the remarks")
struct AnnotationRendererTests {
    /// A plain white image.
    func whiteImage(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    /// The red, green, blue of a pixel, from the top-left corner.
    func pixel(_ image: CGImage, x: Int, y: Int) throws -> (Int, Int, Int) {
        var bytes = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: -x, y: y - image.height + 1, width: image.width, height: image.height))
        return (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }

    @Test("The highlighted shape is drawn in the accent color, the others faded, the rest untouched")
    func focus() throws {
        let image = try whiteImage(width: 400, height: 200)
        let shapes: [Shape] = [
            .rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
            .rect(x: 0.05, y: 0.6, width: 0.1, height: 0.3),
        ]
        let rendered = try AnnotationRenderer.render(image, shapes: shapes, highlighted: 0, scale: 1)

        let edge = try pixel(rendered, x: 200, y: 50)
        #expect(edge.0 > 200 && edge.1 < 120 && edge.2 < 120)
        let faded = try pixel(rendered, x: 20, y: 150)
        #expect(faded.0 > 200 && faded.1 > 150)
        #expect(try pixel(rendered, x: 200, y: 100) == (255, 255, 255))
    }

    @Test("Each shaped remark gets a focus image and a close-up, with the capture's density")
    func files() throws {
        let image = try whiteImage(width: 1600, height: 1000)
        let files = try AnnotationRenderer.remarkImages(
            captureId: "c",
            image: image,
            shapes: [.pin(x: 0.5, y: 0.5), .window],
            scale: 2
        )
        #expect(Set(files.keys) == ["captures/c/focus-1.png", "captures/c/crop-1.png"])
        let focusData = try #require(files["captures/c/focus-1.png"])
        #expect(PNGInfo(data: focusData) == PNGInfo(width: 1600, height: 1000, scale: 2))
        let cropData = try #require(files["captures/c/crop-1.png"])
        #expect(PNGInfo(data: cropData) == PNGInfo(width: 720, height: 480, scale: 2))
    }
}
#endif
