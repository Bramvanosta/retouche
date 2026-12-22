import Foundation
import Testing
@testable import RetoucheCore

/// A `CGWindowListCopyWindowInfo` entry, as Core Graphics writes it.
private func entry(
    _ id: Int, pid: Int, owner: String, name: String? = nil, layer: Int = 0, alpha: Double = 1,
    x: Double = 0, y: Double = 25, width: Double = 1280, height: Double = 800, onScreen: Bool = true
) -> [String: Any] {
    var dictionary: [String: Any] = [
        "kCGWindowNumber": id,
        "kCGWindowOwnerPID": pid,
        "kCGWindowOwnerName": owner,
        "kCGWindowLayer": layer,
        "kCGWindowAlpha": alpha,
        "kCGWindowBounds": ["X": x, "Y": y, "Width": width, "Height": height],
        "kCGWindowSharingState": 1,
        "kCGWindowStoreType": 1,
        "kCGWindowMemoryUsage": 2176,
    ]
    if let name { dictionary["kCGWindowName"] = name }
    if onScreen { dictionary["kCGWindowIsOnscreen"] = true }
    return dictionary
}

private let retouchePID: Int32 = 900
private let chromePID: Int32 = 501

/// From front to back: the menu bar, Retouche's floating panel, a Chrome helper and its
/// invisible window, the Chrome window to capture, a second Chrome window, Notes, the Dock, the desktop.
private var sampleWindowList: [[String: Any]] { [
    entry(30, pid: 120, owner: "Control Center", layer: 25, x: 1800, y: 0, width: 38, height: 24),
    entry(31, pid: 80, owner: "Window Server", name: "Menubar", layer: 24, y: 0, width: 1920, height: 24),
    entry(70, pid: Int(retouchePID), owner: "Retouche", name: "New Remark", layer: 3, x: 600, y: 200, width: 480, height: 420),
    entry(41, pid: Int(chromePID), owner: "Google Chrome", layer: 0, x: 300, y: 300, width: 1, height: 1),
    entry(42, pid: Int(chromePID), owner: "Google Chrome", layer: 0, alpha: 0, width: 1280, height: 800),
    entry(43, pid: Int(chromePID), owner: "Google Chrome", name: "Sign in – My App", layer: 0, x: 120, y: 60),
    entry(44, pid: Int(chromePID), owner: "Google Chrome", name: "Docs", layer: 0, x: 200, y: 90),
    entry(50, pid: 610, owner: "Notes", name: "Notes", layer: 0, x: 400, y: 120),
    entry(20, pid: 130, owner: "Dock", name: "Dock", layer: 20, y: 1030, width: 1920, height: 50),
    entry(10, pid: 130, owner: "Dock", name: "Desktop Picture", layer: -2147483624, y: 0, width: 1920, height: 1080),
] }

@Suite("Window choice")
struct WindowPickerTests {
    let windows = sampleWindowList.compactMap(WindowInfo.init(dictionary:))

    @Test("A CGWindowList entry reads as a window")
    func readEntry() throws {
        #expect(windows.count == sampleWindowList.count)
        let chrome = try #require(windows.first { $0.id == 43 })
        #expect(chrome.ownerPID == chromePID)
        #expect(chrome.ownerName == "Google Chrome")
        #expect(chrome.name == "Sign in – My App")
        #expect(chrome.layer == 0)
        #expect(chrome.bounds == WindowBounds(x: 120, y: 60, width: 1280, height: 800))
        #expect(chrome.isOnScreen)
    }

    @Test("Numbers as Core Graphics gives them, and entries without an ID or bounds")
    func nsNumbersAndMissingKeys() {
        let fromCoreGraphics: [String: Any] = [
            "kCGWindowNumber": NSNumber(value: 7),
            "kCGWindowOwnerPID": NSNumber(value: 42),
            "kCGWindowLayer": NSNumber(value: 0),
            "kCGWindowAlpha": NSNumber(value: 1.0),
            "kCGWindowBounds": ["X": NSNumber(value: 10.5), "Y": NSNumber(value: 20), "Width": NSNumber(value: 300), "Height": NSNumber(value: 200)],
        ]
        let window = WindowInfo(dictionary: fromCoreGraphics)
        #expect(window?.id == 7)
        #expect(window?.bounds.x == 10.5)
        #expect(window?.isOnScreen == false)

        var withoutBounds = entry(1, pid: 1, owner: "App")
        withoutBounds["kCGWindowBounds"] = nil
        #expect(WindowInfo(dictionary: withoutBounds) == nil)
        var withoutID = entry(1, pid: 1, owner: "App")
        withoutID["kCGWindowNumber"] = nil
        #expect(WindowInfo(dictionary: withoutID) == nil)
    }

    @Test("The front normal window of the app in front: not a helper, not invisible, not behind")
    func frontWindow() throws {
        let window = try WindowPicker.pick(from: windows, frontmostPID: chromePID, ownPID: retouchePID)
        #expect(window.id == 43)
    }

    @Test("Another app in front gets its own window, whatever is above it")
    func otherApp() throws {
        #expect(try WindowPicker.pick(from: windows, frontmostPID: 610, ownPID: retouchePID).id == 50)
    }

