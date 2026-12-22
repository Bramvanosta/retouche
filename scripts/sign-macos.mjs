#!/usr/bin/env node
// Release pipeline: from the app release.yml's `build` job made (universal,
// signed ad hoc) to what a release ships.
//
//   node scripts/sign-macos.mjs --app <dir>/Retouche.app --out <dir> --version <version>
//        [--release] [--update-archive]
//
// release.yml's `sign` job runs it on a fresh runner that installs no
// dependency: its imports are Node.js built-ins, nothing else (a test walks
// them), and it runs only the system's tools (codesign, xcrun, hdiutil, spctl,
// ditto, xattr, lipo). Nothing of the app it was handed ever runs.
//
// - `--release`: every piece of code signed inside-out with the Developer ID
//   (APPLE_SIGNING_IDENTITY, from the job's temporary keychain APPLE_KEYCHAIN),
//   the hardened runtime and a secure timestamp; the app with the entitlements
//   of RetoucheApp/Retouche/Retouche-DeveloperID.entitlements, read from this
//   checkout, not from the build, with the team's ID (APPLE_TEAM_ID) where it
//   says $(TEAM_ID). iCloud needs them, and the Developer ID provisioning
//   profile that allows them (APPLE_PROVISIONING_PROFILE_PATH), embedded once
//   checked against the team, the app and these entitlements. Then verified;
//   notarized as a ditto zip with an App Store
//   Connect API key (APPLE_API_KEY, APPLE_API_ISSUER, the .p8 at
//   APPLE_API_KEY_PATH) and stapled. Then the DMG, signed, notarized and
//   stapled, and the checks: codesign --verify --deep --strict, Gatekeeper
//   (`source=Notarized Developer ID`), both tickets, APPLE_TEAM_ID and the
//   hardened runtime on every signature, the app's entitlements and profile.
//   Without it: signed ad hoc with RetoucheApp/Retouche/Retouche.entitlements
//   (no iCloud, which an ad hoc signature cannot have), and an unsigned DMG.
// - `--update-archive`: Retouche-<version>.zip, the archive Sparkle installs,
//   made from the app as it ships (stapled, in a release) the way Sparkle
//   asks (`ditto -c -k --sequesterRsrc --keepParent`). Its EdDSA signature is
//   scripts/sparkle-eddsa.mjs's, in a step of its own.
//
// The code the app carries is known (NESTED): retouche-mcp, the Safari extension
// with its own entitlements, and Sparkle's framework with its helpers, signed in
// the order Sparkle's documentation gives. Any other Mach-O file in the app, or one of these missing, stops
// the signature rather than shipping code nobody signed on purpose.
import { spawnSync } from "node:child_process"
import {
  closeSync,
  copyFileSync,
  existsSync,
  lstatSync,
  mkdirSync,
  mkdtempSync,
  openSync,
  readdirSync,
  readFileSync,
  readSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs"
import { tmpdir } from "node:os"
import { basename, dirname, join, relative, resolve } from "node:path"
import { fileURLToPath } from "node:url"

const REPO = join(dirname(fileURLToPath(import.meta.url)), "..")
export const PRODUCT = "Retouche"
/** The entitlements of an ad hoc build. */
export const ENTITLEMENTS = join(REPO, "RetoucheApp", "Retouche", "Retouche.entitlements")
/** The entitlements of a release, with $(TEAM_ID) for the team's ID. */
export const RELEASE_ENTITLEMENTS = join(
  REPO,
  "RetoucheApp",
  "Retouche",
  "Retouche-DeveloperID.entitlements",
)
/** The entitlements of the Safari extension, in a release or not: its sandbox. */
export const SAFARI_ENTITLEMENTS = join(REPO, "RetoucheApp", "RetoucheSafari", "RetoucheSafari.entitlements")
/** Where a release carries its provisioning profile. */
export const PROFILE = "Contents/embedded.provisionprofile"
/** Notarization waits this long for Apple's answer, per submission. */
const NOTARY_TIMEOUT = "2h"
/** The architectures every binary of the app carries: a universal app. */
export const ARCHS = ["arm64", "x86_64"]
/** The APPLE_* names a release needs. */
export const RELEASE_ENV = [
  "APPLE_SIGNING_IDENTITY",
  "APPLE_TEAM_ID",
  "APPLE_KEYCHAIN",
  "APPLE_API_KEY",
  "APPLE_API_ISSUER",
  "APPLE_API_KEY_PATH",
  "APPLE_PROVISIONING_PROFILE_PATH",
]

const SPARKLE = "Contents/Frameworks/Sparkle.framework"
/**
 * The code nested in the app, in the order it is signed: each item's path
 * (relative to the app), the Mach-O files its signature covers, and how.
 * Sparkle's order is its documentation's ("Sandboxing and Code Signing").
 */
export const NESTED = [
  {
    path: `${SPARKLE}/Versions/B/XPCServices/Installer.xpc`,
    code: [`${SPARKLE}/Versions/B/XPCServices/Installer.xpc/Contents/MacOS/Installer`],
  },
  {
    path: `${SPARKLE}/Versions/B/XPCServices/Downloader.xpc`,
    code: [`${SPARKLE}/Versions/B/XPCServices/Downloader.xpc/Contents/MacOS/Downloader`],
    preserveEntitlements: true,
  },
  { path: `${SPARKLE}/Versions/B/Autoupdate`, code: [`${SPARKLE}/Versions/B/Autoupdate`] },
  {
    path: `${SPARKLE}/Versions/B/Updater.app`,
    code: [`${SPARKLE}/Versions/B/Updater.app/Contents/MacOS/Updater`],
  },
  { path: SPARKLE, code: [`${SPARKLE}/Versions/B/Sparkle`] },
  {
    path: "Contents/MacOS/retouche-mcp",
    code: ["Contents/MacOS/retouche-mcp"],
    identifier: "retouche-mcp",
  },
  {
    path: "Contents/PlugIns/RetoucheSafari.appex",
    code: ["Contents/PlugIns/RetoucheSafari.appex/Contents/MacOS/RetoucheSafari"],
    entitlements: SAFARI_ENTITLEMENTS,
  },
]

export class SignError extends Error {}

export const dmgName = (version) => `${PRODUCT}-${version}.dmg`
export const updateArchiveName = (version) => `${PRODUCT}-${version}.zip`

/** A tool of the system through PATH; throws with what it said unless `ok` accepts the result. */
export function run(cmd, args, { env = process.env, ok = (r) => r.status === 0, input } = {}) {
  const r = spawnSync(cmd, args, { encoding: "utf8", env, input, maxBuffer: 64 * 1024 * 1024 })
  if (r.error) throw new SignError(`${cmd}: ${r.error.message}`)
  if (!ok(r)) {
    const said = `${r.stdout ?? ""}${r.stderr ?? ""}`.trim().split("\n").slice(-8).join("\n  ")
    throw new SignError(`${cmd} ${args[0]} failed (exit ${r.status}):\n  ${said}`)
  }
  return r
}

const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms)

