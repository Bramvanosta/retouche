// node --test "scripts/*.test.mjs"
//
// scripts/attach-release.sh against a stand-in `gh` that keeps the releases
// in its state folder: no network.
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import {
  copyFileSync,
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs"
import { tmpdir } from "node:os"
import { dirname, join } from "node:path"
import { after, test } from "node:test"

import { fakeBin } from "./fixtures/fake-tools.mjs"
import { generate, INFO_PLIST, privateKey, signData, writeTrustedKey } from "./sparkle-eddsa.mjs"

const SCRIPT = join(import.meta.dirname, "attach-release.sh")
const tmp = mkdtempSync(join(tmpdir(), "retouche-attach-"))
after(() => rmSync(tmp, { recursive: true, force: true }))
let n = 0
const fresh = (name) => {
  const d = join(tmp, `${name}-${n++}`)
  mkdirSync(d, { recursive: true })
  return d
}

/** A gh whose releases are folders of its state: `<state>/<tag>/<asset>`. */
function fakeGh(dir) {
  return fakeBin(dir, {
    gh: `
const [, sub, tag, ...rest] = argv
const opt = (n) => rest[rest.indexOf(n) + 1]
if (sub === "download") {
  const file = path.join(state, tag, opt("--pattern"))
  if (!fs.existsSync(file)) { console.error("no assets match"); process.exit(1) }
  if (opt("--output") === "-") process.stdout.write(fs.readFileSync(file))
  else fs.copyFileSync(file, path.join(opt("--dir"), path.basename(file)))
} else if (sub === "upload") {
  fs.mkdirSync(path.join(state, tag), { recursive: true })
  for (const f of rest.filter((a) => !a.startsWith("--"))) fs.copyFileSync(f, path.join(state, tag, path.basename(f)))
}`,
  })
}

function setup() {
  const dir = fresh("case")
  const fakes = fakeGh(dir)
  const out = join(dir, "out")
  mkdirSync(out)
  writeFileSync(join(out, "Retouche-0.2.0.dmg"), "dmg of this run")
  writeFileSync(join(out, "Retouche-0.2.0.zip"), "zip of this run")
  writeFileSync(join(out, "Retouche-0.2.0.zip.sig"), "sig of this run\n")
  const plist = join(dir, "Info.plist")
  copyFileSync(INFO_PLIST, plist)
  const run = () =>
    spawnSync("/bin/bash", [SCRIPT, out], {
      encoding: "utf8",
      env: {
        PATH: `${fakes.bin}:${dirname(process.execPath)}:/usr/bin:/bin`,
        GITHUB_REF_NAME: "v0.2.0",
        INFO_PLIST: plist,
      },
    })
  const release = (tag) => join(fakes.state, tag)
  return { dir, fakes, out, plist, run, release }
}

const uploads = (fakes) =>
  fakes
    .calls()
    .filter((c) => c.argv[1] === "upload")
    .map((c) =>
      c.argv
        .slice(3)
        .map((a) => (a.startsWith("--") ? a : a.split("/").pop()))
        .sort(),
    )

test("nothing published yet: the sums of every file, and everything uploaded", () => {
  const { fakes, out, run } = setup()
  const r = run()
  assert.equal(r.status, 0, r.stdout + r.stderr)
  assert.deepEqual(uploads(fakes), [
    ["--clobber", "Retouche-0.2.0.dmg", "Retouche-0.2.0.zip", "Retouche-0.2.0.zip.sig", "SHA256SUMS.txt"],
  ])
  const sums = readFileSync(join(out, "SHA256SUMS.txt"), "utf8")
  assert.deepEqual(
    sums
      .trim()
      .split("\n")
      .map((l) => l.split(/\s+/)[1]),
    ["Retouche-0.2.0.dmg", "Retouche-0.2.0.zip", "Retouche-0.2.0.zip.sig"],
  )
})

test("a version the appcast serves keeps its published archive and signature; the rest is replaced", () => {
  const { fakes, out, plist, run, release } = setup()
  const { privateText, publicKey } = generate()
  writeTrustedKey(plist, publicKey)
  mkdirSync(release("v0.2.0"), { recursive: true })
  mkdirSync(release("update-feed"), { recursive: true })
  const published = Buffer.from("the published zip")
  writeFileSync(join(release("v0.2.0"), "Retouche-0.2.0.zip"), published)
  writeFileSync(
    join(release("v0.2.0"), "Retouche-0.2.0.zip.sig"),
    `${signData(published, privateKey(privateText))}\n`,
  )
  writeFileSync(
    join(release("update-feed"), "appcast.xml"),
    "<item><sparkle:shortVersionString>0.2.0</sparkle:shortVersionString></item>",
  )
  const r = run()
  assert.equal(r.status, 0, r.stdout + r.stderr)
  assert.match(r.stdout, /::notice::Retouche-0\.2\.0\.zip: the feed already serves the published one/)
  assert.deepEqual(uploads(fakes), [["--clobber", "Retouche-0.2.0.dmg", "SHA256SUMS.txt"]])
  assert.equal(readFileSync(join(out, "Retouche-0.2.0.zip"), "utf8"), "the published zip")
  assert.match(readFileSync(join(out, "SHA256SUMS.txt"), "utf8"), /Retouche-0\.2\.0\.zip\n/)
})

test("a published archive that does not match its signature stops the run before any upload", () => {
  const { fakes, plist, run, release } = setup()
  writeTrustedKey(plist, generate().publicKey)
  mkdirSync(release("v0.2.0"), { recursive: true })
  mkdirSync(release("update-feed"), { recursive: true })
  writeFileSync(join(release("v0.2.0"), "Retouche-0.2.0.zip"), "zip")
  writeFileSync(join(release("v0.2.0"), "Retouche-0.2.0.zip.sig"), `${"A".repeat(86)}==\n`)
  writeFileSync(
    join(release("update-feed"), "appcast.xml"),
    "<sparkle:shortVersionString>0.2.0</sparkle:shortVersionString>",
  )
  const r = run()
  assert.equal(r.status, 1)
  assert.match(r.stdout, /does not match its published signature/)
  assert.deepEqual(uploads(fakes), [])
  assert.deepEqual(readdirSync(release("v0.2.0")).sort(), ["Retouche-0.2.0.zip", "Retouche-0.2.0.zip.sig"])
})

test("another version in the appcast changes nothing", () => {
  const { fakes, run, release } = setup()
  mkdirSync(release("update-feed"), { recursive: true })
  writeFileSync(
    join(release("update-feed"), "appcast.xml"),
    "<sparkle:shortVersionString>0.2.0-rc.1</sparkle:shortVersionString>",
  )
  assert.equal(run().status, 0)
  assert.equal(uploads(fakes)[0].length, 5)
})
