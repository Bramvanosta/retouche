import Foundation

/// The element of a web page a remark points at, as the browser extension names it.
///
/// Never its text: the capture shows it, unless the user hid it.
public struct PageElement: Codable, Hashable, Sendable {
    /// A CSS selector that finds it in the page.
    public var selector: String
    public var tag: String
    /// The components around it, the closest first: `SaveButton`, `InvoiceForm`.
    public var components: [String]?
    /// Where it is written, when the framework tells: `src/InvoiceForm.tsx:42`.
    public var source: String?

    public init(selector: String, tag: String, components: [String]? = nil, source: String? = nil) {
        self.selector = selector
        self.tag = tag
        self.components = components
        self.source = source
    }
}

/// An error the page logged before the capture.
public struct ConsoleError: Codable, Hashable, Sendable {
    /// Seconds from the capture: negative.
    public var at: Double
    public var message: String
    /// `http://localhost:3000/app.js:12:5`
    public var source: String?

    public init(at: Double, message: String, source: String? = nil) {
        self.at = at
        self.message = message
        self.source = source
    }
}

/// The page as the browser extension saw it at the moment of a capture.
public struct PageSnapshot: Codable, Hashable, Sendable {
    public struct Element: Codable, Hashable, Sendable {
        /// In CSS pixels, from the top-left corner of the visible part of the page.
        public var x: Double
        public var y: Double
        public var width: Double
        public var height: Double
        public var element: PageElement