/** hdiutil, tried again up to `retries` times when, and only when, it says "Resource busy". */
export function hdiutil(args, { env = process.env, retries = 3, delayMs = 5000 } = {}) {
  for (let attempt = 0; ; attempt++) {
    const r = spawnSync("hdiutil", args, { encoding: "utf8", env })
    if (r.error) throw new SignError(`hdiutil: ${r.error.message}`)
    if (r.status === 0) return r
    const said = `${r.stdout ?? ""}${r.stderr ?? ""}`
    if (!/Resource busy/.test(said) || attempt >= retries) {
      throw new SignError(
        `hdiutil ${args[0]} failed (exit ${r.status}):\n  ${said.trim().split("\n").slice(-8).join("\n  ")}`,
      )
    }
    console.error(
      `sign-macos: hdiutil ${args[0]}: Resource busy, trying again (${attempt + 1}/${retries})`,
    )
    sleep(delayMs)
  }
}

/** A key of the app's Info.plist (Xcode writes it as XML). */
export function plistValue(app, key) {
  const xml = readFileSync(join(app, "Contents", "Info.plist"), "utf8")
  const m = new RegExp(`<key>${key}</key>\\s*<string>([^<]*)</string>`).exec(xml)
  if (!m) throw new SignError(`${basename(app)}: no ${key} in Contents/Info.plist`)
  return m[1]
}

