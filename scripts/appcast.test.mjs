// node --test "scripts/*.test.mjs"
//
// scripts/appcast.mjs against an in-memory GitHub: no network.
import assert from "node:assert/strict"
import { test } from "node:test"

import {
  buildItem,
  extractNotes,
  mergeAppcast,
  minimumSystemVersion,
  notesHtml,
  parseItems,
  publishAppcast,
} from "./appcast.mjs"

const SIG = `${"A".repeat(86)}==`
const item = (version, extra = {}) =>
  buildItem({
    version,
    url: `https://github.com/o/r/releases/download/v${version}/Retouche-${version}.zip`,
    length: 1234,
    signature: SIG,
    notes: `Retouche ${version}`,
    releaseUrl: `https://github.com/o/r/releases/tag/v${version}`,
    pubDate: new Date("2026-12-18T12:00:00Z"),
    minimumSystem: "15.0",
    ...extra,
  })

test("an item: Sparkle's version is the build number, the short version the tag's, the signature on the enclosure", () => {
  const xml = item("0.2.0")
  assert.match(xml, /<sparkle:version>20099<\/sparkle:version>/)
  assert.match(xml, /<sparkle:shortVersionString>0\.2\.0<\/sparkle:shortVersionString>/)
  assert.match(xml, /<sparkle:minimumSystemVersion>15\.0<\/sparkle:minimumSystemVersion>/)
  assert.match(xml, /<pubDate>Fri, 18 Dec 2026 12:00:00 GMT<\/pubDate>/)
  assert.match(
    xml,
    new RegExp(
      `<enclosure url="https://github.com/o/r/releases/download/v0.2.0/Retouche-0.2.0.zip" length="1234" type="application/octet-stream" sparkle:edSignature="${SIG}"/>`,
    ),
  )
  assert.doesNotMatch(xml, /sparkle:channel/)
  assert.match(item("0.2.0-rc.1"), /<sparkle:channel>beta<\/sparkle:channel>/)
})

test("an item refuses a signature or a length that is not one", () => {
  assert.throws(() => item("0.2.0", { signature: "abc" }), /not an EdDSA signature/)
  assert.throws(() => item("0.2.0", { length: 0 }), /not a length/)
})

test("notes become HTML, escaped: paragraphs and • lists", () => {
  assert.equal(notesHtml("A <b> & c.\nStill a."), "<p>A &lt;b&gt; &amp; c. Still a.</p>")
  assert.equal(notesHtml("• One\n• Two"), "<ul><li>One</li><li>Two</li></ul>")
  assert.match(item("0.2.0", { notes: "x ]]> y" }), /<!\[CDATA\[<p>x \]\]&gt; y<\/p>\]\]>/)
})

test("the notes: the version's summary paragraph, else the lead of each bullet, else none", () => {
  const changelog = `# Changelog

## [0.3.0] - 2027-01-10

- **Faster capture.** Details.
- Shorter notes: more details.

## [0.2.0] - 2026-12-20

Retouche now **updates itself**.

<!-- a note for editors -->

### Added

- Updates.
`
  assert.equal(extractNotes(changelog, "0.2.0"), "Retouche now updates itself.")
  assert.equal(extractNotes(changelog, "0.3.0"), "• Faster capture\n• Shorter notes")
  assert.equal(extractNotes(changelog, "0.2.0-rc.1"), null)
})

test("the feed: newest first, one item per build, no pre-release older than the newest release, ten at most", () => {
  let feed = ""
  for (const v of ["0.1.0-rc.1", "0.1.0", "0.2.0-rc.1"]) feed = mergeAppcast(feed, item(v))
  assert.deepEqual(
    parseItems(feed).map((i) => i.build),
    [20050, 10099],
  )
  feed = mergeAppcast(feed, item("0.2.0-rc.1", { length: 99 }))
  assert.equal(parseItems(feed).length, 2)
  assert.match(feed, /length="99"/)
  feed = mergeAppcast(feed, item("0.1.1"))
  assert.deepEqual(
    parseItems(feed).map((i) => i.build),
    [20050, 10199, 10099],
  )
  for (let p = 2; p < 20; p++) feed = mergeAppcast(feed, item(`0.1.${p}`))
  assert.equal(parseItems(feed).length, 10)
  assert.match(feed, /^<\?xml version="1\.0" encoding="utf-8"\?>\n<rss version="2\.0" xmlns:sparkle=/)
})

