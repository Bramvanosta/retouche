// node --test "scripts/*.test.mjs"
//
// scripts/sign-macos.mjs against stand-ins: codesign, xcrun (notarytool,
// stapler), hdiutil, spctl, ditto, xattr and lipo are fakes on a PATH that
// holds nothing else, so no real tool, keychain or Apple service is ever
// reached. The fakes answer as a good release would; each check is then shown
// to bite by making one fake answer otherwise.
import assert from "node:assert/strict"
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { after, test } from "node:test"

import { fakeBin } from "./fixtures/fake-tools.mjs"
import {
  dmgName,
  ENTITLEMENTS,
  entitlementKeys,
  hdiutil,
  NESTED,
  nestedCode,
  RELEASE_ENV,
  signRelease,
  updateArchiveName,
} from "./sign-macos.mjs"

const tmp = mkdtempSync(join(tmpdir(), "retouche-sign-macos-"))
after(() => rmSync(tmp, { recursive: true, force: true }))
let n = 0
const fresh = (name) => {
  const d = join(tmp, `${name}-${n++}`)
  mkdirSync(d, { recursive: true })
  return d
}

const MACHO = Buffer.from("cafebabe00000002", "hex")
const PLIST = `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key>
  <string>Retouche</string>
  <key>CFBundleIdentifier</key>
  <string>app.retouche.Retouche</string>
  <key>CFBundleShortVersionString</key>
  <string>0.5.0</string>
</dict></plist>
`
const SPARKLE = "Contents/Frameworks/Sparkle.framework"

/** An app laid out as Xcode lays Retouche out: its executable, retouche-mcp, Sparkle and its links. */
function fakeApp(dir) {
  const app = join(dir, "Retouche.app")
  const put = (rel, content = MACHO) => {
    mkdirSync(dirname(join(app, rel)), { recursive: true })
    writeFileSync(join(app, rel), content)
  }
  put("Contents/Info.plist", PLIST)
  put("Contents/MacOS/Retouche")
  put("Contents/Resources/AppIcon.icns", "icns")
  for (const item of NESTED) for (const code of item.code) put(code)
  put(`${SPARKLE}/Versions/B/Resources/Info.plist`, "<plist/>")
  symlinkSync("B", join(app, SPARKLE, "Versions", "Current"))
  symlinkSync("Versions/Current/Sparkle", join(app, SPARKLE, "Sparkle"))
  symlinkSync("Versions/Current/Autoupdate", join(app, SPARKLE, "Autoupdate"))
  return app
}

const ENTITLED = `<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>com.apple.security.automation.apple-events</key><true/></dict></plist>`

/**
 * The tools, answering as for a good release. FAKE_* in the environment make
 * one answer otherwise: FAKE_TEAM (codesign -dvv's team), FAKE_NOTARY (the
 * notarization status), FAKE_SPCTL (Gatekeeper's source), FAKE_VERIFY=fail,
 * FAKE_ENTITLEMENTS (what codesign -d --entitlements prints), FAKE_ARCHS
 * (what lipo says), FAKE_BUSY (how many hdiutil runs say "Resource busy"
 * first), FAKE_HDIUTIL_ERROR.
 */
function tools(dir) {
  return fakeBin(dir, {
    codesign: `
if (argv[0] === "--verify") process.exit(env.FAKE_VERIFY === "fail" ? 1 : 0)
if (argv[0] === "-dvv") {
  console.error("Authority=Developer ID Application: Test (" + (env.FAKE_TEAM || "TEAM123") + ")")
  console.error("TeamIdentifier=" + (env.FAKE_TEAM || "TEAM123"))
  console.error("CodeDirectory v=20500 size=1 flags=0x10000(runtime) hashes=1+1")
}
if (argv[0] === "-d" && argv[1] === "--entitlements") process.stdout.write(env.FAKE_ENTITLEMENTS ?? ${JSON.stringify(ENTITLED)})`,
    xcrun: `
if (argv[0] === "notarytool" && argv[1] === "submit") {
  console.log(JSON.stringify({ id: "sub-1", status: env.FAKE_NOTARY || "Accepted", message: "done" }))
} else if (argv[0] === "notarytool" && argv[1] === "log") console.log("{ \\"issues\\": [] }")`,
    hdiutil: `
const n = Number(fs.existsSync(state + "/busy") ? fs.readFileSync(state + "/busy", "utf8") : 0)
if (n < Number(env.FAKE_BUSY || 0)) { fs.writeFileSync(state + "/busy", String(n + 1)); console.error("hdiutil: create failed - Resource busy"); process.exit(1) }
if (env.FAKE_HDIUTIL_ERROR) { console.error(env.FAKE_HDIUTIL_ERROR); process.exit(1) }
if (argv[0] === "create") {
  const src = argv[argv.indexOf("-srcfolder") + 1]
  const entries = fs.readdirSync(src).sort().map((e) => e + (fs.lstatSync(path.join(src, e)).isSymbolicLink() ? " -> " + fs.readlinkSync(path.join(src, e)) : ""))
  fs.writeFileSync(state + "/dmg-content.json", JSON.stringify(entries))
  fs.writeFileSync(argv[argv.length - 1], "a dmg")
}`,
    spctl: `console.error(argv[argv.length - 1] + ": accepted\\nsource=" + (env.FAKE_SPCTL || "Notarized Developer ID"))`,
    ditto: `
if (argv[0] === "-c") fs.writeFileSync(argv[argv.length - 1], "a zip")
else fs.cpSync(argv[0], argv[1], { recursive: true, verbatimSymlinks: true })`,
    xattr: "",
    lipo: `console.log(env.FAKE_ARCHS || "x86_64 arm64")`,
  })
}