const ENTITIES = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'" }

/**
 * A property list's XML as values: a dict as an object, an array, a string,
 * true and false, an integer as a number, a date or data as its text.
 */
export function parsePlist(xml) {
  const tokens =
    xml.replace(/<\?xml[^>]*\?>|<!DOCTYPE[^>]*>|<!--[\s\S]*?-->/g, "").match(/<[^>]+>|[^<]+/g) ?? []
  let i = 0
  const blank = () => {
    while (i < tokens.length && !tokens[i].startsWith("<") && !tokens[i].trim()) i++
  }
  const text = (close) => {
    let t = ""
    while (i < tokens.length && tokens[i] !== close) t += tokens[i++]
    if (tokens[i++] !== close) throw new SignError(`not a property list: no ${close}`)
    return t.replace(/&(amp|lt|gt|quot|apos);/g, (_, e) => ENTITIES[e])
  }
  const value = () => {
    blank()
    const tag = tokens[i++]
    switch (tag) {
      case "<true/>":
        return true
      case "<false/>":
        return false
      case "<string/>":
        return ""
      case "<array/>":
        return []
      case "<dict/>":
        return {}
      case "<string>":
        return text("</string>")
      case "<integer>":
        return Number(text("</integer>"))
      case "<date>":
        return text("</date>")
      case "<data>":
        return text("</data>").replace(/\s/g, "")
      case "<array>": {
        const items = []
        for (blank(); tokens[i] !== "</array>"; blank()) {
          if (i >= tokens.length) throw new SignError("not a property list: no </array>")
          items.push(value())
        }
        i++
        return items
      }
      case "<dict>": {
        const dict = {}
        for (blank(); tokens[i] !== "</dict>"; blank()) {
          if (tokens[i++] !== "<key>") throw new SignError("not a property list: a dict without <key>")
          const key = text("</key>")
          dict[key] = value()
        }
        i++
        return dict
      }
      default:
        throw new SignError(`not a property list: ${tag ?? "nothing"}`)
    }
  }
  blank()
  if (!/^<plist[\s>]/.test(tokens[i++] ?? "")) throw new SignError("not a property list: no <plist>")
  return value()
}

/** A value as JSON with the keys of every dict sorted: two equal values give the same text. */
export function canonical(v) {
  if (Array.isArray(v)) return `[${v.map(canonical).join(",")}]`
  if (v && typeof v === "object")
    return `{${Object.keys(v)
      .sort()
      .map((k) => `${JSON.stringify(k)}:${canonical(v[k])}`)
      .join(",")}}`
  return JSON.stringify(v)
}

/** The release's entitlements, the team's ID in place of $(TEAM_ID), in a file of their own. */
export function renderEntitlements(team, template = RELEASE_ENTITLEMENTS) {
  if (!/^[A-Z0-9]+$/.test(team)) throw new SignError("APPLE_TEAM_ID is not a team ID")
  const xml = readFileSync(template, "utf8").replaceAll("$(TEAM_ID)", team)
  if (xml.includes("$(")) throw new SignError(`${basename(template)}: a $(…) other than $(TEAM_ID)`)
  const path = join(mkdtempSync(join(tmpdir(), "retouche-entitlements-")), "Retouche.entitlements")
  writeFileSync(path, xml)
  return { path, entitlements: parsePlist(xml) }
}

