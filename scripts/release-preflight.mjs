#!/usr/bin/env node
// Release pipeline: what the `release` environment holds, before anything is
// built. Each set of secrets is all or nothing: none and the release goes on
// without it (said); all and it is used; some and the run fails here, naming
// what is missing, rather than an hour later in the signing job.
//
//   node scripts/release-preflight.mjs --output "$GITHUB_OUTPUT"
//
// release.yml's `release` job runs it with each secret's presence only
// (`HAS_<NAME>: ${{ secrets.<NAME> != '' }}`), never a value. It prints
// `signed=true|false`, `updates=on|off` and `tap=on|off` for the jobs after it.
//
// Only a build signed with the Developer ID and notarized is published: without
// the Apple set the release stays a draft, signed ad hoc, and neither the update
// feed nor the Homebrew tap moves. Updates also need the public key in
// RetoucheApp/Retouche/Info.plist (SUPublicEDKey), which the app checks every
// update against.
import { appendFileSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

const REPO = join(import.meta.dirname, "..")
export const INFO_PLIST = join(REPO, "RetoucheApp", "Retouche", "Info.plist")

export const SETS = {
  apple: {
    what: "the Developer ID signature (with iCloud) and notarization of the app",
    without:
      "the app is signed ad hoc and not notarized: the release stays a draft, and nothing is published",
    names: [
      "APPLE_CERTIFICATE",
      "APPLE_CERTIFICATE_PASSWORD",
      "APPLE_SIGNING_IDENTITY",
      "APPLE_TEAM_ID",
      "APPLE_API_KEY",
      "APPLE_API_ISSUER",
      "APPLE_API_KEY_P8",
      "APPLE_PROVISIONING_PROFILE",
    ],
  },
  updater: {
    what: "the signature of the update archive",
    without: "the update is not signed and the app's feed does not move",
    names: ["SPARKLE_PRIVATE_KEY"],
  },
  tap: {
    what: "the Homebrew casks",
    without: "the Homebrew tap is not updated",
    names: ["HOMEBREW_TAP_DEPLOY_KEY"],
  },
}

/** The public EdDSA key the app trusts (SUPublicEDKey), or "" when there is none. */
export function publicKey(plist = readFileSync(INFO_PLIST, "utf8")) {
  return /<key>SUPublicEDKey<\/key>\s*<string>([^<]*)<\/string>/.exec(plist)?.[1].trim() ?? ""
}

/** `{ outputs, warnings, errors }` of the presences in `env` (HAS_<NAME> = "true" | "false"). */
export function preflight(env, { key = publicKey() } = {}) {
  const warnings = []
  const errors = []
  const complete = {}
  for (const [id, set] of Object.entries(SETS)) {
    const missing = set.names.filter((n) => env[`HAS_${n}`] !== "true")
    if (missing.length === 0) complete[id] = true
    else if (missing.length === set.names.length) {
      complete[id] = false
      warnings.push(`No ${set.names.join(", ")}: ${set.without}`)
    } else {
      errors.push(
        `${set.what} needs all of ${set.names.join(", ")}, or none: missing ${missing.join(", ")}`,
      )
    }
  }
  if (complete.updater && !key) {
    errors.push(
      "SPARKLE_PRIVATE_KEY is set but RetoucheApp/Retouche/Info.plist has no SUPublicEDKey: the app would trust no update (docs/releasing.md)",
    )
  }
  if (!complete.apple && (complete.updater || complete.tap)) {
    warnings.push("Without the Apple set, neither the feed nor the tap moves: the release stays a draft")
  }
  const signed = Boolean(complete.apple)
  const outputs = {
    signed: String(signed),
    updates: signed && complete.updater ? "on" : "off",
    tap: signed && complete.tap ? "on" : "off",
  }
  return { outputs, warnings, errors }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const at = process.argv.indexOf("--output")
  const file = at > 0 ? process.argv[at + 1] : undefined
  if (!file) {
    console.error("usage: release-preflight.mjs --output <file>")
    process.exit(1)
  }
  const { outputs, warnings, errors } = preflight(process.env)
  for (const w of warnings) console.log(`::warning::${w}`)
  for (const e of errors) console.log(`::error::${e}`)
  if (errors.length) process.exit(1)
  const lines = Object.entries(outputs).map(([k, v]) => `${k}=${v}\n`)
  appendFileSync(file, lines.join(""))
  process.stdout.write(lines.join(""))
}
