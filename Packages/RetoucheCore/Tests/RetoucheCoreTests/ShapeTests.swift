import Foundation
import Testing
@testable import RetoucheCore

@Suite("Shapes")
struct ShapeTests {
    @Test("A shape stays within the capture", arguments: [
        (Shape.rect(x: 0.1, y: 0.2, width: 0.3, height: 0.4), true),
        (Shape.rect(x: 0, y: 0, width: 1, height: 1), true),
        (Shape.rect(x: 0.5, y: 0.5, width: 0.6, height: 0.1), false),
        (Shape.rect(x: 0.1, y: 0.1, width: 0, height: 0.1), false),
        (Shape.arrow(fromX: 0, fromY: 0, toX: 1, toY: 1), true),
        (Shape.arrow(fromX: 0.3, fromY: 0.3, toX: 0.3, toY: 0.3), false),
        (Shape.pin(x: 1.2, y: 0.5), false),
        (Shape.pin(x: .nan, y: 0.5), false),
        (Shape.window, true),
    ])
    func validity(shape: Shape, expected: Bool) {
        #expect(shape.isValid == expected)
    }

    @Test("Shapes survive a JSON round trip")
    func jsonRoundTrip() throws {
        let shapes: [Shape] = [
            .rect(x: 0.1, y: 0.2, width: 0.3, height: 0.4),
            .arrow(fromX: 0.1, fromY: 0.9, toX: 0.6, toY: 0.4),
            .pin(x: 0.5, y: 0.25),
            .window,
        ]
        let data = try JSONEncoder().encode(shapes)
        #expect(try JSONDecoder().decode([Shape].self, from: data) == shapes)
    }

    @Test("A shape's JSON is readable outside Swift")
    func jsonLayout() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let rect = try encoder.encode(Shape.rect(x: 0.25, y: 0.5, width: 0.5, height: 0.25))
        #expect(String(decoding: rect, as: UTF8.self) == #"{"h":0.25,"type":"rect","w":0.5,"x":0.25,"y":0.5}"#)
        let window = try encoder.encode(Shape.window)
        #expect(String(decoding: window, as: UTF8.self) == #"{"type":"window"}"#)
    }

    @Test("An unknown type is refused")
    func unknownType() {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(Shape.self, from: Data(#"{"type":"circle"}"#.utf8))
        }
    }
}
