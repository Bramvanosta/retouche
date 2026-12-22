# Changelog

What changed in each release of Retouche. The release workflow reads it (docs/releasing.md): the paragraph right under a version's heading is the summary that the GitHub release and the app's update window show, so write it for someone about to install. Before tagging `vX.Y.Z`, rename *Unreleased* to `## [X.Y.Z] - <date>` and write that paragraph. A pre-release (`vX.Y.Z-rc.N`) needs no section of its own.

<!-- Sections: Added, Changed, Fixed, Removed. Bold the lead of each bullet: without a summary paragraph, the update window lists those leads. -->

## [Unreleased]

### Added

- **Window capture from the menu bar.** A shortcut captures the window in front and files it under the right project.
- **An annotation editor.** Rectangles, arrows and pins on the capture, each one a numbered remark with its own note; Claude gets a close-up of each spot.
- **A review window.** A click on the menu bar icon opens it, a right-click opens the menu. What waits for you, each project's remarks with Claude's messages and changes, and the buttons to validate, reopen, answer or discard; its + button adds a remark from the window behind it, an image or a device.
- **An MCP server and a Claude Code plugin.** `/retouche` works through the open remarks of a repository and hands each fix back for review. A session left open keeps working when the app updates itself.
- **A Mac app by the book.** An icon for macOS 26 (a captured window, its red frame and numbered badge, on blue) and a menu bar glyph; window toolbars, an inspector and grouped forms; settings in toolbar tabs; the remarks that wait for you at the top of the menu.
- **iCloud sync.** Every Mac of your iCloud account has the same remarks: capture on the Mac you test on, and Claude finds them on the Mac it works on, then hands its fixes back within seconds. Turn it on in Settings → General.
- **Bugs and impressions, categories, priorities.** Sort a remark in the editor or later in the review window. Claude takes high priorities first, and proposes options for an impression before changing the code.
- **Hiding private data.** The Hide tool covers an area of the capture for good, before anything is saved, sent to iCloud or shown to Claude.
- **Before and after.** While checking a fix, Compare with Now shows the window as it is next to the capture; validating or reopening keeps both.
- **Checklists from a diff.** `/retouche:checklist` has Claude write what to check by hand after a change; go through it in the review window, and turn a failure into a remark.
- **The last 30 seconds, and the steps.** Off until you turn it on in Settings: a remark can come with a clip of what led to it and the steps to reproduce it, for you and for Claude. Never what you type.
- **A browser extension.** On a web page, a remark tells Claude the selector, the component and the source file of what it points at, and the console's errors. For Safari, Chrome, Arc, Edge, Brave, Firefox and Zen, from Settings → Browsers. In Firefox and Zen, it also gives the page's URL, so the capture finds its project.
- **Captures added to a remark.** Checking a fix, a capture can go to the remark it is about, with what you draw on it and a comment, and reopen it in the same step; Claude sees it with the remark.
- **Remarks from a phone or a tablet.** Capture the screen of an iPhone, an iPad or an Android device connected by cable.
- **Remarks from images.** New Remark from Image opens screenshots taken elsewhere in the editor, one after the other: the way to review an app on a Mac that cannot run Retouche.
- **Export and import.** Export Remarks writes projects to a `.retouche` file; importing it on another Mac adds what that Mac lacks and overwrites nothing. For Macs on different iCloud accounts.
- **Deleting a project.** Settings → Projects deletes a project with its captures, remarks and history, on every Mac it syncs with; its key can serve again.
- **Releases and updates.** The app ships as a signed and notarized DMG from GitHub releases, and updates itself with Sparkle.
