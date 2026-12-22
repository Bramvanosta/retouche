# Retouche

A macOS app for UI/UX review with Claude Code: capture a window, annotate it, file each remark under its project, and track it with Claude through an MCP server until you validate it.

*Retouche* is French for a small touch-up.

## Status

| Milestone | Status |
| --- | --- |
| 1. Core (`RetoucheCore`) | done |
| 2. Window capture | in review |
| 3. MCP server and Claude Code plugin | done |
| 4. Annotation editor | in review |
| 5. Review window | in review |
| 6. Releases and updates | in review |

The app lives in the menu bar: a shortcut captures the window in front, you point at what is wrong and write a note on each spot, and the review window follows each remark until you validate Claude's fix. The `retouche` command does the same from the terminal.

## Layout

```
Packages/RetoucheCore/   models, SQLite database, migrations, statuses and transitions, detection rules
RetoucheApp/             menu bar app: capture, annotation editor, review window (XcodeGen project)
retouche-mcp/            MCP server (retouche-mcp) and command-line tool (retouche)
extension/               browser extension: the element and the errors of the page captured (Chrome, Firefox and Safari)
plugin/                  Claude Code plugin: MCP server declaration and the /retouche commands
.claude-plugin/          marketplace, to install the plugin from this repository
```

## How it works

1. You file a remark: a screenshot of a window and a note. Each remark gets an ID such as `MA-12`, where `MA` is the project key.
2. In Claude Code, `/retouche` works through the open remarks of the current repository, or `/retouche MA-12` through one. For each remark, Claude sets it to `in_progress`, reads it with its images, fixes the code, and hands it over as `ready_for_review` with what changed and how to check it. When a remark is unclear, Claude asks instead (`needs_info`).
3. You check the fix in the real app, then validate the remark or reopen it with a comment. Only you can validate or discard a remark.

The app and the MCP server never talk to each other: both read and write the same SQLite database.

## Install