function releaseEnv(dir, fakes, extra = {}) {
  const key = join(dir, "AuthKey.p8")
  writeFileSync(key, "-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n", {
    mode: 0o600,
  })
  return {
    PATH: fakes.path(""),
    APPLE_SIGNING_IDENTITY: "Developer ID Application: Test (TEAM123)",
    APPLE_TEAM_ID: "TEAM123",
    APPLE_KEYCHAIN: join(dir, "retouche-signing.keychain-db"),
    APPLE_API_KEY: "KEYID123",
    APPLE_API_ISSUER: "issuer-uuid",
    APPLE_API_KEY_PATH: key,
    ...extra,
  }
}

const NO_WAIT = { retries: 3, delayMs: 0 }
const sign = (dir, env, more = {}) =>
  signRelease({
    app: fakeApp(dir),
    out: join(dir, "out"),
    version: "0.5.0",
    release: true,
    env,
    retry: NO_WAIT,
    ...more,
  })
const argvOf = (calls, tool, first) =>
  calls.filter((c) => c.tool === tool && (!first || c.argv[0] === first)).map((c) => c.argv)

test("a release: inside-out in Sparkle's order, the Developer ID from the job's keychain, hardened runtime, timestamp, the repository's entitlements", () => {
  const dir = fresh("release")
  const fakes = tools(dir)
  const { dmg } = sign(dir, releaseEnv(dir, fakes))
  const app = join(dir, "Retouche.app")
  const id = "Developer ID Application: Test (TEAM123)"
  const kc = join(dir, "retouche-signing.keychain-db")
  const base = ["--force", "--sign", id, "--options", "runtime", "--timestamp", "--keychain", kc]
  const x = (rel) => join(app, rel)
  assert.deepEqual(argvOf(fakes.calls(), "codesign", "--force"), [
    [...base, x(`${SPARKLE}/Versions/B/XPCServices/Installer.xpc`)],
    [
      ...base,
      "--preserve-metadata=entitlements",
      x(`${SPARKLE}/Versions/B/XPCServices/Downloader.xpc`),
    ],
    [...base, x(`${SPARKLE}/Versions/B/Autoupdate`)],
    [...base, x(`${SPARKLE}/Versions/B/Updater.app`)],
    [...base, x(SPARKLE)],
    [...base, "--identifier", "retouche-mcp", x("Contents/MacOS/retouche-mcp")],
    [...base, "--entitlements", ENTITLEMENTS, app],
    ["--force", "--sign", id, "--timestamp", "--keychain", kc, dmg],
  ])
  assert.deepEqual(argvOf(fakes.calls(), "xattr"), [["-cr", app]])
})

