#!/usr/bin/env node
// Release pipeline: the version of a build, from its tag.
//
//   node scripts/version.mjs v0.2.0        → version=0.2.0, build=20099, prerelease=false
//   node scripts/version.mjs v0.2.0-rc.1   → version=0.2.0-rc.1, build=20050, prerelease=true
//
// Prints `key=value` lines for $GITHUB_OUTPUT. Nothing is written to the
// repository: scripts/build-app.sh hands MARKETING_VERSION (the version) and
// CURRENT_PROJECT_VERSION (the build) to xcodebuild on its command line,
// which wins over Config/Base.xcconfig and Local.xcconfig.
//
// Sparkle decides what is newer by comparing CFBundleVersion, so the build
// number grows with the version: MAJOR * 1000000 + MINOR * 10000 + PATCH * 100,
// plus 1 to 49 for beta.1 to beta.49, 50 to 98 for rc.1 to rc.49, and 99 for
// the release itself. A tag of any other form stops the release.
import { fileURLToPath } from "node:url"

/** The repository the releases, the update feed and the casks live in. */
export const REPOSITORY = "Bramvanosta/retouche"
/** The fixed release whose asset is the appcast (scripts/appcast.mjs). */
export const FEED_TAG = "update-feed"
export const FEED_URL = `https://github.com/${REPOSITORY}/releases/download/${FEED_TAG}/appcast.xml`

const TAG = /^v(0|[1-9]\d*)\.(0|[1-9]\d?)\.(0|[1-9]\d?)(?:-(beta|rc)\.([1-9]\d?))?$/

/** `{ version, build, prerelease, channel }` of a tag; throws on a tag that is not one. */
export function parseTag(tag) {
  const m = TAG.exec(tag ?? "")
  if (!m) {
    throw new Error(
      `"${tag}" is not a release tag: vX.Y.Z or vX.Y.Z-beta.N / vX.Y.Z-rc.N (Y and Z below 100, N from 1 to 49)`,
    )
  }
  const [major, minor, patch] = [m[1], m[2], m[3]].map(Number)
  const kind = m[4]
  const n = m[5] ? Number(m[5]) : 0
  if (kind && n > 49) throw new Error(`"${tag}": a ${kind} number goes from 1 to 49`)
  const step = kind === "beta" ? n : kind === "rc" ? 49 + n : 99
  return {
    version: tag.slice(1),
    build: major * 1_000_000 + minor * 10_000 + patch * 100 + step,
    prerelease: Boolean(kind),
    // Sparkle's channel: a pre-release is only offered to pre-release builds.
    channel: kind ? "beta" : "",
  }
}

/** Semver precedence of two versions of the form above: negative when a < b. */
export function compareVersions(a, b) {
  return parseTag(`v${a}`).build - parseTag(`v${b}`).build
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  try {
    const { version, build, prerelease } = parseTag(process.argv[2])
    process.stdout.write(`version=${version}\nbuild=${build}\nprerelease=${prerelease}\n`)
  } catch (e) {
    // stderr: stdout goes to $GITHUB_OUTPUT.
    console.error(`::error::${e.message}`)
    process.exit(1)
  }
}
