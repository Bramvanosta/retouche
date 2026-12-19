import Foundation
import Testing
@testable import RetoucheCore

@Suite("Project of a working directory")
struct ProjectResolutionTests {
    /// A temporary folder, deleted at the end of the test.
    final class Folder {
        let url: URL

        init() throws {
            url = FileManager.default.temporaryDirectory
                .appendingPathComponent("retouche-tests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }

        deinit {
            try? FileManager.default.removeItem(at: url)
        }

        @discardableResult
        func make(_ path: String) throws -> URL {
            let directory = url.appendingPathComponent(path, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            return directory
        }

        func write(_ text: String, to path: String) throws {
            try Data(text.utf8).write(to: url.appendingPathComponent(path))
        }

        /// The path as the resolver writes it, symbolic links resolved (`/private/var/…` on macOS).
        func resolved(_ path: String) -> String {
            ProjectResolver.normalizedPath(url.appendingPathComponent(path, isDirectory: true))
        }
    }

    private func project(_ key: String, _ name: String, repo: String? = nil) -> Project {
        Project(id: nil, key: key, name: name, repoPath: repo, rules: [], remarkCounter: 0, createdAt: Date(), updatedAt: Date())
    }

    @Test("A project named explicitly wins, whatever the directory")
    func explicitProject() throws {
        let projects = [project("MA", "MyApp"), project("SHOP", "Shop")]
        let resolved = try ProjectResolver.resolve(explicit: " shop ", directory: nil, projects: projects)
        #expect(resolved.project.key == "SHOP")
        #expect(resolved.source == .explicit)

        #expect(throws: ProjectResolutionError.unknownProject(key: "NOPE", known: ["MA (MyApp)", "SHOP (Shop)"])) {
            try ProjectResolver.resolve(explicit: "nope", directory: nil, projects: projects)
        }
    }

    @Test("A .retouche.json file in a parent folder names the project")
    func linkFileInParent() throws {
        let folder = try Folder()
        let deep = try folder.make("worktrees/feature/src/views")
        try folder.write(#"{"project": "shop"}"#, to: "worktrees/feature/.retouche.json")
        let projects = [
            project("MA", "MyApp", repo: folder.url.path),
            project("SHOP", "Shop", repo: "/somewhere/else"),
        ]

        let resolved = try ProjectResolver.resolve(explicit: nil, directory: deep, projects: projects)
        #expect(resolved.project.key == "SHOP")
        #expect(resolved.source == .linkFile(path: folder.resolved("worktrees/feature") + "/.retouche.json"))
    }

    @Test("Without a file, the repository that contains the directory, the deepest one")
    func repositoryPath() throws {
        let folder = try Folder()
        let inner = try folder.make("code/site/packages/admin/src")
        let projects = [
            project("SITE", "Site", repo: folder.url.appendingPathComponent("code/site").path),
            project("ADM", "Admin", repo: folder.url.appendingPathComponent("code/site/packages/admin/").path),
            project("SI", "Sibling", repo: folder.url.appendingPathComponent("code/si").path),
        ]

        let resolved = try ProjectResolver.resolve(explicit: nil, directory: inner, projects: projects)
        #expect(resolved.project.key == "ADM")
        #expect(resolved.source == .repository(path: folder.resolved("code/site/packages/admin")))

        let root = try ProjectResolver.resolve(
            explicit: nil, directory: folder.url.appendingPathComponent("code/site"), projects: projects
        )
        #expect(root.project.key == "SITE")

        // `code/si` is a prefix of `code/site` as text, not as a folder.
        let sibling = try folder.make("code/site-old")
        #expect(throws: ProjectResolutionError.self) {
            try ProjectResolver.resolve(explicit: nil, directory: sibling, projects: projects)
        }
    }

    @Test("A symbolic link leads to the same repository")
    func symbolicLink() throws {
        let folder = try Folder()
        try folder.make("real/app/src")
        try FileManager.default.createSymbolicLink(
            at: folder.url.appendingPathComponent("link"),
            withDestinationURL: folder.url.appendingPathComponent("real")
        )
        let projects = [project("MA", "MyApp", repo: folder.url.appendingPathComponent("real/app").path)]

        let resolved = try ProjectResolver.resolve(
            explicit: nil, directory: folder.url.appendingPathComponent("link/app/src"), projects: projects
        )
        #expect(resolved.project.key == "MA")
    }

    @Test("Errors say what to do")
    func errors() throws {
        let folder = try Folder()
        let directory = try folder.make("repo")
        let projects = [project("MA", "MyApp", repo: "/Users/me/code/myapp")]

        #expect(throws: ProjectResolutionError.noProjects) {
            try ProjectResolver.resolve(explicit: "MA", directory: directory, projects: [])
        }

        let none = ProjectResolutionError.noProjectForDirectory(
            path: folder.resolved("repo"), known: ["MA (MyApp, /Users/me/code/myapp)"]
        )
        #expect(throws: none) {
            try ProjectResolver.resolve(explicit: nil, directory: directory, projects: projects)
        }
        #expect(none.description.contains(#"add a .retouche.json file ({"project": "MA"})"#))
        #expect(none.description.hasSuffix("Known projects: MA (MyApp, /Users/me/code/myapp)."))

        try folder.write("project: MA", to: "repo/.retouche.json")
        #expect(throws: ProjectResolutionError.invalidLinkFile(path: folder.resolved("repo") + "/.retouche.json")) {
            try ProjectResolver.resolve(explicit: nil, directory: directory, projects: projects)
        }

        try folder.write(#"{"project": "XY"}"#, to: "repo/.retouche.json")
        let unknown = ProjectResolutionError.linkFileUnknownProject(
            path: folder.resolved("repo") + "/.retouche.json", key: "XY", known: ["MA (MyApp, /Users/me/code/myapp)"]
        )
        #expect(throws: unknown) {
            try ProjectResolver.resolve(explicit: nil, directory: directory, projects: projects)
        }
    }
}