test("a release: the app notarized as a ditto zip with the API key (no password anywhere), stapled; the update archive from the stapled app; then the DMG", () => {
  const dir = fresh("notary")
  const fakes = tools(dir)
  const { dmg, archive } = sign(dir, releaseEnv(dir, fakes), { updateArchive: true })
  const app = join(dir, "Retouche.app")
  const zip = join(dir, "out", "Retouche-notarize.zip")
  assert.equal(archive, join(dir, "out", "Retouche-0.5.0.zip"))
  const creds = ["--key", join(dir, "AuthKey.p8"), "--key-id", "KEYID123", "--issuer", "issuer-uuid"]
  const flow = fakes
    .calls()
    .filter((c) => c.tool === "xcrun" || (c.tool === "ditto" && c.argv[0] === "-c"))
    .map((c) => c.argv)
  assert.deepEqual(flow, [
    ["-c", "-k", "--keepParent", app, zip],
    ["notarytool", "submit", zip, ...creds, "--wait", "--timeout", "2h", "--output-format", "json"],
    ["stapler", "staple", app],
    ["stapler", "validate", app],
    ["-c", "-k", "--sequesterRsrc", "--keepParent", app, archive],
    ["notarytool", "submit", dmg, ...creds, "--wait", "--timeout", "2h", "--output-format", "json"],
    ["stapler", "staple", dmg],
    ["stapler", "validate", dmg],
    ["stapler", "validate", app],
    ["stapler", "validate", dmg],
  ])
  assert.ok(!/password|APPLE_ID|-p\b/.test(JSON.stringify(fakes.calls())))
})

test("the DMG: made by hdiutil from the app and an Applications link, verified, named after the version", () => {
  const dir = fresh("dmg")
  const fakes = tools(dir)
  const { dmg } = sign(dir, releaseEnv(dir, fakes))
  assert.equal(dmg, join(dir, "out", dmgName("0.5.0")))
  assert.equal(dmgName("0.5.0-rc.1"), "Retouche-0.5.0-rc.1.dmg")
  assert.equal(updateArchiveName("0.5.0-rc.1"), "Retouche-0.5.0-rc.1.zip")
  const [create, verify] = argvOf(fakes.calls(), "hdiutil")
  assert.deepEqual(create, [
    "create",
    "-volname",
    "Retouche",
    "-srcfolder",
    join(dir, "out", "dmg-root"),
    "-fs",
    "HFS+",
    "-format",
    "UDZO",
    "-ov",
    dmg,
  ])
  assert.deepEqual(verify, ["verify", dmg])
  assert.deepEqual(JSON.parse(readFileSync(join(fakes.state, "dmg-content.json"), "utf8")), [
    "Applications -> /Applications",
    "Retouche.app",
  ])
})

test("the final checks: deep strict verify, the team on every signature, the entitlements, Gatekeeper's notarized source for app and DMG", () => {
  const dir = fresh("checks")
  const fakes = tools(dir)
  const { dmg } = sign(dir, releaseEnv(dir, fakes))
  const app = join(dir, "Retouche.app")
  const calls = fakes.calls()
  assert.equal(argvOf(calls, "codesign", "--verify").length, 2)
  assert.deepEqual(
    argvOf(calls, "codesign", "-dvv").map((a) => a[1]),
    [...NESTED.map((i) => join(app, i.path)), app, dmg],
  )
  assert.deepEqual(argvOf(calls, "codesign", "-d"), [["-d", "--entitlements", "-", "--xml", app]])
  assert.deepEqual(argvOf(calls, "spctl"), [
    ["--assess", "--type", "execute", "-vv", app],
    ["--assess", "--type", "open", "--context", "context:primary-signature", "-vv", dmg],
  ])
})

test("each check bites: another team, Gatekeeper without notarization, a failed verify, a refused notarization, other entitlements, one architecture", () => {
  const cases = [
    [
      { FAKE_TEAM: "OTHER" },
      /Installer\.xpc: not signed by team TEAM123[\s\S]*Retouche\.app: not signed by team TEAM123/,
    ],
    [
      { FAKE_SPCTL: "Developer ID" },
      /Gatekeeper does not accept the app as notarized[\s\S]*the DMG as notarized/,
    ],
    [{ FAKE_VERIFY: "fail" }, /codesign --verify failed/],
    [{ FAKE_NOTARY: "Invalid" }, /notarization of Retouche-notarize\.zip: Invalid/],
    [
      { FAKE_ENTITLEMENTS: "<plist><dict></dict></plist>" },
      /entitlements are none, not com\.apple\.security\.automation\.apple-events/,
    ],
    [{ FAKE_ARCHS: "arm64" }, /Contents\/MacOS\/Retouche is not universal: no x86_64/],
  ]
  for (const [extra, message] of cases) {
    const dir = fresh("bite")
    const fakes = tools(dir)
    assert.throws(() => sign(dir, releaseEnv(dir, fakes, extra)), message, JSON.stringify(extra))
    if (extra.FAKE_NOTARY) {
      assert.deepEqual(argvOf(fakes.calls(), "xcrun").at(-1).slice(0, 3), [
        "notarytool",
        "log",
        "sub-1",
      ])
      assert.equal(argvOf(fakes.calls(), "hdiutil").length, 0)
    }
    if (extra.FAKE_ARCHS) assert.equal(argvOf(fakes.calls(), "codesign").length, 0)
  }
})

