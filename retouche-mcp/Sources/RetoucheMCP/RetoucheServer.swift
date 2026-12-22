import Foundation
import MCP
import RetoucheCore

/// The `retouche-mcp` server: its tools, over stdio.
public enum RetoucheServer {
    public static let name = "retouche"
    public static let version = "0.1.0"

    public static let instructions = """
        Retouche holds the user's UI/UX review remarks: notes taken on screenshots of their apps \
        and websites, grouped by project. Each remark has an ID such as MA-12 and a status. \
        To work on a remark: set_status in_progress, get_remark, look at the images, find and fix \
        the code, check the fix, then set_status ready_for_review with what changed and how to \
        check it. Ask with needs_info rather than guess. A remark whose nature is impression is a \
        matter of taste: unless its note says what to do, propose two or three options with \
        needs_info before changing the code. Only the user validates or discards a remark, after \
        checking it.
        """

    /// The definitions that `tools/list` returns, in this order.
    public static let tools: [Tool] = [
        Tool(
            name: "list_projects",
            description: """
                List the Retouche projects: key, name, repository, and the number of remarks in each \
                status. Also says which project the current working directory belongs to.
                """,
            title: "List projects",
            annotations: [.readOnly]
        ),
        Tool(
            name: "list_remarks",
            description: """
                List the remarks of a project, the high priority ones first, then the oldest: ID, \
                status, nature (bug or impression), category and priority when the user set them, the \
                start of the note, where it was captured (URL or app), date and number of comments. Without project, the \
                project is the one of the working directory: a .retouche.json file, or the \
                repository path saved in Retouche. Without status, lists open and in_progress remarks.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "project": [
                        "type": "string",
                        "description": "Project key, such as MA. Leave it out to use the working directory's project.",
                    ],
                    "status": [
                        "type": "array",
                        "items": [
                            "type": "string",
                            "enum": ["open", "in_progress", "needs_info", "ready_for_review", "validated", "discarded", "all"],
                        ],
                        "description": "Statuses to list. Default: open and in_progress. \"all\" lists every status.",
                    ],
                ],
            ],
            title: "List remarks",
            annotations: [.readOnly]
        ),
        Tool(
            name: "get_remark",
            description: """
                Get one remark to work on it: its note, the capture's general note and context (app, \
                URL, window title and size), where the remark points on the image (shape.px, in \
                pixels), its history, and the images. Look at the close-up first: it shows exactly what \
                the remark is about; then the whole capture, for context. Use the visible texts, the \
                URL route and the screen's name to find the code. Captures the user attached later \
                (attachment events, often when reopening a fix) come after the remark's own images: the \
                latest shows what still does not work. nature says what the user expects: a bug is to \
                be fixed; an impression is a matter of taste, so unless the note says what to do, \
                propose two or three options with set_status needs_info before changing the code. If \
                the remark is unclear, ask the same way rather than guess. A mosaic on an image covers \
                private data the user hid (hidden_areas): it is not part of the interface, nor a bug. \
                On a web page, element gives the selector, the components and the source file of what the \
                remark points at: start there. console_errors are what the page logged before the capture. \
                When the user recorded what led to the capture, steps lists what they did and a storyboard \
                shows the window as it changed: follow the steps to reproduce the problem before fixing it.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Remark ID, such as MA-12."],
                ],
                "required": ["id"],
            ],
            title: "Get a remark",
            annotations: [.readOnly]
        ),
        Tool(
            name: "set_status",
            description: """
                Move a remark forward. in_progress: you start working on it (from open, or to resume \
                it). ready_for_review: it is fixed; message says, in two parts, what changed and how \
                the user can check it; files lists the changed files; commit gives the commit, if you \
                made one. needs_info: you need the user's answer; message asks one precise question \
                and offers two or three options. open: you hand it back because you cannot fix it; \
                message says why. Only an in_progress remark can go to ready_for_review, needs_info or \
                open. Only the user validates or discards a remark.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Remark ID, such as MA-12."],
                    "status": [
                        "type": "string",
                        "enum": ["in_progress", "ready_for_review", "needs_info", "open"],
                    ],
                    "message": [
                        "type": "string",
                        "description": "Required, except for in_progress. Written for the user, who reads it in Retouche.",
                    ],
                    "files": [
                        "type": "array",
                        "items": ["type": "string"],
                        "description": "Files changed, relative to the repository root.",
                    ],
                    "commit": ["type": "string", "description": "SHA of the commit with the fix."],
                ],
                "required": ["id", "status"],
            ],
            title: "Set a remark's status",
            annotations: [.nonDestructive]
        ),
        Tool(
            name: "add_comment",
            description: """
                Add a comment to a remark's history without changing its status: a progress note, or \
                something found while working on it that the user should know.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "Remark ID, such as MA-12."],
                    "message": ["type": "string", "description": "The comment, written for the user."],
                ],
                "required": ["id", "message"],
            ],
            title: "Comment on a remark",
            annotations: [.nonDestructive]
        ),
        Tool(
            name: "create_checklist",
            description: """
                Give the user a list of things to check by hand in the app after a change, written from \
                its diff. They go through it in Retouche: each item passes, fails or is skipped, and a \
                failure becomes a remark. Write 3 to 12 items, the riskiest first, each one thing to look \
                at that a person can see on screen: what changed, what could have broken near it, empty \
                and error states, narrow windows, long texts. Leave out what tests already prove.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "project": [
                        "type": "string",
                        "description": "Project key, such as MA. Leave it out to use the working directory's project.",
                    ],
                    "title": ["type": "string", "description": "What changed, in a few words."],
                    "summary": ["type": "string", "description": "One or two sentences on the change, for someone about to check it."],
                    "source": ["type": "string", "description": "The diff it comes from: a commit, a branch, a range such as main..HEAD."],
                    "items": [
                        "type": "array",
                        "items": [
                            "type": "object",
                            "properties": [
                                "text": ["type": "string", "description": "What should be true, in one sentence."],
                                "how": ["type": "string", "description": "How to check it: where to go, what to do, what to expect."],
                                "url": ["type": "string", "description": "The page to open, when there is one."],
                            ],
                            "required": ["text"],
                        ],
                    ],
                ],
                "required": ["title", "items"],
            ],
            title: "Create a checklist",
            annotations: [.nonDestructive]
        ),
        Tool(
            name: "list_checklists",
            description: """
                List the project's checklists, the latest first, with what the user found for each item: \
                passed, failed or skipped, and the remark that says what failed. An item without a result \
                has not been checked yet.
                """,
            inputSchema: [
                "type": "object",
                "properties": [
                    "project": [
                        "type": "string",
                        "description": "Project key, such as MA. Leave it out to use the working directory's project.",
                    ],
                ],
            ],
            title: "List checklists",
            annotations: [.readOnly]
        ),
    ]

    /// A server with the tools, not started yet. With `replaced`, the calls go to the server on disk
    /// once an update has put another one there.
    public static func make(tools: RetoucheTools, replaced: ReplacedServer? = nil) async -> Server {
        let server = Server(
            info: Implementation(name: name, version: version, title: "Retouche"),
            instructions: instructions
        )
        for tool in Self.tools {
            let toolName = tool.name
            await server.addTool(tool) { arguments, _ in
                if let replaced, replaced.isReplaced {
                    return await replaced.call(toolName, arguments, workingDirectory: tools.workingDirectory)
                }
                return tools.call(toolName, arguments)
            }
        }
        return server
    }

    /// Serves the tools over standard input and output, until standard input closes.
    public static func serveStdio(tools: RetoucheTools, replaced: ReplacedServer? = nil) async throws {
        let server = await make(tools: tools, replaced: replaced)
        try await server.start(transport: StdioTransport())
        try await server.waitUntilFinished()
    }

    /// The directory a project is looked for in: `--project-dir`, then `CLAUDE_PROJECT_DIR`,
    /// which Claude Code sets, then the current directory.
    public static func workingDirectory(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> URL {
        func usable(_ path: String?) -> String? {
            guard let path, !path.isEmpty, !path.hasPrefix("${") else { return nil }
            return path
        }
        var argumentPath: String?
        if let index = arguments.firstIndex(of: "--project-dir"), arguments.indices.contains(index + 1) {
            argumentPath = arguments[index + 1]
        } else if let argument = arguments.first(where: { $0.hasPrefix("--project-dir=") }) {
            argumentPath = String(argument.dropFirst("--project-dir=".count))
        }
        let path = usable(argumentPath)
            ?? usable(environment["CLAUDE_PROJECT_DIR"])
            ?? FileManager.default.currentDirectoryPath
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