/** The property list of a provisioning profile, a signed message that carries it as is. */
export function profileOf(file) {
  const raw = readFileSync(file)
  const start = raw.indexOf("<?xml")
  const end = raw.indexOf("</plist>")
  if (start < 0 || end < start) throw new SignError(`${basename(file)}: not a provisioning profile`)
  return parsePlist(raw.subarray(start, end + "</plist>".length).toString("utf8"))
}

/** Whether a profile's value of an entitlement allows the value the app is signed with. */
function allows(granted, wanted) {
  const one = (g, w) => g === w || (typeof g === "string" && g.endsWith("*") && String(w).startsWith(g.slice(0, -1)))
  const any = (w) => (Array.isArray(granted) ? granted.some((g) => one(g, w)) : one(granted, w))
  return Array.isArray(wanted) ? wanted.every(any) : any(wanted)
}

/**
 * What keeps a profile from signing the release (none: it fits): another team's,
 * not a Developer ID profile, expired, or not allowing one of the entitlements
 * Apple restricts (an identifier, iCloud, push). No team ID is said: the logs are public.
 */
export function profileProblems(profile, { team, bundleId, entitlements, now = new Date() }) {
  const problems = []
  if (profile.TeamIdentifier?.[0] !== team) problems.push("it is another team's than APPLE_TEAM_ID")
  if (profile.ProvisionsAllDevices !== true) problems.push("it is not a Developer ID profile")
  const expires = Date.parse(profile.ExpirationDate)
  if (!(expires > now.getTime()))
    problems.push(`it expired on ${profile.ExpirationDate ?? "an unknown date"}`)
  const granted = profile.Entitlements ?? {}
  if (granted["com.apple.application-identifier"] !== `${team}.${bundleId}`)
    problems.push(`it is not ${bundleId}'s`)
  for (const [key, value] of Object.entries(entitlements)) {
    if (key !== "com.apple.application-identifier" && !key.startsWith("com.apple.developer.")) continue
    if (!(key in granted) || !allows(granted[key], value)) problems.push(`it does not allow ${key}`)
  }
  return problems
}

const MACHO = new Set(["feedface", "feedfacf", "cefaedfe", "cffaedfe", "cafebabe", "bebafeca"])
function isMachO(file) {
  const fd = openSync(file, "r")
  const b = Buffer.alloc(4)
  const n = readSync(fd, b, 0, 4, 0)
  closeSync(fd)
  return n === 4 && MACHO.has(b.toString("hex"))
}

/** Every Mach-O file of the app's Contents but the main executable, relative to the app; links skipped. */
export function machOFiles(app) {
  const main = join(app, "Contents", "MacOS", plistValue(app, "CFBundleExecutable"))
  if (!existsSync(main))
    throw new SignError(`${basename(app)}: no main executable ${relative(app, main)}`)
  const found = []
  const walk = (dir) => {
    for (const name of readdirSync(dir).sort()) {
      const p = join(dir, name)
      const st = lstatSync(p)
      if (st.isSymbolicLink()) continue
      if (st.isDirectory()) walk(p)
      else if (st.isFile() && p !== main && isMachO(p)) found.push(relative(app, p))
    }
  }
  walk(join(app, "Contents"))
  return found.sort()
}

/** The items to sign, inside-out (absolute paths and how), once the app holds exactly NESTED's code. */
export function nestedCode(app) {
  const found = machOFiles(app)
  const expected = NESTED.flatMap((n) => n.code).sort()
  const extra = found.filter((f) => !expected.includes(f))
  const missing = expected.filter((f) => !found.includes(f))
  if (extra.length || missing.length) {
    const said = [
      ...extra.map((f) => `unexpected code: ${f}`),
      ...missing.map((f) => `missing: ${f}`),
    ]
    throw new SignError(
      `the app's code is not what sign-macos.mjs signs (NESTED): ${said.join("; ")}`,
    )
  }
  return NESTED.map((n) => ({ ...n, path: join(app, n.path) }))
}