    @Test("Never a window of Retouche")
    func neverRetouche() {
        #expect(throws: WindowPickError.retoucheIsFrontmost) {
            try WindowPicker.pick(from: windows, frontmostPID: retouchePID, ownPID: retouchePID)
        }
    }

    @Test("From the review window: the first normal window of another ordinary app, else an error")
    func behindRetouche() throws {
        func window(_ id: UInt32, pid: Int32, layer: Int = 0, onScreen: Bool = true, width: Double = 800) -> WindowInfo {
            WindowInfo(id: id, ownerPID: pid, layer: layer, bounds: WindowBounds(x: 0, y: 0, width: width, height: 600), isOnScreen: onScreen)
        }
        // Retouche is 9, a helper 3: the other windows are a menu, a hidden one and a tiny one before 7.
        let windows = [
            window(1, pid: 9), window(2, pid: 3), window(3, pid: 5, layer: 25), window(4, pid: 5, onScreen: false),
            window(5, pid: 5, width: 20), window(6, pid: 9), window(7, pid: 5), window(8, pid: 6),
        ]
        #expect(try WindowPicker.pickBehind(from: windows, pids: [5, 6, 9], ownPID: 9).id == 7)
        #expect(throws: WindowPickError.nothingBehind) {
            try WindowPicker.pickBehind(from: windows, pids: [9], ownPID: 9)
        }
    }

    @Test("An app without a normal window on screen: an error that names it")
    func noWindow() {
        #expect(throws: WindowPickError.noWindow(appName: "Dock")) {
            try WindowPicker.pick(from: windows, frontmostPID: 130, frontmostAppName: "Dock", ownPID: retouchePID)
        }
        let hidden = [WindowInfo(id: 1, ownerPID: 5, bounds: WindowBounds(x: 0, y: 0, width: 800, height: 600), isOnScreen: false)]
        #expect(throws: WindowPickError.noWindow(appName: nil)) {
            try WindowPicker.pick(from: hidden, frontmostPID: 5, ownPID: retouchePID)
        }
        #expect(WindowPickError.noWindow(appName: "Finder").description.hasPrefix("Finder has no window"))
    }

    @Test("The window captured before: same title first, then on screen, then the closest size; never another app's")
    func matches() {
        func window(_ id: UInt32, _ name: String?, _ width: Double, pid: Int32 = 5, onScreen: Bool = true, layer: Int = 0) -> WindowInfo {
            WindowInfo(
                id: id, ownerPID: pid, name: name, layer: layer,
                bounds: WindowBounds(x: 0, y: 0, width: width, height: 600), isOnScreen: onScreen
            )
        }
        let windows = [
            window(1, "Other", 1000), window(2, "Other", 790), window(3, "Invoices", 500, onScreen: false),
            window(4, "Invoices", 800, pid: 6), window(5, "Invoices", 800, layer: 3), window(6, "Other", 800, onScreen: false),
            window(7, "Other", 20),
        ]
        func ids(_ title: String?) -> [UInt32] {
            WindowPicker.matches(in: windows, pids: [5], title: title, width: 800, height: 600).map(\.id)
        }
        #expect(ids("Invoices") == [3, 2, 1, 6])
        #expect(ids(nil) == [2, 1, 6, 3])
    }
}

