// node --test "scripts/*.test.mjs"
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { join } from "node:path"
import { test } from "node:test"

import { compareVersions, FEED_URL, parseTag } from "./version.mjs"

test("a release tag gives its version, a build number and whether it is a pre-release", () => {
  assert.deepEqual(parseTag("v0.2.0"), {
    version: "0.2.0",
    build: 20099,
    prerelease: false,
    channel: "",
  })
  assert.deepEqual(parseTag("v1.12.3-rc.2"), {
    version: "1.12.3-rc.2",
    build: 1_120_351,
    prerelease: true,
    channel: "beta",
  })
  assert.equal(parseTag("v0.2.0-beta.3").build, 20003)
})

test("the build number grows with the version: beta, then rc, then the release, then the next patch", () => {
  const order = [
    "v0.1.9",
    "v0.2.0-beta.1",
    "v0.2.0-beta.49",
    "v0.2.0-rc.1",
    "v0.2.0-rc.49",
    "v0.2.0",
    "v0.2.1-beta.1",
    "v0.2.1",
    "v0.3.0",
    "v0.99.99",
    "v1.0.0",
  ]
  const builds = order.map((t) => parseTag(t).build)
  assert.deepEqual(
    builds,
    [...builds].sort((a, b) => a - b),
  )
  assert.equal(new Set(builds).size, builds.length)
  assert.ok(compareVersions("0.2.0-rc.1", "0.2.0") < 0)
  assert.ok(compareVersions("0.2.1", "0.2.0") > 0)
})

test("anything else is refused", () => {
  for (const tag of [
    "0.2.0",
    "v0.2",
    "v0.2.0-alpha.1",
    "v0.2.0-rc",
    "v0.2.0-rc.0",
    "v0.2.0-rc.50",
    "v0.100.0",
    "v0.2.100",
    "v01.2.0",
    "v0.2.0+build",
    "update-feed",
    "",
    undefined,
  ]) {
    assert.throws(() => parseTag(tag), /is not a release tag|goes from 1 to 49/, String(tag))
  }
})

test("the feed is the appcast on the update-feed release", () => {
  assert.equal(
    FEED_URL,
    "https://github.com/Bramvanosta/retouche/releases/download/update-feed/appcast.xml",
  )
})

test("the command prints lines for $GITHUB_OUTPUT, and fails on a bad tag", () => {
  const run = (tag) =>
    spawnSync(process.execPath, [join(import.meta.dirname, "version.mjs"), tag], {
      encoding: "utf8",
    })
  const ok = run("v0.2.0-rc.1")
  assert.equal(ok.status, 0)
  assert.equal(ok.stdout, "version=0.2.0-rc.1\nbuild=20050\nprerelease=true\n")
  const bad = run("v0.2")
  assert.equal(bad.status, 1)
  assert.equal(bad.stdout, "")
  assert.match(bad.stderr, /^::error::/)
})