/** Refuses an app whose main executable, retouche-mcp or Safari extension is not universal. */
export function checkUniversal(app, { env } = {}) {
  for (const rel of [
    join("Contents", "MacOS", plistValue(app, "CFBundleExecutable")),
    "Contents/MacOS/retouche-mcp",
    "Contents/PlugIns/RetoucheSafari.appex/Contents/MacOS/RetoucheSafari",
  ]) {
    const archs = run("lipo", ["-archs", join(app, rel)], { env }).stdout.trim().split(/\s+/)
    const missing = ARCHS.filter((a) => !archs.includes(a))
    if (missing.length)
      throw new SignError(`${rel} is not universal: no ${missing.join(", ")} (${archs.join(" ")})`)
  }
}

/** The signer of a mode: what codesign and notarytool are given. Refuses a release without every APPLE_* name. */
export function signer(release, env = process.env) {
  if (!release) return { release: false, identity: "-" }
  const missing = RELEASE_ENV.filter((k) => !env[k])
  if (missing.length)
    throw new SignError(`a release needs ${missing.join(", ")} — nothing was signed`)
  if (!existsSync(env.APPLE_API_KEY_PATH))
    throw new SignError("APPLE_API_KEY_PATH names no file — nothing was signed")
  if (!existsSync(env.APPLE_PROVISIONING_PROFILE_PATH))
    throw new SignError("APPLE_PROVISIONING_PROFILE_PATH names no file — nothing was signed")
  return {
    release: true,
    identity: env.APPLE_SIGNING_IDENTITY,
    team: env.APPLE_TEAM_ID,
    keychain: env.APPLE_KEYCHAIN,
    profile: env.APPLE_PROVISIONING_PROFILE_PATH,
    notary: [
      "--key",
      env.APPLE_API_KEY_PATH,
      "--key-id",
      env.APPLE_API_KEY,
      "--issuer",
      env.APPLE_API_ISSUER,
    ],
  }
}

/** codesign's arguments for one item. */
export function codesignArgs(s, path, { identifier, preserveEntitlements, entitlements } = {}) {
  const args = ["--force", "--sign", s.identity, "--options", "runtime"]
  if (s.release) args.push("--timestamp", "--keychain", s.keychain)
  if (identifier) args.push("--identifier", identifier)
  if (preserveEntitlements) args.push("--preserve-metadata=entitlements")
  if (entitlements) args.push("--entitlements", entitlements)
  return [...args, path]
}

/** Inside-out: each nested item, then the app with its entitlements. Returns what was signed, in order. */
export function signApp(app, s, { env, entitlements = ENTITLEMENTS } = {}) {
  const items = nestedCode(app)
  for (const item of items) run("codesign", codesignArgs(s, item.path, item), { env })
  run("codesign", codesignArgs(s, app, { entitlements }), { env })
  run("codesign", ["--verify", "--deep", "--strict", "--verbose=2", app], { env })
  return [...items.map((i) => i.path), app]
}

/** One notarization, waited for; its log said when Apple refuses it. Then the ticket stapled and checked. */
export function notarize(s, file, staple, { env } = {}) {
  const r = run(
    "xcrun",
    [
      "notarytool",
      "submit",
      file,
      ...s.notary,
      "--wait",
      "--timeout",
      NOTARY_TIMEOUT,
      "--output-format",
      "json",
    ],
    { env, ok: () => true },
  )
  let answer = {}
  try {
    answer = JSON.parse(r.stdout)
  } catch {}
  if (answer.status !== "Accepted") {
    if (answer.id) {
      const log = run("xcrun", ["notarytool", "log", answer.id, ...s.notary], {
        env,
        ok: () => true,
      })
      console.error(log.stdout)
    }
    throw new SignError(
      `notarization of ${basename(file)}: ${answer.status ?? "no answer"} ${answer.message ?? (r.stderr || "").trim()}`,
    )
  }
  run("xcrun", ["stapler", "staple", staple], { env })
  run("xcrun", ["stapler", "validate", staple], { env })
}