Download the DMG of the latest release from [GitHub releases](https://github.com/Bramvanosta/retouche/releases), open it and drag Retouche into Applications. You need macOS 15 or later, on Apple Silicon or Intel. Or, with Homebrew:

```bash
brew install --cask bramvanosta/tap/retouche
```

The app is signed with a Developer ID and notarized by Apple. From then on it updates itself: it checks once a day, and *Check for Updates…* in its menu checks now. The Claude Code plugin finds the MCP server inside the app, at `/Applications/Retouche.app/Contents/MacOS/retouche-mcp`, so installing the app in Applications is all the plugin needs. A Claude Code session left open while the app updates hands its calls to the new server by itself. Pre-releases come as `retouche@beta`, and a pre-release build is offered the next pre-release as well as releases.

To check a download: `gh attestation verify Retouche-<version>.dmg --repo Bramvanosta/retouche`.

## The app

### Build it

You need macOS 15 or later, Xcode 26.2 or later, and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`). The Xcode project is generated from `RetoucheApp/project.yml` and is not versioned.

Sign the app with your certificate, so macOS keeps the Screen Recording permission from one build to the next: copy `RetoucheApp/Config/Local.xcconfig.example` to `RetoucheApp/Config/Local.xcconfig` (ignored by git) and put your team ID in it. Without that file, the app is signed ad hoc: it builds, but you grant the permission again after every build.

```bash
xcodegen generate --spec RetoucheApp/project.yml
xcodebuild -project RetoucheApp/Retouche.xcodeproj -scheme Retouche -configuration Release \
  -derivedDataPath RetoucheApp/build build
```

Or open `RetoucheApp/Retouche.xcodeproj` in Xcode and run the Retouche scheme. The build also compiles `retouche-mcp` and puts it inside the app, in `Retouche.app/Contents/MacOS/retouche-mcp`: the first build takes a few minutes.

A local build has no iCloud sync, unless you sign it for iCloud: see [docs/icloud-sync.md](docs/icloud-sync.md#a-local-build-with-icloud).

Debug builds have a demo mode, to look at the editor, the review window, the settings or the menu without Screen Recording and without touching your data: see `RetoucheApp/Retouche/DemoMode.swift`.

Run it from the build folder: `/Applications` is for the release (see [Install](#install)), which updates itself. `scripts/build-app.sh` builds the app as CI and releases do (universal, signed ad hoc).

```bash
open RetoucheApp/build/Build/Products/Release/Retouche.app
```

### Use it

1. At first launch, Retouche asks for the Screen Recording permission: open System Settings, turn on Retouche, come back, and quit and reopen it if macOS asks.
2. Click the window to review, then press ⌃⌥R, or right-click the menu bar icon and choose New Remark. Retouche captures that window alone, without its shadow or the cursor, at the full resolution of its display. In Safari, Chrome, Edge, Brave and Arc, it also reads the page's URL; the first time, macOS asks whether Retouche may control the browser. Firefox and Zen give their URL only through the browser extension (below); without it, the capture keeps the window title.
3. The editor opens on the capture. Pick a rectangle, an arrow or a pin in its toolbar (⌘1, ⌘2, ⌘3) and draw on each spot that needs work: each shape is a numbered remark, whose note you write in the inspector on the right. Drag a shape to move it, its handles to resize it, Delete to remove it. The Context note gives the remarks a common context. Without any shape, that note is one remark on the whole window: capture, type, save.
4. The project is the one its detection rules point to, else the last one used. Pick another or create one if needed; Retouche then offers to remember a rule (the URL's host, or the app), so the next capture goes there by itself.
5. ⌘↩ saves, Esc cancels. The IDs of the new remarks show next to the menu bar icon for a moment.

**Hiding private data.** With the Hide tool (⌘4), drag over a name, an address or a key: a mosaic replaces it before the capture is saved. It is drawn from the area's average color, not from what it covers, so it cannot be undone, and Claude is told that it is not part of the interface. The window's title and the page's URL are still saved with the capture.

**Sorting.** A remark can say whether it is a bug or an impression, what it is about (layout, visual, text, interaction, performance, accessibility) and how urgent it is; none of it is required, and all of it can change later in the review window. Claude takes high priorities first, fixes a bug, and proposes options before changing anything for an impression.

**What happened before.** Turn on Keep the last 30 seconds in Settings, and a remark can show what led to it: a clip of the window for you, its key moments as images for Claude, and the steps (*Clicked “Save” (button)*, *Typed text*, *Pressed ⌘S*). The recording stays in memory, is forgotten when you change windows, and leaves out password managers; what you type is never recorded. Naming what you click and the keys you press takes the Accessibility permission; without it, clicks give their position. Hiding an area of the capture leaves the clip out, since it would show what you hid.

**On web pages.** With the browser extension (Safari, Chrome, Arc, Edge, Brave, Firefox, Zen), a remark says which element it points at: its selector, its React, Vue or Svelte component and its source file when the framework tells, and the errors in the console. Set it up in Settings → Browsers. It works on `localhost` and `.test` sites; its button in the browser adds another site. It sends nothing until you capture the page, only to Retouche on this Mac, and never the text of the page.

- *Safari* has the extension as soon as Retouche is installed: turn it on in Safari's settings, then allow it on the sites you work on. Safari only takes it from a signed app; for one you built without a certificate, turn on Allow unsigned extensions in Safari's Developer settings, each time Safari starts.
- *Chrome, Arc, Edge and Brave* load it from a folder that Settings shows.
- *Firefox* keeps only the extensions Mozilla has signed, and this one is not yet: load it from `about:debugging`, again after each restart. Zen does the same, unless you set `xpinstall.signatures.required` to `false` in `about:config`, which lets it install any unsigned extension.

**Before and after.** On a remark to review, Compare with Now captures the same window again, even in another Space, and shows it next to the capture. Validate or Reopen keeps it in the remark's history. Areas hidden on the capture are hidden on the new one too.

**Checklists.** `/retouche:checklist` in Claude Code reads a diff (a commit, a branch, or the work in progress) and writes what to check by hand. It shows up in the review window: each item passes, fails or is skipped, and after a failure the next capture becomes its remark.

**Adding to a remark.** Checking a fix that still does not work: capture the window, and in the editor choose Existing Remark. The capture, with what you draw on it, and your comment join that remark's history, and Reopen sends it back to Claude in the same step (for a question, it is your answer). A capture always starts as a new remark; once you choose Existing Remark, the one shown in the review window is already picked, when it belongs to the same project.

**From a phone or a tablet.** New Remark from Device, in the review window's + button or the menu bar menu, captures the screen of an iPhone or an iPad connected by its cable, or of an Android device with USB debugging on (it uses the `adb` you have). macOS asks for the Camera permission for an iPhone or an iPad: it covers their screens, and Retouche never uses the Mac's camera. An Android capture knows the app in front, so a project's rule can match it.

**From an image.** To review an app on a Mac without Retouche (an older macOS, say), take its screenshots there: ⇧⌘4, then Space, then click the window, with ⌥ held to leave the shadow out. Bring them over, and choose New Remark from Image in the review window's + button or the menu bar menu: each image opens in the editor in turn, at the size of the screen it was taken on.

For each remark with a shape, Retouche also writes what Claude reads first: the whole capture with this remark highlighted and the others faded (`focus-<n>.png`), and a close-up of the spot at full resolution (`crop-<n>.png`).

### Review

Click the menu bar icon to open the review window. Its + button adds a remark: from the window just behind it, an image or a device. A right-click (or a Control-click) on the icon opens the menu, for the settings and the rest; it starts with the remarks that wait for you, the latest first: choose one to open it.

Waiting for You lists Claude's questions and the fixes to check, in every project; each project lists its active remarks, its closed ones, or all. A remark shows its capture with its shape, its note, where it was taken, and its history: Claude's messages, the files changed and the commit. Under it, the actions its status allows:

| Status | Actions |
| --- | --- |
| To review | Validate, Reopen (with what still does not work), Discard |
| Question | Answer, Discard |
| To do, In progress | Discard (and Put Back for a remark left in progress) |
| Validated | Reopen |
| Discarded | Restore |

⌘↩ runs the first one. Comment adds to the history without changing the status. The search field filters the list by ID or note. Copy `/retouche MA-12`, in the toolbar, puts the command to paste in Claude Code on the clipboard. The window follows the database: what Claude does shows up within two seconds, and the number of remarks waiting for you shows next to the menu bar icon.

Settings holds the shortcut, opening at login, iCloud sync, and the projects: their name, repository folder and detection rules. Open Data Folder shows the database and the images.

### Export and import

To share remarks with a Mac on another iCloud account, on a USB key or by message: Export Remarks, in the menu bar menu, writes some projects or all of them to a single `.retouche` file, with their captures, remarks and history. On the other Mac, open it (Import Remarks, or a double-click in the Finder): Retouche lists what it holds and what is new there, then adds what that Mac lacks without changing anything it has. Its projects keep their name and rules, its remarks their number: an imported remark whose number is taken gets the next free one, and its history keeps its former ID. A remark both Macs have gets the history it lacks, and its status follows. Importing the same file twice changes nothing; nothing is ever deleted. A project can come in under another key, to keep it apart from an unrelated one with the same key.

**Sync with iCloud** (Settings → General) gives every Mac of your iCloud account the same remarks: capture on the Mac you test on, and Claude finds them on the Mac it works on; what it does comes back within seconds. The app must be open on both Macs. How it works and how it merges what two Macs did at once: [docs/icloud-sync.md](docs/icloud-sync.md).

The window to capture is chosen as soon as you press the shortcut: the app in front, then its front window of normal level. Retouche never captures its own windows.

## From the terminal

The server and the command-line tool also work without the app. You need macOS 15 or later and Xcode 26.2 or later (Swift 6.2.3), which the [MCP Swift SDK](https://github.com/modelcontextprotocol/swift-sdk) 1.0 requires.

Build the server and the command-line tool:

```bash
cd retouche-mcp && swift build -c release
```

Put `retouche-mcp` and `retouche` on your `PATH`, or call them by their full path, `retouche-mcp/.build/release/…`. Then, unless the app is installed in `/Applications`, tell the plugin where the server is, in your shell profile:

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
| `create_checklist` | What to check by hand after a change, for the user to go through in the review window. |
| `list_checklists` | The checklists, and what the user found for each item. |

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

The app's logic that does not need the screen lives in RetoucheCore and is tested there: choosing the window from a `CGWindowListCopyWindowInfo` list, the AppleScript for each browser, choosing the project, the editor's mouse handling (drawing, moving, resizing, removing shapes), the shapes' layout and close-up area, the focus and close-up images, the actions each status offers the user, saving a capture with its images. The rest of the app is checked by hand.

The `retouche-mcp` tests include an end-to-end run: `retouche` files a remark, an MCP client starts `retouche-mcp` over stdio and takes the remark to `ready_for_review`, then `retouche` validates it.

On Linux, with Docker:

```bash
docker run --rm -v "$PWD":/work -w /work/Packages/RetoucheCore swift:6.1-noble \
  bash -c "apt-get update -qq && apt-get install -qq -y libsqlite3-dev > /dev/null && swift test"
docker run --rm -v "$PWD":/work -w /work/retouche-mcp swift:6.2-noble \
  bash -c "apt-get update -qq && apt-get install -qq -y libsqlite3-dev > /dev/null && swift test"
```

## Releases and updates

A version tag builds the app on GitHub Actions without any secret, signs it with a Developer ID, notarizes it, and publishes it as a DMG, with an update for Sparkle and a Homebrew cask. [docs/releasing.md](docs/releasing.md) says how to release, which secrets the `release` environment needs, and what the workflow trusts. What changed in each version: [CHANGELOG.md](CHANGELOG.md).

## License

[MIT](LICENSE)
