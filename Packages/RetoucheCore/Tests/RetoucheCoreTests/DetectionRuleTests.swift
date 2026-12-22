import Foundation
import Testing
@testable import RetoucheCore

@Suite("Detection rules")
struct DetectionRuleTests {
    @Test("Patterns with *", arguments: [
        ("*", "", true),
        ("*", "abc", true),
        ("", "", true),
        ("abc", "abcd", false),
        ("a*c", "abc", true),
        ("a*c", "ac", true),
        ("a*c", "abd", false),
        ("a*b*c", "axxbyyc", true),
        ("*.example.com", "app.example.com", true),
        ("*.example.com", "example.com", false),
    ])
    func glob(pattern: String, text: String, expected: Bool) {
        #expect(Glob.matches(pattern, text) == expected)
    }

    @Test("URL rules", arguments: [
        ("localhost:3000/*", "http://localhost:3000/login?next=1", true),
        ("localhost:3000/*", "http://localhost:3001/login", false),
        ("localhost:3000", "http://localhost:3000/deep/page#top", true),
        ("https://localhost:3000/*", "http://localhost:3000/", true),
        ("*.staging.example.com/*", "https://app.staging.example.com/a", true),
        ("*.staging.example.com/*", "https://staging.example.com.evil.io/", false),
        ("*.staging.example.com/*", "https://x.staging.example.com.evil.io/", false),
        ("Example.com/Admin/*", "https://example.com/admin/users", true),
        ("/users/me/site/*", "file:///Users/me/site/index.html", true),
        ("localhost:3000", "not a url", false),
    ])
    func urlRule(pattern: String, url: String, expected: Bool) {
        #expect(DetectionRule.url(pattern).matches(CaptureContext(url: url)) == expected)
    }

    @Test("App and title rules")
    func bundleAndTitleRules() {
        let native = CaptureContext(appName: "MyApp", bundleId: "com.example.myapp", windowTitle: "MyApp — Settings")
        #expect(DetectionRule.bundleId("com.example.myapp").matches(native))
        #expect(DetectionRule.bundleId("COM.EXAMPLE.*").matches(native))
        #expect(!DetectionRule.bundleId("com.example").matches(native))
        #expect(DetectionRule.title("^MyApp —").matches(native))
        #expect(!DetectionRule.title("^Settings").matches(native))
        #expect(!DetectionRule.title("([").matches(native))
        #expect(!DetectionRule.url("localhost:3000").matches(native))
    }

    @Test("Rule validation")
    func validation() {
        #expect(throws: RuleError.invalidRegex("([")) { try DetectionRule.title("([").validate() }
        #expect(throws: RuleError.emptyPattern) { try DetectionRule.url("  ").validate() }
        #expect(throws: Never.self) { try DetectionRule.title("^MyApp").validate() }
    }

    private func project(_ id: Int64, _ key: String, _ rules: [DetectionRule]) -> Project {
        Project(
            id: id, key: key, name: key, repoPath: nil, rules: rules,
            remarkCounter: 0, createdAt: Date(timeIntervalSince1970: 0), updatedAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test("The most specific rule wins")
    func mostSpecificWins() {
        let all = project(1, "ALL", [.url("localhost:*")])
        let shop = project(2, "SHOP", [.url("localhost:3000/*")])
        let web = project(3, "WEB", [.bundleId("com.google.Chrome")])
        let projects = [all, shop, web]

        let cart = CaptureContext(bundleId: "com.google.Chrome", url: "http://localhost:3000/cart")
        #expect(ProjectMatcher.bestMatch(for: cart, among: projects)
            == ProjectMatch(projectId: 2, rule: .url("localhost:3000/*")))

        let otherPort = CaptureContext(bundleId: "com.google.Chrome", url: "http://localhost:4000/")
        #expect(ProjectMatcher.bestMatch(for: otherPort, among: projects)?.projectId == 1)

        let noURL = CaptureContext(bundleId: "com.google.Chrome")
        #expect(ProjectMatcher.bestMatch(for: noURL, among: projects)?.projectId == 3)
    }

    @Test("A title rule beats an app rule")
    func titleBeatsBundle() {
        let simulator = project(1, "SIM", [.bundleId("com.apple.iphonesimulator")])
        let app = project(2, "MA", [.title("MyApp")])
        let context = CaptureContext(bundleId: "com.apple.iphonesimulator", windowTitle: "MyApp – iPhone 16 Pro")
        #expect(ProjectMatcher.bestMatch(for: context, among: [simulator, app])?.projectId == 2)
    }

    @Test("For equal specificity, the first project wins")
    func tieGoesToFirstProject() {
        let first = project(1, "A", [.url("localhost:3000")])
        let second = project(2, "B", [.url("localhost:3000")])
        let context = CaptureContext(url: "http://localhost:3000/")
        #expect(ProjectMatcher.bestMatch(for: context, among: [first, second])?.projectId == 1)
    }

    @Test("No match, no project")
    func noMatch() {
        var unsaved = project(1, "A", [.url("localhost:3000")])
        unsaved.id = nil
        let context = CaptureContext(url: "http://localhost:3000/")
        #expect(ProjectMatcher.bestMatch(for: context, among: [unsaved]) == nil)
        #expect(ProjectMatcher.bestMatch(for: CaptureContext(url: "https://elsewhere.dev/"),
                                         among: [project(2, "B", [.url("localhost:3000")])]) == nil)
    }

    @Test("Rule offered when a capture is filed by hand")
    func suggestions() {
        #expect(DetectionRule.suggestion(for: CaptureContext(
            bundleId: "com.google.Chrome", url: "http://localhost:3000/login"
        )) == .url("localhost:3000"))
        #expect(DetectionRule.suggestion(for: CaptureContext(
            bundleId: "org.mozilla.firefox", windowTitle: "Sign in — Mozilla Firefox"
        )) == nil)
        #expect(DetectionRule.suggestion(for: CaptureContext(bundleId: "com.example.myapp")) == .bundleId("com.example.myapp"))
        #expect(DetectionRule.suggestion(for: CaptureContext()) == nil)
    }

    @Test("Known browsers")
    func browserKinds() {
        #expect(BrowserKind(bundleId: "com.apple.Safari") == .safari)
        #expect(BrowserKind(bundleId: "company.thebrowser.Browser") == .chromium)
        #expect(BrowserKind(bundleId: "org.mozilla.firefox") == .firefox)
        #expect(BrowserKind(bundleId: "app.zen-browser.zen") == .firefox)
        #expect(BrowserKind(bundleId: "com.example.myapp") == nil)
    }

    @Test("Rules survive a JSON round trip")
    func jsonRoundTrip() throws {
        let rules: [DetectionRule] = [.url("localhost:3000/*"), .bundleId("com.example.myapp"), .title("^MyApp")]
        let data = try JSONEncoder().encode(rules)
        #expect(try JSONDecoder().decode([DetectionRule].self, from: data) == rules)
        #expect(String(decoding: data, as: UTF8.self).contains(#""type":"bundle_id""#))
    }
}