/** Sparkle's archive of the app: a zip by ditto, resource forks sequestered, the app at its top. */
export function makeUpdateArchive(app, out, version, { env = process.env } = {}) {
  const archive = join(out, updateArchiveName(version))
  rmSync(archive, { force: true })
  run("ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", app, archive], { env })
  return archive
}

/** The DMG: the app and a link to /Applications, made by hdiutil. */
export function makeDmg(app, out, version, s, { env, retry } = {}) {
  const stage = join(out, "dmg-root")
  rmSync(stage, { recursive: true, force: true })
  mkdirSync(stage, { recursive: true })
  run("ditto", [app, join(stage, basename(app))], { env })
  symlinkSync("/Applications", join(stage, "Applications"))
  const dmg = join(out, dmgName(version))
  rmSync(dmg, { force: true })
  hdiutil(
    [
      "create",
      "-volname",
      PRODUCT,
      "-srcfolder",
      stage,
      "-fs",
      "HFS+",
      "-format",
      "UDZO",
      "-ov",
      dmg,
    ],
    { env, ...retry },
  )
  rmSync(stage, { recursive: true, force: true })
  hdiutil(["verify", dmg], { env, ...retry })
  if (s.release)
    run(
      "codesign",
      ["--force", "--sign", s.identity, "--timestamp", "--keychain", s.keychain, dmg],
      { env },
    )
  return dmg
}

/** What a release must be once done; returns the problems found (none: it ships). */
export function releaseProblems(
  app,
  dmg,
  items,
  s,
  { env, entitlements = ENTITLEMENTS } = {},
) {
  const problems = []
  const said = (cmd, args) => {
    const r = spawnSync(cmd, args, { encoding: "utf8", env })
    return { ok: r.status === 0, text: `${r.stdout ?? ""}${r.stderr ?? ""}` }
  }
  if (!said("codesign", ["--verify", "--deep", "--strict", "--verbose=2", app]).ok)
    problems.push("codesign --verify --deep --strict refuses the app")
  for (const p of [...items, dmg]) {
    const d = said("codesign", ["-dvv", p])
    if (!d.text.includes(`TeamIdentifier=${s.team}`))
      problems.push(`${basename(p)}: not signed by team ${s.team}`)
    if (!/Authority=Developer ID Application: /.test(d.text))
      problems.push(`${basename(p)}: not signed with a Developer ID Application certificate`)
    if (p !== dmg && !/flags=0x[0-9a-f]*\(runtime\)/.test(d.text))
      problems.push(`${basename(p)}: no hardened runtime`)
  }
  for (const [what, path, file] of [
    ["app", app, entitlements],
    ...NESTED.filter((n) => n.entitlements).map((n) => [basename(n.path), join(app, n.path), n.entitlements]),
  ]) {
    const wanted = parsePlist(readFileSync(file, "utf8"))
    const printed = said("codesign", ["-d", "--entitlements", "-", "--xml", path]).text
    let signed = {}
    try {
      signed = printed.includes("<plist") ? parsePlist(printed.slice(printed.indexOf("<plist"))) : {}
    } catch {}
    if (canonical(signed) !== canonical(wanted)) {
      const keys = (e) => Object.keys(e).sort().join(", ") || "none"
      problems.push(
        keys(signed) === keys(wanted)
          ? `the ${what}'s entitlements are ${canonical(signed)}, not ${canonical(wanted)}`
          : `the ${what}'s entitlements are ${keys(signed)}, not ${keys(wanted)}`,
      )
    }
  }
  if (!existsSync(join(app, PROFILE))) problems.push(`the app has no ${PROFILE}`)
  const gatekeeper = [
    ["app", ["--assess", "--type", "execute", "-vv", app]],
    ["DMG", ["--assess", "--type", "open", "--context", "context:primary-signature", "-vv", dmg]],
  ]
  for (const [what, args] of gatekeeper) {
    const g = said("spctl", args)
    if (!g.ok || !/: accepted/.test(g.text) || !/source=Notarized Developer ID/.test(g.text)) {
      problems.push(
        `Gatekeeper does not accept the ${what} as notarized (${g.text.trim().split("\n").join("; ")})`,
      )
    }
  }
  for (const p of [app, dmg])
    if (!said("xcrun", ["stapler", "validate", p]).ok)
      problems.push(`${basename(p)}: no valid stapled ticket`)
  return problems
}

