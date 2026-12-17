# Retouche

A macOS app for UI/UX review with Claude Code: capture a window, annotate it, file each remark under its project, and track it with Claude through an MCP server until you validate it.

*Retouche* is French for a small touch-up.

## Status

| Milestone | Status |
| --- | --- |
| 1. Core (`RetoucheCore`) | done |
| 2. Window capture | to do |
| 3. MCP server and Claude Code plugin | to do |
| 4. Annotation editor | to do |
| 5. Review window | to do |

## Layout

```
Packages/RetoucheCore/   models, SQLite database, migrations, statuses and transitions, detection rules
RetoucheApp/             macOS app (milestone 2)
retouche-mcp/            MCP server (milestone 3)
plugin/                  Claude Code plugin (milestone 3)
```

## RetoucheCore

- **Statuses**: `open`, `in_progress`, `needs_info`, `ready_for_review`, `validated`, `discarded`. The allowed transitions live in `Transitions.swift`; Claude can neither validate nor discard a remark.
- **Detection rules**: by URL (`localhost:3000/*`), by app (`com.example.myapp`) or by window title (regular expression). When several projects match, the most specific rule wins: URL, then title, then app; for the same type, the longest pattern.
- **Database**: SQLite with [GRDB](https://github.com/groue/GRDB.swift), in WAL mode so the app and the MCP server can open it at the same time. Every write goes through `RetoucheStore`, which enforces the transitions and keeps each remark's history.
- **Data folder**: `~/Library/Application Support/Retouche`, or `RETOUCHE_HOME` when set.

## Tests

On macOS, with Xcode 16 or later:

```bash
cd Packages/RetoucheCore && swift test
```

On Linux, with Docker:

```bash
docker run --rm -v "$PWD":/work -w /work/Packages/RetoucheCore swift:6.1-noble \
  bash -c "apt-get update -qq && apt-get install -qq -y libsqlite3-dev > /dev/null && swift test"
```
