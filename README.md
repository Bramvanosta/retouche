# Retouche

A macOS app for UI/UX review with Claude Code: capture a window, annotate it, file each remark under its project, and track it with Claude through an MCP server until you validate it.

*Retouche* is French for a small touch-up.

## Status

| Milestone | Status |
| --- | --- |
| 1. Core (`RetoucheCore`) | done |
| 2. Window capture | to do |
| 3. MCP server and Claude Code plugin | done |
| 4. Annotation editor | to do |
| 5. Review window | to do |

Until the app exists, the `retouche` command adds remarks from screenshots and closes the loop from the terminal.

## Layout

```
Packages/RetoucheCore/   models, SQLite database, migrations, statuses and transitions, detection rules
RetoucheApp/             macOS app (milestone 2)
retouche-mcp/            MCP server (retouche-mcp) and command-line tool (retouche)
plugin/                  Claude Code plugin: MCP server declaration and the /retouche command
.claude-plugin/          marketplace, to install the plugin from this repository
```

## How it works

1. You file a remark: a screenshot of a window and a note. Each remark gets an ID such as `MA-12`, where `MA` is the project key.
2. In Claude Code, `/retouche` works through the open remarks of the current repository, or `/retouche MA-12` through one. For each remark, Claude sets it to `in_progress`, reads it with its images, fixes the code, and hands it over as `ready_for_review` with what changed and how to check it. When a remark is unclear, Claude asks instead (`needs_info`).
3. You check the fix in the real app, then validate the remark or reopen it with a comment. Only you can validate or discard a remark.

The app and the MCP server never talk to each other: both read and write the same SQLite database.

## Try it now

Milestone 3 works without the app. You need macOS 15 or later and Xcode 26.2 or later (Swift 6.2.3), which the [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) 1.0 requires.

Build the server and the command-line tool:

```bash
cd retouche-mcp && swift build -c release
```

Put `retouche-mcp` and `retouche` on your `PATH`, or call them by their full path, `retouche-mcp/.build/release/…`. Then tell the plugin where the server is, in your shell profile; the app will make this step unnecessary:

```bash
export RETOUCHE_MCP="$HOME/path/to/retouche/retouche-mcp/.build/release/retouche-mcp"
```

Create a project for a repository, and file a remark from a screenshot of a window (⇧⌘4, then Space, then click the window):

```bash
retouche project add MA "My App" --repo ~/code/myapp
retouche add ~/Desktop/Screenshot.png --project MA --url http://localhost:3000/login \
  --note "The sign-in button is too close to the field"
```

Install the plugin in Claude Code, then restart Claude Code:

```
/plugin marketplace add Bramvanosta/retouche
/plugin install retouche@retouche
```

From `~/code/myapp`, run `/retouche` in Claude Code (`/retouche:retouche` if another command already uses that name). When Claude is done:

```bash
retouche list                 # remarks that are not closed
retouche show MA-1            # the note, Claude's message, the files changed
retouche validate MA-1        # the fix works
retouche reopen MA-1 -m "Still too close on mobile"
```

`retouche reopen` also answers a question Claude asked. `retouche --help` lists every command.

### How the server finds the project

A tool call can name a project. Otherwise the server starts from the directory Claude Code runs in (`CLAUDE_PROJECT_DIR`) and uses, in this order:

1. a `.retouche.json` file in that directory or one of its parents: `{"project": "MA"}`. Commit it, and it also covers worktrees and clones in other places;
2. the project whose repository path contains the directory.

## MCP tools

| Tool | Does |
| --- | --- |
| `list_projects` | The projects, their repository, and their number of remarks in each status. |
| `list_remarks` | The remarks of a project, by status (default: `open` and `in_progress`). |
| `get_remark` | A remark's note, context, position in pixels and history, with its images. |
| `set_status` | `in_progress`, `ready_for_review`, `needs_info` or `open`, with a message, the files changed and the commit. |
| `add_comment` | A comment, without changing the status. |

A refused call says why, for example: `MA-12 is validated: only the user can reopen it.`

## RetoucheCore

- **Statuses**: `open`, `in_progress`, `needs_info`, `ready_for_review`, `validated`, `discarded`. The allowed transitions live in `Transitions.swift`; Claude can neither validate nor discard a remark.
- **Detection rules**: by URL (`localhost:3000/*`), by app (`com.example.myapp`) or by window title (regular expression). When several projects match, the most specific rule wins: URL, then title, then app; for the same type, the longest pattern.
- **Database**: SQLite with [GRDB](https://github.com/groue/GRDB.swift), in WAL mode so the app and the MCP server can open it at the same time. Every write goes through `RetoucheStore`, which enforces the transitions and keeps each remark's history.
- **Data folder**: `~/Library/Application Support/Retouche`, or `RETOUCHE_HOME` when set. Capture images live in `captures/<id>/`.

## Tests

On macOS:

```bash
cd Packages/RetoucheCore && swift test   # Xcode 16 or later
cd retouche-mcp && swift test            # Xcode 26.2 or later
```

The `retouche-mcp` tests include an end-to-end run: `retouche` files a remark, an MCP client starts `retouche-mcp` over stdio and takes the remark to `ready_for_review`, then `retouche` validates it.

On Linux, with Docker:

```bash
docker run --rm -v "$PWD":/work -w /work/Packages/RetoucheCore swift:6.1-noble \
  bash -c "apt-get update -qq && apt-get install -qq -y libsqlite3-dev > /dev/null && swift test"
docker run --rm -v "$PWD":/work -w /work/retouche-mcp swift:6.2-noble \
  bash -c "apt-get update -qq && apt-get install -qq -y libsqlite3-dev > /dev/null && swift test"
```

## License

[MIT](LICENSE)
