---
name: retouche
description: Work through the user's Retouche review remarks (UI/UX feedback taken on screenshots, with IDs such as MA-12), fix each one and hand it back for the user to check. Use when the user runs /retouche, mentions a remark ID such as MA-12, or asks to handle their Retouche feedback.
argument-hint: "[remark ID]"
allowed-tools: mcp__plugin_retouche_retouche__list_projects, mcp__plugin_retouche_retouche__list_remarks, mcp__plugin_retouche_retouche__get_remark, mcp__plugin_retouche_retouche__set_status, mcp__plugin_retouche_retouche__add_comment
---

# Work on Retouche remarks

Remark asked for: $ARGUMENTS

With a remark ID such as MA-12 above, work on that remark only. Without one, work on every
open remark of this project: call `list_remarks`, then take the remarks one by one, in its order:
high priorities first, then the oldest.

If `list_remarks` finds no project for this repository, tell the user to add a `.retouche.json`
file at the root of the repository, such as `{"project": "MA"}`, and stop.

For each remark, in this order:

1. `set_status` to `in_progress`, then `get_remark`.
2. Look at the close-up first, then the whole capture. `shape.px` gives the spot on the
   capture, in pixels. A remark the user reopened after checking a fix may come with captures
   they attached (`attachment` in the history, after the remark's own images): read the history,
   then look at the latest one, which shows what still does not work.
3. Find the code: the texts visible on the capture, the route in the URL, the name of the screen.
4. Fix it. Then check it when you can: tests, build, and for a web page a screenshot with
   Playwright.
5. `set_status` to `ready_for_review`, with:
   - `message` in two parts: what changed, then how to check it;
   - `files`: the files you changed;
   - `commit`, if you committed the fix.

If its `nature` is `impression`, something feels off to the user rather than broken: unless the
note says what to do, change nothing yet and propose options, as below. A `bug` is to be fixed.

If the remark is ambiguous, or a matter of taste without a clear direction, do not guess:
`set_status` to `needs_info` with one precise question and two or three options, then go on with
the next remark.

If you cannot fix it, `set_status` to `open` with the reason.

Never try to validate or discard a remark: only the user does, after checking the fix.

At the end, give a short summary: the remarks handed over for review, the questions asked, the
remarks handed back.