test("the minimum macOS is the deployment target", () => {
  assert.equal(minimumSystemVersion("MACOSX_DEPLOYMENT_TARGET = 15.0\n"), "15.0")
  assert.match(minimumSystemVersion(), /^\d+\.\d+$/)
})

/** A GitHub of releases in memory: `{ tag: { draft, assets: { name: content } } }`. */
function memoryGitHub(releases) {
  let ids = 0
  const byTag = {}
  const make = (tag, fields) => {
    const r = { id: ++ids, tag_name: tag, upload_url: `mem://${tag}{?name,label}`, list: [], ...fields }
    byTag[tag] = r
    return r
  }
  const add = (r, name, content) => {
    const a = { id: ++ids, name, size: Buffer.byteLength(content), content: String(content), release: r }
    r.list.push(a)
    return a
  }
  for (const [tag, { assets = {}, ...fields }] of Object.entries(releases)) {
    const r = make(tag, fields)
    for (const [name, content] of Object.entries(assets)) add(r, name, content)
  }
  return {
    byTag,
    releaseByTag: async (tag) => byTag[tag] ?? null,
    createRelease: async (f) => make(f.tag_name, f),
    assets: async (r) => [...r.list],
    download: async (a) => a.content,
    upload: async (r, name, body) => add(r, name, body),
    remove: async (a) => {
      a.release.list = a.release.list.filter((x) => x !== a)
    },
    rename: async (a, name) => {
      if (a.release.list.some((x) => x.name === name)) return null
      a.name = name
      return a
    },
  }
}

test("publishing: the feed release created once, appcast.xml replaced, never missing a version it had", async () => {
  const zip = "z".repeat(4321)
  const gh = memoryGitHub({
    "v0.1.0": { draft: false, assets: { "Retouche-0.1.0.zip": zip, "Retouche-0.1.0.zip.sig": `${SIG}\n` } },
    "v0.2.0-rc.1": {
      draft: false,
      assets: { "Retouche-0.2.0-rc.1.zip": zip, "Retouche-0.2.0-rc.1.zip.sig": SIG },
    },
  })
  const publish = (tag) =>
    publishAppcast({ gh, repository: "o/r", tag, notes: "Notes.", minimumSystem: "15.0", log: () => {} })
  await publish("v0.1.0")
  const feed = gh.byTag["update-feed"]
  assert.equal(feed.prerelease, true)
  assert.equal(feed.make_latest, "false")
  await publish("v0.2.0-rc.1")
  await publish("v0.2.0-rc.1")
  assert.deepEqual(
    feed.list.map((a) => a.name),
    ["appcast.xml"],
  )
  const xml = feed.list[0].content
  assert.deepEqual(
    parseItems(xml).map((i) => i.build),
    [20050, 10099],
  )
  assert.match(xml, /url="https:\/\/github\.com\/o\/r\/releases\/download\/v0\.1\.0\/Retouche-0\.1\.0\.zip" length="4321"/)
  assert.match(xml, /<sparkle:fullReleaseNotesLink>https:\/\/github\.com\/o\/r\/releases\/tag\/v0\.1\.0</)
})

test("publishing refuses a draft, and a release without its archive or signature", async () => {
  const gh = memoryGitHub({
    "v0.1.0": { draft: true, assets: { "Retouche-0.1.0.zip": "z", "Retouche-0.1.0.zip.sig": SIG } },
    "v0.1.1": { draft: false, assets: { "Retouche-0.1.1.zip": "z" } },
  })
  const publish = (tag) =>
    publishAppcast({ gh, repository: "o/r", tag, notes: "n", minimumSystem: "15.0", log: () => {} })
  await assert.rejects(publish("v0.1.0"), /is a draft/)
  await assert.rejects(publish("v0.1.1"), /lacks Retouche-0\.1\.1\.zip or Retouche-0\.1\.1\.zip\.sig/)
  await assert.rejects(publish("v0.1.2"), /no release for v0\.1\.2/)
  assert.equal(gh.byTag["update-feed"], undefined)
})