test("an app of another version than the tag's is refused before anything is signed", () => {
  const dir = fresh("version")
  const fakes = tools(dir)
  assert.throws(
    () => sign(dir, releaseEnv(dir, fakes), { version: "0.6.0" }),
    /the app is version 0\.5\.0, not 0\.6\.0/,
  )
  assert.deepEqual(fakes.calls(), [])
})

test("a release without every APPLE_* name is refused before any tool runs, naming what is missing", () => {
  for (const name of RELEASE_ENV) {
    const dir = fresh("missing")
    const fakes = tools(dir)
    const env = releaseEnv(dir, fakes, { [name]: "" })
    assert.throws(() => sign(dir, env), new RegExp(`a release needs ${name} — nothing was signed`))
    assert.deepEqual(fakes.calls(), [])
  }
  const dir = fresh("nokey")
  const fakes = tools(dir)
  assert.throws(
    () => sign(dir, releaseEnv(dir, fakes, { APPLE_API_KEY_PATH: join(dir, "nope.p8") })),
    /names no file/,
  )
})

test("ad hoc (no Apple set): signed with `-`, no keychain, no timestamp, no notarization, an unsigned DMG", () => {
  const dir = fresh("adhoc")
  const fakes = tools(dir)
  sign(dir, { PATH: fakes.path("") }, { release: false })
  const app = join(dir, "Retouche.app")
  const signs = argvOf(fakes.calls(), "codesign", "--force")
  assert.equal(signs.length, NESTED.length + 1)
  assert.deepEqual(signs.at(-1), [
    "--force",
    "--sign",
    "-",
    "--options",
    "runtime",
    "--entitlements",
    ENTITLEMENTS,
    app,
  ])
  assert.ok(signs.every((a) => !a.includes("--timestamp") && !a.includes("--keychain")))
  assert.deepEqual(argvOf(fakes.calls(), "xcrun"), [])
  assert.deepEqual(argvOf(fakes.calls(), "spctl"), [])
  assert.deepEqual(argvOf(fakes.calls(), "xattr"), [])
})

test("hdiutil is tried again on Resource busy only, three times at most", () => {
  const busy = (times, extra = {}) => {
    const dir = fresh("busy")
    const fakes = tools(dir)
    const env = { PATH: fakes.path(""), FAKE_BUSY: String(times), ...extra }
    let error = null
    try {
      hdiutil(["create", "-srcfolder", dir, join(dir, "x.dmg")], { env, ...NO_WAIT })
    } catch (e) {
      error = e
    }
    return { error, runs: argvOf(fakes.calls(), "hdiutil").length }
  }
  assert.deepEqual(busy(0), { error: null, runs: 1 })
  assert.deepEqual(busy(3), { error: null, runs: 4 })
  const four = busy(4)
  assert.equal(four.runs, 4)
  assert.match(four.error.message, /Resource busy/)
  const other = busy(0, { FAKE_HDIUTIL_ERROR: "hdiutil: create failed - No space left on device" })
  assert.equal(other.runs, 1)
  assert.match(other.error.message, /No space left/)
})

test("the nested code: exactly NESTED's, links skipped; an unexpected binary or a missing one is refused", () => {
  const dir = fresh("nested")
  const app = fakeApp(dir)
  assert.deepEqual(
    nestedCode(app).map((i) => i.path),
    NESTED.map((i) => join(app, i.path)),
  )
  writeFileSync(join(app, "Contents", "Resources", "helper"), MACHO)
  assert.throws(() => nestedCode(app), /unexpected code: Contents\/Resources\/helper/)
  rmSync(join(app, "Contents", "Resources", "helper"))
  rmSync(join(app, "Contents", "MacOS", "retouche-mcp"))
  assert.throws(() => nestedCode(app), /missing: Contents\/MacOS\/retouche-mcp/)
})

test("the repository's entitlements: Apple events, nothing else", () => {
  assert.deepEqual(entitlementKeys(readFileSync(ENTITLEMENTS, "utf8")), [
    "com.apple.security.automation.apple-events",
  ])
})
