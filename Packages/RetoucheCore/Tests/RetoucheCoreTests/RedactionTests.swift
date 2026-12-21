import Foundation
import Testing
@testable import RetoucheCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@Suite("Hidden areas")
struct RedactionTests {
    let area = Shape.rect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)

    @Test("The cells cover the whole area, edges grown to whole pixels")
    func cells() throws {
        let cells = Redaction.cells(for: .rect(x: 0.101, y: 0.2, width: 0.3, height: 0.1), width: 200, height: 100, unit: 1)
        let covered = cells.reduce(0) { $0 + $1.rect.width * $1.rect.height }
        // From 20.2 to 80.2 across, so 20 to 81; from 20 to 30 down, rounding aside.
        #expect(cells.map(\.rect.x).min() == 20)
        #expect(abs((cells.map(\.rect.maxX).max() ?? 0) - 81) < 0.001)
        #expect(covered >= 61 * 10 - 0.001)
        #expect(cells.allSatisfy { (-1...1).contains($0.shade) })
        #expect(Set(cells.map(\.shade)).count > 3)
        #expect(Redaction.cells(for: .pin(x: 0.5, y: 0.5), width: 200, height: 100, unit: 1).isEmpty)
    }

    @Test("Hiding draws, selects, moves and removes an area without making a remark")
    func canvas() throws {
        var canvas = AnnotationCanvas()
        func drag(_ from: Point2D, _ to: Point2D, _ tool: AnnotationTool) -> UUID? {
            canvas.mouseDown(at: from, width: 400, height: 200, tool: tool)
            return canvas.mouseUp(at: to, width: 400, height: 200)
        }
        #expect(drag(Point2D(x: 100, y: 50), Point2D(x: 200, y: 100), .hide) == nil)
        #expect(canvas.items.isEmpty && canvas.hidden.map(\.shape) == [.rect(x: 0.25, y: 0.25, width: 0.25, height: 0.25)])
        #expect(canvas.selectedID == canvas.hidden[0].id && canvas.handles(width: 400, height: 200).count == 4)
        // By its edge, with another tool in hand.
        _ = drag(Point2D(x: 150, y: 50), Point2D(x: 190, y: 50), .rect)
        #expect(canvas.items.isEmpty && canvas.hidden[0].shape == .rect(x: 0.35, y: 0.25, width: 0.25, height: 0.25))
        canvas.removeSelected()
        #expect(canvas.hidden.isEmpty)
    }

    @Test("The hidden areas are kept with the capture and travel with sync")
    func syncs() throws {
        let a = try RetoucheStore.inMemory(), b = try RetoucheStore.inMemory()
        try a.setSyncEnabled(true)
        let project = try a.createProject(key: "MA", name: "MyApp")
        let id = try a.saveCapture(CaptureDraft(
            projectId: project.id!, context: CaptureContext(), windowWidth: 10, windowHeight: 10, scale: 1,
            generalNote: "Note", imagePath: "x.png", remarks: [], hiddenAreas: [area]
        )).remarks[0].id
        try b.applySyncRecords(try a.pendingSyncChanges().compactMap { try a.syncRecord(for: $0.id) })
        #expect(try a.detail(of: id).capture.hiddenAreas == [area])
        #expect(try b.detail(of: id).capture.hiddenAreas == [area])
    }

    #if canImport(CoreGraphics)
    /// White, with what `content` draws in the middle.
    private func image(_ content: (CGContext) -> Void) throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 80, height: 80))
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        content(context)
        return try #require(context.makeImage())
    }

    private func pixels(_ image: CGImage) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 80 * 80 * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: 80, height: 80, bitsPerComponent: 8, bytesPerRow: 80 * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 80, height: 80))
        }
        return bytes
    }

    @Test("What was hidden cannot be told: two contents of the same average give the same image")
    func irreversible() throws {
        let left = try image { $0.fill(CGRect(x: 24, y: 24, width: 16, height: 32)) }
        let right = try image { $0.fill(CGRect(x: 40, y: 24, width: 16, height: 32)) }
        let before = try pixels(left)
        #expect(try pixels(right) != before)
        let hiddenLeft = try pixels(Redaction.apply([area], to: left, scale: 1))
        let hiddenRight = try pixels(Redaction.apply([area], to: right, scale: 1))
        // One step of rounding in the average, at most.
        #expect(zip(hiddenLeft, hiddenRight).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
        // Nothing changes outside the area, everything inside.
        for y in 0..<80 {
            for x in 0..<80 {
                let inside = (20..<60).contains(x) && (20..<60).contains(y)
                let offset = (y * 80 + x) * 4
                if inside {
                    #expect((60...220).contains(hiddenLeft[offset]), "\(x), \(y)")
                } else {
                    #expect(hiddenLeft[offset] == before[offset], "\(x), \(y)")
                }
            }
        }
    }
    #endif
}