        public init(x: Double, y: Double, width: Double, height: Double, element: PageElement) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
            self.element = element
        }
    }

    public var url: String
    /// The page's title. Firefox does not give its address: its window's title tells the page.
    public var title: String?
    /// Physical pixels per CSS pixel: the display's scale times the page's zoom.
    public var devicePixelRatio: Double
    /// The page's zoom, as the browser gives it: 1.5 for 150 %.
    public var zoom: Double?
    /// The window, in points, and the visible part of the page, in CSS pixels.
    public var outerWidth: Double
    public var outerHeight: Double
    public var innerWidth: Double
    public var innerHeight: Double
    /// Where the page starts in the window, in points, when a mouse event told it.
    public var offsetX: Double?
    public var offsetY: Double?
    /// The visible elements, in the order of the document: parents before children.
    public var elements: [Element]
    public var errors: [ConsoleError]

    public init(
        url: String, title: String? = nil, devicePixelRatio: Double, zoom: Double? = nil, outerWidth: Double, outerHeight: Double,
        innerWidth: Double, innerHeight: Double, offsetX: Double? = nil, offsetY: Double? = nil,
        elements: [Element], errors: [ConsoleError] = []
    ) {
        self.url = url
        self.title = title
        self.devicePixelRatio = devicePixelRatio
        self.zoom = zoom
        self.outerWidth = outerWidth
        self.outerHeight = outerHeight
        self.innerWidth = innerWidth
        self.innerHeight = innerHeight
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.elements = elements
        self.errors = errors
    }

    /// Whether this is the page of a capture: the same address, or at least the same origin and path.
    public func matches(url other: String?) -> Bool {
        guard let other else { return false }
        if url == other { return true }
        guard let a = URLComponents(string: url), let b = URLComponents(string: other) else { return false }
        return a.scheme == b.scheme && a.host == b.host && a.port == b.port && a.path == b.path
    }

    /// Whether this is the page a window with this title shows: `Invoices`, or
    /// `Invoices — Mozilla Firefox`.
    public func matches(windowTitle: String?) -> Bool {
        func words(_ text: String?) -> String {
            (text ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }
        let page = words(title), window = words(windowTitle)
        return !page.isEmpty && (window == page || window.hasPrefix(page + " — "))
    }

    /// The element a shape points at, on a capture of the whole window of this size, in points.
    ///
    /// For a pin or an arrow, the smallest element under the spot. For a rectangle, the element
    /// closest to it: the one that shares the most with it.
    public func element(for shape: Shape, windowWidth: Double, windowHeight: Double, scale: Double) -> PageElement? {
        guard scale > 0, devicePixelRatio > 0, zoom ?? 1 > 0 else { return nil }
        let zoom = zoom ?? devicePixelRatio / scale
        // The page fills the window but for the browser's toolbar above, and borders of the same width.
        let left = offsetX ?? max(0, (outerWidth - innerWidth * zoom) / 2)
        let top = offsetY ?? max(0, outerHeight - innerHeight * zoom)
        func css(_ x: Double, _ y: Double) -> Point2D {
            Point2D(x: (x * windowWidth - left) / zoom, y: (y * windowHeight - top) / zoom)
        }
        switch shape {
        case .window:
            return nil
        case let .pin(x, y), let .arrow(_, _, x, y):
            let point = css(x, y)
            let under = elements.filter { $0.rect.contains(point) }
            // The last of the smallest: a child comes after its parent.
            return under.enumerated().min {
                ($0.element.area, -$0.offset) < ($1.element.area, -$1.offset)
            }?.element.element
        case let .rect(x, y, width, height):
            let a = css(x, y), b = css(x + width, y + height)
            let drawn = Rect2D(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            let scored = elements.enumerated().map { offset, element in
                (element: element, offset: offset, score: element.rect.overlap(drawn))
            }
            guard let best = scored.max(by: { ($0.score, $0.offset) < ($1.score, $1.offset) }), best.score > 0.05 else { return nil }
            return best.element.element
        }
    }
}

extension PageSnapshot.Element {
    var rect: Rect2D { Rect2D(x: x, y: y, width: width, height: height) }
    var area: Double { width * height }
}

extension Rect2D {
    /// What two rectangles share, over all they cover: 1 for the same, 0 for apart.
    func overlap(_ other: Rect2D) -> Double {
        let w = min(maxX, other.maxX) - max(x, other.x), h = min(maxY, other.maxY) - max(y, other.y)
        guard w > 0, h > 0 else { return 0 }
        return w * h / (width * height + other.width * other.height - w * h)
    }
}

/// Messages between the app, the relay the browser starts and the extension: a length on 4 bytes,
/// little-endian, then JSON, as browsers do with native messaging.
///
/// Safari starts no relay: the app speaks to the extension through Safari, and the extension's
/// native part, which the app embeds, answers on a Mach port. Its sandbox allows no socket.
public enum BrowserLink {
    /// The socket the app listens on, in the data folder.
    public static let socketName = "browser.sock"
    /// The Mach port the app listens on, for its Safari extension. In the extension's entitlements too.
    public static let portName = "app.retouche.browser"
    /// The relay's name for the browsers.
    public static let hostName = "app.retouche.link"
    /// The extension's ID in Chrome and its kin, fixed by the key in its manifest.
    public static let chromiumExtensionID = "adelfdppjoaafacddejmjillecaadohc"
    /// The extension's ID in Firefox, which its manifest gives.
    public static let firefoxExtensionID = "extension@app.retouche"
    public static let maxMessageSize = 32_000_000

    /// What the app asks: the page in front.
    public struct Request: Codable, Hashable, Sendable {
        public var type = "snapshot"
        public var id: String

        public init(id: String) { self.id = id }
    }

    public struct Response: Codable, Sendable {
        public var id: String
        /// The kind of browser that answers, a `BrowserKind`.
        public var browser: String?
        public var snapshot: PageSnapshot?

        public init(id: String, browser: String? = nil, snapshot: PageSnapshot? = nil) {
            self.id = id
            self.browser = browser
            self.snapshot = snapshot
        }

        /// The page, when it is the one captured: in a browser of this kind, at this address, or
        /// in the window with this title for a browser that does not give its address.
        public func page(of kind: BrowserKind?, url: String?, windowTitle: String?) -> PageSnapshot? {
            guard let snapshot, browser == nil || kind == nil || browser == kind?.rawValue else { return nil }
            if url != nil { return snapshot.matches(url: url) ? snapshot : nil }
            return kind == .firefox && snapshot.matches(windowTitle: windowTitle) ? snapshot : nil
        }
    }

    public static func frame(_ message: Data) -> Data {
        var length = UInt32(message.count).littleEndian
        return Data(bytes: &length, count: 4) + message
    }

    /// Takes the whole messages out of what was received so far. `nil`: not our messages, hang up.
    public static func messages(in buffer: inout Data) -> [Data]? {
        var messages: [Data] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            guard length <= maxMessageSize else { return nil }
            guard buffer.count >= 4 + length else { break }
            messages.append(Data(buffer.dropFirst(4).prefix(length)))
            buffer = Data(buffer.dropFirst(4 + length))
        }
        return messages
    }

    /// What a browser needs to start the relay: a file in its `NativeMessagingHosts` folder.
    public static func manifest(relayPath: String, for kind: BrowserKind) throws -> Data {
        struct Manifest: Encodable {
            var name = BrowserLink.hostName
            var description = "Tells Retouche which element of the page a remark points at."
            var path: String
            var type = "stdio"
            var allowed_origins: [String]?
            var allowed_extensions: [String]?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var manifest = Manifest(path: relayPath)
        if kind == .firefox {
            manifest.allowed_extensions = [firefoxExtensionID]
        } else {
            manifest.allowed_origins = ["chrome-extension://\(chromiumExtensionID)/"]
        }
        return try encoder.encode(manifest)
    }
}
