---
name: checklist
description: Write a checklist of what the user should check by hand in their app after a change, from its diff, and add it to Retouche. Use when the user runs /retouche:checklist, or asks for a review checklist, a test plan to go through by hand, or what to check before merging or releasing.
argument-hint: "[commit, branch or range]"
allowed-tools: mcp__plugin_retouche_retouche__create_checklist, mcp__plugin_retouche_retouche__list_checklists, Bash(git diff:*), Bash(git log:*), Bash(git show:*), Bash(git status:*), Bash(git merge-base:*)
---

# Write a checklist from a diff

Change asked for: $ARGUMENTS

1. Find the diff. With a commit, a branch or a range above, use it. Without one: the uncommitted
   changes if there are any, else the current branch since it left the main one, else the last commit.
2. Read the diff, then the code around it: who uses what changed, which screens show it, which
   states it has (empty, loading, error, long texts, narrow window, dark mode, keyboard).
3. Call `create_checklist` with:
   - `title`: what changed, in a few words;
   - `source`: the commit, branch or range;
   - `items`: 3 to 12, the riskiest first. Each `text` is one thing that should be true, seen on
     screen by someone who has not read the code. `how` says where to go, what to do and what to
     expect. `url` opens the page, on the development server, when the project has one.

Leave out what tests already prove, and what the diff cannot have touched. If nothing in the diff
shows on screen, say so and create nothing.

At the end, tell the user in one line how many items there are and that they are in Retouche's
review window. Do not repeat them.
