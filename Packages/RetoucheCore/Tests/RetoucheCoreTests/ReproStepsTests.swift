import Foundation
import Testing
@testable import RetoucheCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif

@Suite("Reproduction steps")
struct ReproStepsTests {
    @Test("Typing is one step that does not say what was typed; a pause starts another")
    func typing() throws {
        var log = StepLog()
        for (index, character) in "hunter2".enumerated() {
            log.key(code: 4, characters: String(character), modifiers: [], at: 10 + Double(index) / 5)
        }
        log.key(code: 51, characters: "\u{7F}", modifiers: [], at: 11.6)
        log.key(code: 4, characters: "H", modifiers: .shift, at: 15)
        let steps = log.steps(before: 20, within: 30)
        #expect(steps.map(\.text) == ["Typed text", "Typed text"])
        #expect(steps.map(\.at) == [-10, -5])
        let json = String(decoding: try JSONEncoder().encode(steps), as: UTF8.self)
        #expect(!json.contains("h") && !json.contains("2,") && steps.allSatisfy { $0.key == nil && $0.label == nil })
    }

    @Test("Shortcuts and keys that are not text are named; held down, they are one step")
    func keys() {
        var log = StepLog()
        log.key(code: 1, characters: "s", modifiers: [.command, .shift], at: 1)
        log.key(code: 36, characters: "\r", modifiers: [], at: 2)
        for time in 0..<5 { log.key(code: 125, characters: nil, modifiers: [], at: 3 + Double(time) / 10) }
        log.key(code: 0, characters: "å", modifiers: .option, at: 6)
        #expect(log.steps(before: 10, within: 30).map(\.text) == ["Pressed ⇧⌘S", "Pressed Return", "Pressed ↓", "Typed text"])
    }

    @Test("Clicks say where, a double click replaces the click it starts with, scrolling is one step")
    func mouse() {
        var log = StepLog()
        log.click(.click, at: 1, x: 0.5, y: 0.25, label: " Save ", role: "button")
        log.click(.click, at: 3, x: 0.1, y: 0.2)
        log.click(.doubleClick, at: 3.2, x: 0.1, y: 0.2)
        for time in 0..<20 { log.scroll(at: 5 + Double(time) / 10) }
        log.click(.rightClick, at: 8, x: 0.1, y: 0.2, role: "row")
        #expect(log.steps(before: 10, within: 30).map(\.text) == [
            "Clicked “Save” (button)", "Double-clicked in the window at 10 %, 20 %", "Scrolled", "Right-clicked a row at 10 %, 20 %",
        ])
        #expect(log.steps(before: 10, within: 4).count == 1)
        log.drop(before: 6)
        #expect(log.steps(before: 10, within: 30).count == 1)
    }

    @Test("The storyboard keeps the first and last frames, and those the window settled on after a change")
    func picks() {
        func frame(_ level: UInt8) -> [UInt8] { [UInt8](repeating: level, count: 16) }
        // Still, a transition in two frames, still, a small change back, still.
        let frames = [0, 0, 0, 60, 120, 120, 120, 100, 100, 0, 0].map { frame(UInt8($0)) }
        #expect(Storyboard.pick(signatures: frames) == [0, 4, 7, 10])
        #expect(Storyboard.pick(signatures: frames, limit: 3) == [0, 4, 10])
        #expect(Storyboard.pick(signatures: [frame(1)]) == [0])
        #expect(Storyboard.pick(signatures: []) == [])
        #expect(Storyboard.pick(signatures: Array(repeating: frame(5), count: 40)) == [0, 39])

        // A small message in a large window counts; the noise of compression does not.
        var window = [UInt8](repeating: 30, count: 1024), noisy = window
        for index in noisy.indices where index % 3 == 0 { noisy[index] += 2 }
        window[500...504] = [90, 90, 90, 90, 90]
        let still = [UInt8](repeating: 30, count: 1024)
        #expect(Storyboard.pick(signatures: [still, noisy, still, window, window, still, still]) == [0, 3, 6])
    }

    #if canImport(CoreGraphics)
    @Test("The storyboard is one image, as wide as Claude sees")
    func renders() throws {
        let context = try #require(CGContext(
            data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let board = try Storyboard.render((0..<5).map { (image, Double($0) - 4) })
        #expect(board.width == 1560)
        #expect(board.height > 600 && board.height < 900)
        #expect(Storyboard.time(0) == "capture" && Storyboard.time(-12.34) == "−12.3 s")
        #expect(Storyboard.signature(of: image).count == 1024)
    }
    #endif
}
