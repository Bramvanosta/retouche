import Foundation
import Testing
@testable import RetoucheCore

@Suite("Web page elements")
struct PageSnapshotTests {
    /// A window of 1000×800 points, 100 points of toolbar, a page at 100 %, on a Retina display.
    private func snapshot(zoom: Double = 1, offsetY: Double? = nil) -> PageSnapshot {
        func element(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ selector: String) -> PageSnapshot.Element {
            .init(x: x / zoom, y: y / zoom, width: w / zoom, height: h / zoom, element: PageElement(selector: selector, tag: "div"))
        }
        return PageSnapshot(
            url: "http://localhost:3000/invoices?page=2#top", devicePixelRatio: 2 * zoom,
            outerWidth: 1000, outerHeight: 800, innerWidth: 1000 / zoom, innerHeight: 700 / zoom, offsetY: offsetY,
            elements: [
                element(0, 0, 1000, 700, "main"), element(100, 100, 400, 200, "form"),
                element(120, 120, 100, 40, "button"), element(120, 120, 100, 40, "button > span"),
            ]
        )
    }

    private func selector(_ shape: Shape, _ snapshot: PageSnapshot) -> String? {
        snapshot.element(for: shape, windowWidth: 1000, windowHeight: 800, scale: 2)?.selector
    }

    @Test("A pin and an arrow point at the smallest element under them, a rectangle at the closest one", arguments: [1, 1.5, 0.8])
    func points(zoom: Double) {
        let page = snapshot(zoom: zoom)
        // 150, 240 in the window is 150, 140 in the page.
        #expect(selector(.pin(x: 0.15, y: 0.3), page) == "button > span")
        #expect(selector(.arrow(fromX: 0.9, fromY: 0.9, toX: 0.4, toY: 0.4), page) == "form")
        #expect(selector(.rect(x: 0.09, y: 0.24, width: 0.42, height: 0.27), page) == "form")
        #expect(selector(.rect(x: 0.115, y: 0.27, width: 0.11, height: 0.06), page) == "button > span")
        // On the browser's toolbar, and the whole window.
        #expect(selector(.pin(x: 0.5, y: 0.05), page) == nil)
        #expect(selector(.window, page) == nil)
    }

    @Test("Where the page starts comes from the mouse when known: developer tools below do not shift it")
    func offset() {
        var page = snapshot(offsetY: 100)
        page.innerHeight = 300
        #expect(selector(.pin(x: 0.15, y: 0.3), page) == "button > span")
    }

    @Test("The page is recognized by its address, whatever its query")
    func matching() {
        let page = snapshot()
        #expect(page.matches(url: "http://localhost:3000/invoices"))
        #expect(!page.matches(url: "http://localhost:3001/invoices") && !page.matches(url: "http://localhost:3000/") && !page.matches(url: nil))
    }

    @Test("The browser's own zoom wins over the ratio, which not every browser counts it in")
    func browserZoom() {
        var page = snapshot(zoom: 1.5)
        page.devicePixelRatio = 2
        #expect(selector(.pin(x: 0.15, y: 0.3), page) != "button > span")
        page.zoom = 1.5
        #expect(selector(.pin(x: 0.15, y: 0.3), page) == "button > span")
    }

    @Test("Firefox does not give its address: the title of its window tells the page, in that browser only")
    func answers() {
        var page = snapshot()
        page.title = "My  Invoices"
        let answer = BrowserLink.Response(id: "1", browser: "firefox", snapshot: page)
        for title in ["My Invoices", "My Invoices — Mozilla Firefox"] {
            #expect(answer.page(of: .firefox, url: nil, windowTitle: title) != nil)
        }
        #expect(answer.page(of: .firefox, url: nil, windowTitle: "My Invoices 2") == nil)
        #expect(answer.page(of: .firefox, url: nil, windowTitle: nil) == nil)
        #expect(answer.page(of: .chromium, url: page.url, windowTitle: nil) == nil)
        // Chrome gives its address: without it, a title is not enough.
        #expect(BrowserLink.Response(id: "1", browser: "chromium", snapshot: page).page(of: .chromium, url: nil, windowTitle: "My Invoices") == nil)
        #expect(BrowserLink.Response(id: "1", snapshot: page).page(of: nil, url: page.url, windowTitle: nil) != nil)
        page.title = ""
        #expect(!page.matches(windowTitle: ""))
    }

    @Test("Each browser is told which extension may start the relay", arguments: [
        (BrowserKind.chromium, "allowed_origins", "chrome-extension://\(BrowserLink.chromiumExtensionID)/"),
        (.firefox, "allowed_extensions", BrowserLink.firefoxExtensionID),
    ])
    func manifest(kind: BrowserKind, key: String, value: String) throws {
        let json = try JSONSerialization.jsonObject(with: BrowserLink.manifest(relayPath: "/a/retouche-mcp", for: kind)) as? [String: Any]
        #expect(json?[key] as? [String] == [value])
        #expect(json?.keys.filter { $0.hasPrefix("allowed") }.count == 1)
    }

    @Test("Messages are cut out of a stream, whole ones only, and an absurd length is refused")
    func framing() throws {
        let stream = BrowserLink.frame(Data("one".utf8)) + BrowserLink.frame(Data()) + BrowserLink.frame(Data("three".utf8))
        var buffer = Data(), received: [String] = []
        for byte in stream {
            buffer.append(byte)
            received += try #require(BrowserLink.messages(in: &buffer)).map { String(decoding: $0, as: UTF8.self) }
        }
        #expect(received == ["one", "", "three"] && buffer.isEmpty)
        var absurd = Data([255, 255, 255, 255, 0])
        #expect(BrowserLink.messages(in: &absurd) == nil)
    }

    @Test("The element goes with the remark and the errors with the capture, on every Mac")
    func syncs() throws {
        let a = try RetoucheStore.inMemory(), b = try RetoucheStore.inMemory()
        try a.setSyncEnabled(true)
        let project = try a.createProject(key: "MA", name: "MyApp")
        let element = PageElement(selector: "#save", tag: "button", components: ["SaveButton"], source: "src/Save.tsx:4")
        let error = ConsoleError(at: -1.5, message: "TypeError: x is undefined")
        let id = try a.saveCapture(CaptureDraft(
            projectId: project.id!, context: CaptureContext(), windowWidth: 10, windowHeight: 10, scale: 1, imagePath: "x.png",
            remarks: [RemarkDraft(shape: .pin(x: 0.5, y: 0.5), note: "Dead", element: element)], consoleErrors: [error]
        )).remarks[0].id
        try b.applySyncRecords(try a.pendingSyncChanges().compactMap { try a.syncRecord(for: $0.id) })
        for store in [a, b] {
            let detail = try store.detail(of: id)
            #expect(detail.item.remark.element == element && detail.capture.consoleErrors == [error])
        }
    }
}
