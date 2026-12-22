// node --test "scripts/*.test.mjs"
//
// scripts/sign-macos.mjs against stand-ins: codesign, xcrun (notarytool,
// stapler), hdiutil, spctl, ditto, xattr and lipo are fakes on a PATH that
// holds nothing else, so no real tool, keychain or Apple service is ever
// reached. The fakes answer as a good release would; each check is then shown
// to bite by making one fake answer otherwise.
import assert from "node:assert/strict"
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { after, test } from "node:test"

import { fakeBin } from "./fixtures/fake-tools.mjs"
import {
  canonical,
  dmgName,
  ENTITLEMENTS,
  hdiutil,
  NESTED,
  nestedCode,
  parsePlist,
  PROFILE,
  profileOf,
  profileProblems,
  RELEASE_ENTITLEMENTS,
  RELEASE_ENV,
  renderEntitlements,
  SAFARI_ENTITLEMENTS,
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

/** A Developer ID profile as the portal makes it for the app: its property list inside a signed message. */
const profileXml = (o = {}) => {
  const team = o.team ?? "TEAM123"
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>ExpirationDate</key><date>${o.expires ?? "2044-12-15T09:17:33Z"}</date>
  ${o.allDevices === false ? "" : "<key>ProvisionsAllDevices</key><true/>"}
  <key>TeamIdentifier</key><array><string>${team}</string></array>
  <key>Entitlements</key><dict>
    <key>com.apple.application-identifier</key><string>${team}.${o.bundle ?? "app.retouche.Retouche"}</string>
    <key>com.apple.developer.aps-environment</key><string>${o.aps ?? "production"}</string>
    <key>com.apple.developer.icloud-container-environment</key><string>Production</string>
    <key>com.apple.developer.icloud-container-identifiers</key>
    <array>${o.noContainer ? "" : "<string>iCloud.app.retouche.Retouche</string>"}</array>
    <key>com.apple.developer.icloud-services</key><string>*</string>
    <key>com.apple.developer.team-identifier</key><string>${team}</string>
    <key>keychain-access-groups</key><array><string>${team}.*</string></array>
  </dict>
</dict></plist>
`
}
function fakeProfile(dir, o) {
  const path = join(dir, "Retouche.provisionprofile")
  const cms = (bytes) => Buffer.from(bytes)
  writeFileSync(path, Buffer.concat([cms([0x30, 0x80, 0x06, 0x09]), Buffer.from(profileXml(o)), cms([0xa0, 0x82, 0x00])]))
  return path
}

/**
 * The tools, answering as for a good release. FAKE_* in the environment make
 * one answer otherwise: FAKE_TEAM (codesign -dvv's team), FAKE_NOTARY (the
 * notarization status), FAKE_SPCTL (Gatekeeper's source), FAKE_VERIFY=fail,
 * FAKE_ENTITLEMENTS (what codesign -d --entitlements prints, otherwise the
 * entitlements that code was signed with), FAKE_ARCHS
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
if (argv[0] === "--force" && argv.includes("--entitlements"))
  fs.copyFileSync(argv[argv.indexOf("--entitlements") + 1], state + "/" + path.basename(argv.at(-1)) + ".xml")
if (argv[0] === "-d" && argv[1] === "--entitlements")
  process.stdout.write(env.FAKE_ENTITLEMENTS ?? fs.readFileSync(state + "/" + path.basename(argv.at(-1)) + ".xml", "utf8"))`,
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
    APPLE_PROVISIONING_PROFILE_PATH: fakeProfile(dir),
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

/** The entitlements file the app was signed with: the release's, rendered. */
const appEntitlements = (calls, app) => {
  const argv = argvOf(calls, "codesign", "--force").find((a) => a.at(-1) === app)
  return argv[argv.indexOf("--entitlements") + 1]
}

test("a release: inside-out in Sparkle's order, the Developer ID from the job's keychain, hardened runtime, timestamp, the release's entitlements with the team's ID, the profile embedded", () => {
  const dir = fresh("release")
  const fakes = tools(dir)
  const env = releaseEnv(dir, fakes)
  const { dmg } = sign(dir, env)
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
    [...base, "--entitlements", SAFARI_ENTITLEMENTS, x("Contents/PlugIns/RetoucheSafari.appex")],
    [...base, "--entitlements", appEntitlements(fakes.calls(), app), app],
    ["--force", "--sign", id, "--timestamp", "--keychain", kc, dmg],
  ])
  assert.deepEqual(argvOf(fakes.calls(), "xattr"), [["-cr", app]])
  const signed = readFileSync(appEntitlements(fakes.calls(), app), "utf8")
  assert.ok(!signed.includes("$("))
  assert.equal(
    canonical(parsePlist(signed)),
    canonical(parsePlist(readFileSync(RELEASE_ENTITLEMENTS, "utf8").replaceAll("$(TEAM_ID)", "TEAM123"))),
  )
  assert.deepEqual(readFileSync(join(app, PROFILE)), readFileSync(env.APPLE_PROVISIONING_PROFILE_PATH))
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
  assert.deepEqual(
    argvOf(calls, "codesign", "-d"),
    [app, join(app, "Contents/PlugIns/RetoucheSafari.appex")].map((p) => ["-d", "--entitlements", "-", "--xml", p]),
  )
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
      /the app's entitlements are none, not com\.apple\.application-identifier, .*com\.apple\.security\.automation\.apple-events[\s\S]*the RetoucheSafari\.appex's entitlements are none, not com\.apple\.security\.app-sandbox/,
    ],
    [
      {
        FAKE_ENTITLEMENTS: readFileSync(RELEASE_ENTITLEMENTS, "utf8")
          .replaceAll("$(TEAM_ID)", "TEAM123")
          .replace("<string>production</string>", "<string>development</string>"),
      },
      /entitlements are \{.*"development".*\}, not \{.*"production".*\}/,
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
  for (const name of ["APPLE_API_KEY_PATH", "APPLE_PROVISIONING_PROFILE_PATH"]) {
    const dir = fresh("nofile")
    const fakes = tools(dir)
    assert.throws(
      () => sign(dir, releaseEnv(dir, fakes, { [name]: join(dir, "nope") })),
      new RegExp(`${name} names no file`),
    )
    assert.deepEqual(fakes.calls(), [])
  }
})