/** The whole job; see the module comment. Returns `{ dmg, archive }`. */
export function signRelease({
  app,
  out,
  version,
  release,
  updateArchive,
  env = process.env,
  retry,
  entitlements = ENTITLEMENTS,
  releaseEntitlements = RELEASE_ENTITLEMENTS,
  now = new Date(),
}) {
  const s = signer(release, env)
  if (!existsSync(join(app, "Contents", "Info.plist")))
    throw new SignError(`--app ${app}: not an app bundle`)
  const shipped = plistValue(app, "CFBundleShortVersionString")
  if (shipped !== version)
    throw new SignError(`the app is version ${shipped}, not ${version}: not the tag's build`)
  checkUniversal(app, { env })
  if (release) {
    const rendered = renderEntitlements(s.team, releaseEntitlements)
    const problems = profileProblems(profileOf(s.profile), {
      team: s.team,
      bundleId: plistValue(app, "CFBundleIdentifier"),
      entitlements: rendered.entitlements,
      now,
    })
    if (problems.length)
      throw new SignError(
        `the provisioning profile cannot sign the release — nothing was signed:\n  ${problems.join("\n  ")}`,
      )
    entitlements = rendered.path
  }
  mkdirSync(out, { recursive: true })
  if (release) {
    run("xattr", ["-cr", app], { env })
    copyFileSync(s.profile, join(app, PROFILE))
  }
  const items = signApp(app, s, { env, entitlements })
  console.error(
    `sign-macos: ${items.length} signatures (${release ? "Developer ID" : "ad hoc"}), verified`,
  )
  if (release) {
    const zip = join(out, `${PRODUCT}-notarize.zip`)
    run("ditto", ["-c", "-k", "--keepParent", app, zip], { env })
    notarize(s, zip, app, { env })
    rmSync(zip, { force: true })
    console.error("sign-macos: app notarized and stapled")
  }
  const archive = updateArchive ? makeUpdateArchive(app, out, version, { env }) : null
  const dmg = makeDmg(app, out, version, s, { env, retry })
  if (release) {
    notarize(s, dmg, dmg, { env })
    const problems = releaseProblems(app, dmg, items, s, { env, entitlements })
    if (problems.length)
      throw new SignError(`the release fails its checks:\n  ${problems.join("\n  ")}`)
    console.error("sign-macos: DMG notarized and stapled; Gatekeeper, tickets and team checked")
  } else {
    console.error("sign-macos: an ad hoc build: not signed with a Developer ID, not notarized")
  }
  return { dmg, archive }
}

export function parseArgs(argv) {
  const out = { release: false, updateArchive: false }
  const names = { "--app": "app", "--out": "out", "--version": "version" }
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i]
    if (a === "--release") out.release = true
    else if (a === "--update-archive") out.updateArchive = true
    else if (names[a] && argv[i + 1] && !argv[i + 1].startsWith("--")) out[names[a]] = argv[++i]
    else throw new SignError(`unknown argument "${a}"`)
  }
  for (const k of ["app", "out", "version"])
    if (!out[k]) throw new SignError(`sign-macos.mjs needs --${k}`)
  return { ...out, app: resolve(out.app), out: resolve(out.out) }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  try {
    signRelease(parseArgs(process.argv.slice(2)))
  } catch (e) {
    console.error(`sign-macos: ${e instanceof SignError ? e.message : (e?.stack ?? e)}`)
    process.exit(1)
  }
}
