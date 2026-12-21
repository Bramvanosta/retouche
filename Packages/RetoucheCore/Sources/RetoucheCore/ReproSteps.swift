import Foundation

/// One thing the user did in the window before capturing it.
public struct ReproStep: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case click
        case doubleClick = "double_click"
        case rightClick = "right_click"
        case scroll
        /// Text typed: that it was, never what.
        case type
        /// A shortcut or a key that is not text, in `key`.
        case press
    }

    public var kind: Kind
    /// Seconds from the capture: negative, before it.
    public var at: Double
    /// Where in the window, between 0 and 1 from its top-left corner.
    public var x: Double?
    public var y: Double?
    /// What was there, as the accessibility interface names it: `Save`, `button`.
    public var label: String?
    public var role: String?
    /// `⌘S`, `Return`.
    public var key: String?

    public init(
        kind: Kind, at: Double, x: Double? = nil, y: Double? = nil,
        label: String? = nil, role: String? = nil, key: String? = nil
    ) {
        self.kind = kind
        self.at = at
        self.x = x
        self.y = y
        self.label = label
        self.role = role
        self.key = key
    }

    /// `Clicked “Save” (button)`, `Typed text`, `Pressed ⌘S`.
    public var text: String {
        switch kind {
        case .click: "Clicked \(target)"
        case .doubleClick: "Double-clicked \(target)"
        case .rightClick: "Right-clicked \(target)"
        case .scroll: "Scrolled"
        case .type: role.map { "Typed text (\($0))" } ?? "Typed text"
        case .press: "Pressed \(key ?? "a key")"
        }
    }

    private var target: String {
        switch (label, role) {
        case let (label?, role?): return "“\(label)” (\(role))"
        case let (label?, nil): return "“\(label)”"
        case let (nil, role?): return "a \(role)\(place)"
        case (nil, nil): return "in the window\(place)"
        }
    }

    private var place: String {
        guard let x, let y else { return "" }
        return " at \(Int((x * 100).rounded())) %, \(Int((y * 100).rounded())) %"
    }
}

/// The keyboard and mouse events of a window, summed up as steps.
///
/// What is typed never gets in: a character counts only as text being typed.
public struct StepLog: Sendable {
    public struct Modifiers: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let shift = Modifiers(rawValue: 4)
        public static let command = Modifiers(rawValue: 8)
    }

    /// The steps so far; `at` is the time of the event until `steps(before:within:)`.
    private var log: [ReproStep] = []
    private var lastEvent: [ReproStep.Kind: Double] = [:]

    /// A pause this long, in seconds, starts a new step rather than going on with the same one.
    static let pause = 2.0

    public init() {}

    public mutating func click(
        _ kind: ReproStep.Kind, at time: Double, x: Double, y: Double, label: String? = nil, role: String? = nil
    ) {
        // A double click starts as a click in the same spot.
        if kind == .doubleClick, let last = log.last, last.kind == .click, time - last.at < 1 {
            log.removeLast()
        }
        let label = label.trimmedNonEmpty.map { $0.count > 60 ? $0.prefix(59) + "…" : $0 }
        log.append(ReproStep(kind: kind, at: time, x: x, y: y, label: label, role: role.trimmedNonEmpty))
    }

    public mutating func scroll(at time: Double) {
        repeated(.scroll, at: time)
    }

    /// A key pressed. `characters`: what it gives without modifiers, used for shortcuts only.
    public mutating func key(code: UInt16, characters: String?, modifiers: Modifiers, at time: Double) {
        let named = Self.names[code]
        let isShortcut = !modifiers.isDisjoint(with: [.command, .control])
        guard named != nil || isShortcut else {
            repeated(.type, at: time)
            return
        }
        // Correcting what is being typed is still typing.
        if named == "Delete", !isShortcut, log.last?.kind == .type {
            repeated(.type, at: time)
            return
        }
        guard let name = named ?? characters.trimmedNonEmpty?.uppercased() else { return }
        var symbols = ""
        if modifiers.contains(.control) { symbols += "⌃" }
        if modifiers.contains(.option) { symbols += "⌥" }
        if modifiers.contains(.shift) { symbols += "⇧" }
        if modifiers.contains(.command) { symbols += "⌘" }
        let key = symbols + name
        // A key held down, or pressed again and again, is one step.
        if let last = log.last, last.kind == .press, last.key == key, time - (lastEvent[.press] ?? last.at) < Self.pause {
            lastEvent[.press] = time
            return
        }
        lastEvent[.press] = time
        log.append(ReproStep(kind: .press, at: time, key: key))
    }

    private mutating func repeated(_ kind: ReproStep.Kind, at time: Double) {
        defer { lastEvent[kind] = time }
        if let last = log.last, last.kind == kind, time - (lastEvent[kind] ?? last.at) < Self.pause { return }
        log.append(ReproStep(kind: kind, at: time))
    }

    /// Forgets the steps before `time`.
    public mutating func drop(before time: Double) {
        log.removeAll { $0.at < time }
    }

    /// The steps of the `seconds` before `time`, dated from it.
    public func steps(before time: Double, within seconds: Double) -> [ReproStep] {
        log.filter { $0.at >= time - seconds && $0.at <= time }.map { step in
            var step = step
            step.at = ((step.at - time) * 10).rounded() / 10
            return step
        }
    }

    /// The keys that are not text, by virtual key code.
    private static let names: [UInt16: String] = [
        36: "Return", 76: "Enter", 48: "Tab", 53: "Esc", 51: "Delete", 117: "Forward Delete",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "Home", 119: "End", 116: "Page Up", 121: "Page Down",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12",
    ]
}

