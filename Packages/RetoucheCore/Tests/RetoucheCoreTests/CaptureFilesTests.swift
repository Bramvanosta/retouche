import Foundation
import Testing
@testable import RetoucheCore

@Suite("Capture files and pixels")
struct CaptureFilesTests {
    @Test("Image paths, relative to the data folder")
    func paths() {
        #expect(CaptureFiles.original(captureId: "abc") == "captures/abc/original.png")
        #expect(CaptureFiles.focus(captureId: "abc", number: 2) == "captures/abc/focus-2.png")
        #expect(CaptureFiles.crop(captureId: "abc", number: 2) == "captures/abc/crop-2.png")
    }

    @Test("Shapes in pixels")
    func pixels() {
        #expect(Shape.rect(x: 0.25, y: 0.5, width: 0.5, height: 0.125).pixels(width: 2560, height: 1600)
            == .rect(x: 640, y: 800, width: 1280, height: 200))
        #expect(Shape.arrow(fromX: 0, fromY: 0, toX: 1, toY: 1).pixels(width: 100, height: 50)
            == .arrow(fromX: 0, fromY: 0, toX: 100, toY: 50))
        #expect(Shape.pin(x: 0.333, y: 0.5).pixels(width: 1000, height: 3) == .pin(x: 333, y: 2))
        #expect(Shape.window.pixels(width: 2560, height: 1600) == .window(width: 2560, height: 1600))
    }

    @Test("A capture's size in pixels")
    func captureSize() {
        let capture = Capture(
            id: "abc", projectId: 1, createdAt: Date(), windowWidth: 1280, windowHeight: 800, scale: 2,
            imagePath: "captures/abc/original.png"
        )
        #expect(capture.pixelWidth == 2560)
        #expect(capture.pixelHeight == 1600)
    }

    /// A PNG header: signature, IHDR, then pHYs when `pixelsPerMeter` is given. No image data.
    static func png(width: UInt32, height: UInt32, pixelsPerMeter: UInt32? = nil) -> Data {
        func be(_ value: UInt32) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) } }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            var bytes = be(UInt32(body.count))
            bytes.append(contentsOf: Array(type.utf8))
            bytes.append(contentsOf: body)
            bytes.append(contentsOf: be(0))  // CRC, not checked.
            return bytes
        }
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let header: [UInt8] = be(width) + be(height) + [8, 6, 0, 0, 0]
        bytes.append(contentsOf: chunk("IHDR", header))
        if let pixelsPerMeter {
            let density: [UInt8] = be(pixelsPerMeter) + be(pixelsPerMeter) + [1]
            bytes.append(contentsOf: chunk("pHYs", density))
        }
        bytes.append(contentsOf: chunk("IEND", []))
        return Data(bytes)
    }

    @Test("PNG size and density")
    func pngInfo() {
        let retina = PNGInfo(data: Self.png(width: 2560, height: 1600, pixelsPerMeter: 5669))
        #expect(retina == PNGInfo(width: 2560, height: 1600, scale: 2))

        let plain = PNGInfo(data: Self.png(width: 1280, height: 800, pixelsPerMeter: 2835))
        #expect(plain?.scale == 1)

        let unknown = PNGInfo(data: Self.png(width: 390, height: 844))
        #expect(unknown?.width == 390)
        #expect(unknown?.scale == nil)

        #expect(PNGInfo(data: Data("not an image".utf8)) == nil)
        #expect(PNGInfo(data: Self.png(width: 0, height: 10)) == nil)
    }
}