test("a profile that cannot sign the release is refused before any tool runs, saying why without a team ID", () => {
  const cases = [
    [{ team: "OTHER77" }, /it is another team's than APPLE_TEAM_ID/],
    [{ allDevices: false }, /it is not a Developer ID profile/],
    [{ expires: "2020-01-01T00:00:00Z" }, /it expired on 2020-01-01T00:00:00Z/],
    [{ bundle: "app.other" }, /it is not app\.retouche\.Retouche's/],
    [{ noContainer: true }, /it does not allow com\.apple\.developer\.icloud-container-identifiers/],
    [{ aps: "development" }, /it does not allow com\.apple\.developer\.aps-environment/],
  ]
  for (const [profile, message] of cases) {
    const dir = fresh("profile")
    const fakes = tools(dir)
    const env = releaseEnv(dir, fakes, { APPLE_PROVISIONING_PROFILE_PATH: fakeProfile(fresh("p"), profile) })
    assert.throws(() => sign(dir, env), message, JSON.stringify(profile))
    assert.deepEqual(argvOf(fakes.calls(), "codesign"), [], JSON.stringify(profile))
    if (profile.team) assert.throws(() => sign(fresh("profile"), env), (e) => !e.message.includes("OTHER77"))
  }
  const dir = fresh("notprofile")
  const fakes = tools(dir)
  writeFileSync(join(dir, "junk"), "not a profile")
  assert.throws(
    () => sign(dir, releaseEnv(dir, fakes, { APPLE_PROVISIONING_PROFILE_PATH: join(dir, "junk") })),
    /junk: not a provisioning profile/,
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
  assert.ok(!existsSync(join(app, PROFILE)))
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

test("the repository's entitlements: an ad hoc build's, Apple events and the camera only; a release's, a local iCloud build's on the production environment, with the team's identifiers", () => {
  const read = (file) => parsePlist(readFileSync(file, "utf8"))
  assert.deepEqual(read(ENTITLEMENTS), {
    "com.apple.security.automation.apple-events": true,
    "com.apple.security.device.camera": true,
  })
  const local = read(join(dirname(ENTITLEMENTS), "Retouche-iCloud.entitlements"))
  assert.equal(
    canonical(read(RELEASE_ENTITLEMENTS)),
    canonical({
      ...local,
      "com.apple.developer.aps-environment": "production",
      "com.apple.developer.icloud-container-environment": "Production",
      "com.apple.application-identifier": "$(TEAM_ID).app.retouche.Retouche",
      "com.apple.developer.team-identifier": "$(TEAM_ID)",
    }),
  )
  assert.equal(local["com.apple.developer.aps-environment"], "development")
  assert.throws(() => renderEntitlements("TEAM 123"), /APPLE_TEAM_ID is not a team ID/)
})

test("property lists: dicts, arrays, strings with entities, booleans, integers, dates, data; a profile's, read from its signed message", () => {
  assert.deepEqual(
    parsePlist(`<?xml version="1.0"?><!DOCTYPE plist><plist version="1.0"><dict>
      <!-- a comment --><key>a &amp; b</key><array><string>x&lt;y</string><string/><true/><false/></array>
      <key>n</key><integer>42</integer><key>d</key><date>2044-12-15T09:17:33Z</date>
      <key>bytes</key><data>
        AAEC
      </data><key>empty</key><dict/><key>none</key><array/><key>s</key><string></string>
    </dict></plist>`),
    {
      "a & b": ["x<y", "", true, false],
      n: 42,
      d: "2044-12-15T09:17:33Z",
      bytes: "AAEC",
      empty: {},
      none: [],
      s: "",
    },
  )
  assert.throws(() => parsePlist("<dict></dict>"), /no <plist>/)
  assert.throws(() => parsePlist("<plist><dict><string>x</string></dict></plist>"), /a dict without <key>/)
  const profile = profileOf(fakeProfile(fresh("read")))
  assert.equal(profile.TeamIdentifier[0], "TEAM123")
  assert.deepEqual(
    profileProblems(profile, {
      team: "TEAM123",
      bundleId: "app.retouche.Retouche",
      entitlements: renderEntitlements("TEAM123").entitlements,
    }),
    [],
  )
})