/// Chooses the frames of a recording that tell what happened, for Claude, which sees images, not videos.
public enum Storyboard {
    /// Up to `limit` frames, by index: the first, the last, and those where the window had just
    /// changed the most. `signatures`: a small grayscale version of each frame, all of the same size.
    public static func pick(signatures: [[UInt8]], limit: Int = 9) -> [Int] {
        guard limit > 1, signatures.count > 1 else { return signatures.isEmpty ? [] : [signatures.count - 1] }
        let last = signatures.count - 1
        var kept: [(index: Int, change: Double)] = [(0, .infinity)]
        for index in 1..<last {
            let change = difference(signatures[index], signatures[kept[kept.count - 1].index])
            guard change > threshold else { continue }
            // In the middle of a transition: wait for the frame it settles on.
            guard difference(signatures[index], signatures[index + 1]) <= threshold else { continue }
            kept.append((index, change))
        }
        // The last frame is the capture itself: one just like it before is of no use.
        if kept.count > 1, difference(signatures[kept[kept.count - 1].index], signatures[last]) <= threshold {
            kept.removeLast()
        }
        let strongest = kept.dropFirst().sorted { $0.change > $1.change }.prefix(limit - 2).map(\.index)
        return ([0] + strongest + [last]).sorted()
    }

    /// How much changed, from 0: where it changed the most, so that a check mark or an error message
    /// counts in a large window, plus the average, so that a whole page counts for more.
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 2 }
        let changes = zip(a, b).map { abs(Int($0) - Int($1)) }
        let most = changes.sorted(by: >).prefix(max(1, a.count / 256))
        return Double(most.reduce(0, +)) / Double(most.count * 255) + Double(changes.reduce(0, +)) / Double(a.count * 255)
    }

    static let threshold = 0.04
}

#if canImport(CoreGraphics) && canImport(CoreText)
import CoreGraphics
import CoreText

extension Storyboard {
    /// The side of a signature.
    static let signatureSide = 32

    /// A small grayscale version of a frame, to compare it with the others.
    public static func signature(of image: CGImage) -> [UInt8] {
        let side = signatureSide
        var pixels = [UInt8](repeating: 0, count: side * side)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        }
        return pixels
    }

    /// The frames side by side, in order, each with its time. At most `width` pixels wide, which is
    /// what Claude looks at without scaling it down.
    public static func render(_ frames: [(image: CGImage, at: Double)], width: Int = 1560) throws -> CGImage {
        guard let first = frames.first else { throw AnnotationRenderer.RenderError.drawingFailed }
        let columns = min(frames.count, frames.count <= 4 ? 2 : 3)
        let rows = (frames.count + columns - 1) / columns
        let gap = 12.0, caption = 26.0
        let cell = (Double(width) - gap * Double(columns + 1)) / Double(columns)
        let height = (cell * Double(first.image.height) / Double(first.image.width)).rounded()
        let total = Double(rows) * (height + caption + gap) + gap
        guard let context = CGContext(
            data: nil, width: width, height: Int(total), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw AnnotationRenderer.RenderError.drawingFailed }
        context.setFillColor(CGColor(srgbRed: 0.13, green: 0.13, blue: 0.14, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: Double(width), height: total))
        context.interpolationQuality = .high
        for (index, frame) in frames.enumerated() {
            let x = gap + Double(index % columns) * (cell + gap)
            let top = gap + Double(index / columns) * (height + caption + gap)
            // Core Graphics counts from the bottom.
            let fit = min(cell / Double(frame.image.width), height / Double(frame.image.height))
            let w = Double(frame.image.width) * fit, h = Double(frame.image.height) * fit
            context.draw(frame.image, in: CGRect(x: x + (cell - w) / 2, y: total - top - caption - h, width: w, height: h))
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 16, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, 16, nil)
            let attributes = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
            ] as CFDictionary
            if let text = CFAttributedStringCreate(nil, "\(index + 1)   \(time(frame.at))" as CFString, attributes) {
                context.textPosition = CGPoint(x: x, y: total - top - caption + 8)
                CTLineDraw(CTLineCreateWithAttributedString(text), context)
            }
        }
        guard let image = context.makeImage() else { throw AnnotationRenderer.RenderError.drawingFailed }
        return image
    }

    static func time(_ at: Double) -> String {
        at > -0.05 ? "capture" : String(format: "%.1f s", at).replacingOccurrences(of: "-", with: "−")
    }
}
#endif