@Suite("Browser URL scripts")
struct BrowserURLTests {
    @Test("Safari asks for the current tab, the Chromium family for the active tab", arguments: [
        ("com.apple.Safari", #"tell application id "com.apple.Safari" to get URL of current tab of front window"#),
        ("com.apple.SafariTechnologyPreview", #"tell application id "com.apple.SafariTechnologyPreview" to get URL of current tab of front window"#),
        ("com.google.Chrome", #"tell application id "com.google.Chrome" to get URL of active tab of front window"#),
        ("com.microsoft.edgemac", #"tell application id "com.microsoft.edgemac" to get URL of active tab of front window"#),
        ("com.brave.Browser", #"tell application id "com.brave.Browser" to get URL of active tab of front window"#),
        ("company.thebrowser.Browser", #"tell application id "company.thebrowser.Browser" to get URL of active tab of front window"#),
    ])
    func script(bundleId: String, expected: String) {
        #expect(BrowserKind.urlScript(forBundleId: bundleId) == expected)
    }

    @Test("No script for Firefox or for an app that is not a browser", arguments: [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "com.apple.Notes", "com.tinyspeck.slackmacgap", "",
    ])
    func noScript(bundleId: String) {
        #expect(BrowserKind.urlScript(forBundleId: bundleId) == nil)
    }

    @Test("A bundle ID that could break out of the script's string gets no script")
    func unsafeBundleId() {
        #expect(BrowserKind.chromium.urlScript(bundleId: #"com.google.Chrome" to quit"#) == nil)
        #expect(BrowserKind.safari.urlScript(bundleId: "com.apple.Safari\\") == nil)
    }
}

@Suite("Project choice")
struct ProjectChoiceTests {
    let projects = [
        Project(id: 1, key: "MA", name: "My App", repoPath: nil, rules: [.url("localhost:3000")], remarkCounter: 0, createdAt: Date(), updatedAt: Date()),
        Project(id: 2, key: "SH", name: "Shop", repoPath: nil, rules: [.bundleId("com.example.shop")], remarkCounter: 0, createdAt: Date(), updatedAt: Date()),
        Project(id: 3, key: "DOC", name: "Docs", repoPath: nil, rules: [], remarkCounter: 0, createdAt: Date(), updatedAt: Date()),
    ]

    @Test("A matching rule wins over the last project used")
    func ruleFirst() {
        let choice = ProjectChoice.initial(
            for: CaptureContext(bundleId: "com.google.Chrome", url: "http://localhost:3000/login"),
            projects: projects, lastUsedProjectId: 3
        )
        #expect(choice == ProjectChoice(projectId: 1, reason: .rule(.url("localhost:3000"))))
    }

    @Test("Without a match, the last project used, if it still exists")
    func lastUsed() {
        let context = CaptureContext(appName: "Notes", bundleId: "com.apple.Notes")
        #expect(ProjectChoice.initial(for: context, projects: projects, lastUsedProjectId: 3)
            == ProjectChoice(projectId: 3, reason: .lastUsed))
        #expect(ProjectChoice.initial(for: context, projects: projects, lastUsedProjectId: 99)
            == ProjectChoice(projectId: 1, reason: .none))
        #expect(ProjectChoice.initial(for: context, projects: [], lastUsedProjectId: 3)
            == ProjectChoice(projectId: nil, reason: .none))
    }

    @Test("A project chosen by hand: the URL host to remember, or the app outside a browser")
    func ruleToRemember() {
        let local = CaptureContext(bundleId: "com.google.Chrome", url: "http://localhost:4000/admin")
        #expect(ProjectChoice.ruleToRemember(for: local, projectId: 3, projects: projects) == .url("localhost:4000"))

        let native = CaptureContext(appName: "Notes", bundleId: "com.apple.Notes")
        #expect(ProjectChoice.ruleToRemember(for: native, projectId: 3, projects: projects) == .bundleId("com.apple.Notes"))
    }

    @Test("Nothing to remember when the rules already lead there, or for Firefox without a URL")
    func nothingToRemember() {
        let matched = CaptureContext(url: "http://localhost:3000/")
        #expect(ProjectChoice.ruleToRemember(for: matched, projectId: 1, projects: projects) == nil)

        let firefox = CaptureContext(appName: "Firefox", bundleId: "org.mozilla.firefox", windowTitle: "My App")
        #expect(ProjectChoice.ruleToRemember(for: firefox, projectId: 3, projects: projects) == nil)
    }

    @Test("Nothing to remember when the suggested rule would still lose to another project's rule")
    func ruleThatWouldNotWin() {
        // MA already claims localhost:3000; the same rule on Docs would tie, and the first project wins ties.
        let context = CaptureContext(url: "http://localhost:3000/")
        #expect(ProjectChoice.ruleToRemember(for: context, projectId: 3, projects: projects) == nil)
    }

    @Test("Rule labels")
    func labels() {
        #expect(DetectionRule.url("localhost:3000").label == "URL localhost:3000")
        #expect(DetectionRule.bundleId("com.example.shop").label == "App com.example.shop")
        #expect(DetectionRule.title("Admin").label == "Title /Admin/")
    }
}

@Suite("Saving a capture with its image")
struct CaptureImageTests {
    @Test("The image lands under the data folder, and a refused capture leaves no folder behind")
    func writeThenSave() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = try RetoucheStore.inMemory()
        let project = try store.createProject(key: "MA", name: "My App")
        let image = Data([0x89, 0x50, 0x4E, 0x47])

        let id = UUID().uuidString.lowercased()
        let saved = try store.saveCapture(
            CaptureDraft(
                id: id, projectId: project.id!, context: CaptureContext(appName: "Notes"),
                windowWidth: 800, windowHeight: 600, scale: 2, generalNote: "Too much padding",
                imagePath: CaptureFiles.original(captureId: id), remarks: []
            ),
            imageData: image, dataDirectory: home
        )
        #expect(saved.remarks.map(\.id) == ["MA-1"])
        #expect(saved.remarks[0].remark.shape == .window)
        #expect(FileManager.default.contents(atPath: home.appendingPathComponent(saved.capture.imagePath).path) == image)

        let refusedId = UUID().uuidString.lowercased()
        #expect(throws: StoreError.emptyNote(number: 1)) {
            try store.saveCapture(
                CaptureDraft(
                    id: refusedId, projectId: project.id!, context: CaptureContext(),
                    windowWidth: 800, windowHeight: 600, scale: 2, generalNote: "  ",
                    imagePath: CaptureFiles.original(captureId: refusedId), remarks: []
                ),
                imageData: image, dataDirectory: home
            )
        }
        let refusedFolder = home.appendingPathComponent(CaptureFiles.folder(captureId: refusedId)).path
        #expect(!FileManager.default.fileExists(atPath: refusedFolder))
    }
}
