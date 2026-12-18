# Changelog

What changed in each release of Retouche. The release workflow reads it (docs/releasing.md): the paragraph right under a version's heading is the summary that the GitHub release and the app's update window show, so write it for someone about to install. Before tagging `vX.Y.Z`, rename *Unreleased* to `## [X.Y.Z] - <date>` and write that paragraph. A pre-release (`vX.Y.Z-rc.N`) needs no section of its own.

<!-- Sections: Added, Changed, Fixed, Removed. Bold the lead of each bullet: without a summary paragraph, the update window lists those leads. -->

## [Unreleased]

### Added

- **Window capture from the menu bar.** A shortcut captures the window in front, and a panel files a note on it under the right project.
- **An MCP server and a Claude Code plugin.** `/retouche` works through the open remarks of a repository and hands each fix back for review.
- **Releases and updates.** The app ships as a signed and notarized DMG from GitHub releases, and updates itself with Sparkle.
