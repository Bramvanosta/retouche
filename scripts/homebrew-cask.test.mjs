// node --test "scripts/*.test.mjs"
import assert from "node:assert/strict"
import { mkdtempSync, readFileSync, rmSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { after, test } from "node:test"

import { buildCask, buildCasks, caskVersion, writeCasks } from "./homebrew-cask.mjs"

const SHA = "a".repeat(64)
const tmp = mkdtempSync(join(tmpdir(), "retouche-cask-"))
after(() => rmSync(tmp, { recursive: true, force: true }))

test("a release is the retouche cask, following the latest release, installing its DMG", () => {
  const { file, content } = buildCask({ version: "0.2.0", sha256: SHA })
  assert.equal(file, "retouche.rb")
  assert.match(content, /^cask "retouche" do$/m)
  assert.match(content, /version "0\.2\.0"/)
  assert.match(content, new RegExp(`sha256 "${SHA}"`))
  assert.match(content, /strategy :github_latest/)
  assert.match(content, /conflicts_with cask: "retouche@beta"/)
  assert.match(
    content,
    /url "https:\/\/github\.com\/Bramvanosta\/retouche\/releases\/download\/v#\{version\}\/Retouche-#\{version\}\.dmg"/,
  )
  assert.match(content, /auto_updates true/)
  assert.doesNotMatch(content, /Application Support/)
})

test("a pre-release is the retouche@beta cask alone, following every release", () => {
  const casks = buildCasks({ version: "0.2.0-rc.1", sha256: SHA })
  assert.deepEqual(
    casks.map((c) => c.file),
    ["retouche@beta.rb"],
  )
  assert.match(casks[0].content, /strategy :github_releases/)
  assert.match(casks[0].content, /conflicts_with cask: "retouche"$/m)
  assert.throws(() => buildCask({ version: "0.2.0-rc.1", sha256: SHA, beta: false }))
})

test("a release updates the beta too, so it never stays behind", () => {
  const casks = buildCasks({ version: "0.2.0", sha256: SHA })
  assert.deepEqual(
    casks.map((c) => c.file),
    ["retouche.rb", "retouche@beta.rb"],
  )
  assert.match(casks[1].content, /version "0\.2\.0"/)
})

test("a version or a checksum that is not one is refused", () => {
  assert.throws(() => buildCask({ version: "latest", sha256: SHA }))
  assert.throws(() => buildCask({ version: "0.2.0", sha256: "abc" }))
})

test("a cask never moves back to an older version", () => {
  const tap = join(tmp, "tap")
  const log = () => {}
  assert.deepEqual(writeCasks({ version: "0.3.0", sha256: SHA, tap, log }), [
    "retouche.rb",
    "retouche@beta.rb",
  ])
  assert.deepEqual(writeCasks({ version: "0.2.0", sha256: SHA, tap, log }), [])
  assert.deepEqual(writeCasks({ version: "0.4.0-rc.1", sha256: SHA, tap, log }), ["retouche@beta.rb"])
  const read = (f) => caskVersion(readFileSync(join(tap, "Casks", f), "utf8"))
  assert.equal(read("retouche.rb"), "0.3.0")
  assert.equal(read("retouche@beta.rb"), "0.4.0-rc.1")
  assert.equal(caskVersion('cask "retouche" do\nend\n'), null)
})
