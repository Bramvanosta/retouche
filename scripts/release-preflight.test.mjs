// node --test "scripts/*.test.mjs"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { mkdtempSync, readFileSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { after, test } from "node:test"

import { preflight, publicKey, SETS } from "./release-preflight.mjs"

const KEY = "pUbLiCkEy="
const all = Object.values(SETS).flatMap((s) => s.names)
const has = (names) => Object.fromEntries(all.map((n) => [`HAS_${n}`, String(names.includes(n))]))

test("every set: signed, updates and tap on", () => {
  const r = preflight(has(all), { key: KEY })
  assert.deepEqual(r.outputs, { signed: "true", updates: "on", tap: "on" })
  assert.deepEqual(r.errors, [])
  assert.deepEqual(r.warnings, [])
})

test("no secret at all: an ad hoc draft, each missing set said", () => {
  const r = preflight(has([]), { key: KEY })
  assert.deepEqual(r.outputs, { signed: "false", updates: "off", tap: "off" })
  assert.deepEqual(r.errors, [])
  assert.equal(r.warnings.length, 3)
})

test("a partial set fails, naming what is missing", () => {
  const r = preflight(has(all.filter((n) => n !== "APPLE_API_KEY_P8")), { key: KEY })
  assert.deepEqual(r.errors, [
    `the Developer ID signature (with iCloud) and notarization of the app needs all of ${SETS.apple.names.join(", ")}, or none: missing APPLE_API_KEY_P8`,
  ])
})

test("without the Apple set, neither the feed nor the tap moves", () => {
  const r = preflight(has([...SETS.updater.names, ...SETS.tap.names]), { key: KEY })
  assert.deepEqual(r.outputs, { signed: "false", updates: "off", tap: "off" })
  assert.match(r.warnings.at(-1), /the release stays a draft/)
})

test("the updater key without a public key in Info.plist is refused", () => {
  const r = preflight(has(all), { key: "" })
  assert.match(r.errors[0], /no SUPublicEDKey/)
  assert.deepEqual(preflight(has(SETS.apple.names), { key: "" }).errors, [])
})

test("the public key is read from Info.plist", () => {
  assert.equal(publicKey(`<key>SUPublicEDKey</key>\n\t<string>${KEY}</string>`), KEY)
  assert.equal(publicKey("<key>SUPublicEDKey</key>\n\t<string></string>"), "")
  assert.equal(publicKey("<dict></dict>"), "")
  assert.equal(typeof publicKey(), "string")
})

const tmp = mkdtempSync(join(tmpdir(), "retouche-preflight-"))
after(() => rmSync(tmp, { recursive: true, force: true }))

test("the command appends its outputs, or fails with ::error::", () => {
  const out = join(tmp, "output")
  const run = (env) =>
    spawnSync(
      process.execPath,
      [join(import.meta.dirname, "release-preflight.mjs"), "--output", out],
      {
        encoding: "utf8",
        env: { PATH: process.env.PATH, ...env },
      },
    )
  const ok = run(has(SETS.apple.names))
  assert.equal(ok.status, 0, ok.stdout)
  assert.equal(readFileSync(out, "utf8"), "signed=true\nupdates=off\ntap=off\n")
  const bad = run(has(["APPLE_CERTIFICATE"]))
  assert.equal(bad.status, 1)
  assert.match(bad.stdout, /::error::.*missing APPLE_CERTIFICATE_PASSWORD/)
})
