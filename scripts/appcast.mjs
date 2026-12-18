#!/usr/bin/env node
// Release pipeline: publish a version's update in Sparkle's appcast.
//
//   node scripts/appcast.mjs v0.2.0
//
// Layout (docs/releasing.md, "Updates"):
//
//   releases/download/<tag>/Retouche-<version>.zip       what Sparkle downloads and installs
//   releases/download/<tag>/Retouche-<version>.zip.sig   its EdDSA signature (scripts/sparkle-eddsa.mjs)
//   releases/download/update-feed/appcast.xml            the feed every installed copy reads (SUFeedURL)
//
// The feed sits on one fixed release, `update-feed`, because GitHub's
// `releases/latest/download/…` skips pre-releases, and pre-releases have
// their own channel. That release is marked pre-release itself, so GitHub
// never shows it as the latest one; the first publication creates it.
//
// One appcast, two channels: a pre-release's item carries
// <sparkle:channel>beta</sparkle:channel>, which only pre-release builds
// follow (RetoucheApp/Retouche/Updater.swift), so a release build is never
// offered a pre-release. Sparkle picks the newest item it may take, by
// sparkle:version (the build number of scripts/version.mjs): adding an item
// never moves anyone back. The feed keeps the newest items, and no
// pre-release older than the newest release.
//
// release.yml's `publish` job runs it once the release is public and its
// archive and signature are attached. The item's notes are the summary of the
// version's section of CHANGELOG.md (extractNotes), as Sparkle shows them in
// its update window, with a link to the release page.
//
// Environment: GITHUB_TOKEN (contents: write), GITHUB_REPOSITORY (owner/name);
// GITHUB_API_URL when not github.com.
import { randomUUID } from "node:crypto"
import { existsSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

import { FEED_TAG, parseTag } from "./version.mjs"
import { updateArchiveName } from "./sign-macos.mjs"

const REPO = join(import.meta.dirname, "..")
/** How many items the feed keeps. */
export const KEEP = 10

/** The app's minimum macOS (MACOSX_DEPLOYMENT_TARGET of Config/Base.xcconfig). */
export function minimumSystemVersion(
  xcconfig = readFileSync(join(REPO, "RetoucheApp", "Config", "Base.xcconfig"), "utf8"),
) {
  const v = /^MACOSX_DEPLOYMENT_TARGET\s*=\s*([\d.]+)\s*$/m.exec(xcconfig)?.[1]
  if (!v) throw new Error("Base.xcconfig names no MACOSX_DEPLOYMENT_TARGET")
  return v
}

/** Markdown the window would show raw: keep the words, drop the markers. */
const plain = (text) => text.replace(/\*\*(.+?)\*\*/g, "$1").replace(/`([^`]+)`/g, "$1")

/**
 * The notes of a version, written for the person about to click Install:
 *
 *   - the **summary paragraph** of the version's section of CHANGELOG.md
 *     (`## [0.2.0] - …`): whatever stands between its heading and its first
 *     `###`. Write one for every release;
 *   - without one, the lead of each bullet (its bold sentence), a few of them.
 *
 * Plain text; HTML comments (notes to whoever edits the file) are dropped.
 * `null` when the version has no section (a pre-release usually has none).
 */
export function extractNotes(changelog, version, maxItems = 8) {
  const lines = (changelog ?? "").replace(/<!--[\s\S]*?-->/g, "").split("\n")
  const escaped = version.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")
  const start = lines.findIndex((l) => new RegExp(`^## \\[v?${escaped}\\]`).test(l))
  if (start === -1) return null
  const rest = lines.slice(start + 1)
  const end = rest.findIndex((l) => /^## \[/.test(l))
  const body = end === -1 ? rest : rest.slice(0, end)

  const firstHeading = body.findIndex((l) => /^### /.test(l))
  const summary = (firstHeading === -1 ? body : body.slice(0, firstHeading)).join("\n").trim()
  if (summary && !summary.startsWith("- ")) return plain(summary)

  const leads = body
    .filter((l) => /^- /.test(l))
    .map((l) => /^- \*\*(.+?)\*\*/.exec(l)?.[1] ?? l.slice(2).split(/(?<=[.:;])\s/)[0])
    .map((lead) => `• ${plain(lead).replace(/[.:;]$/, "")}`)
  if (leads.length === 0) return null
  const more = leads.length > maxItems ? `\n… and ${leads.length - maxItems} more` : ""
  return leads.slice(0, maxItems).join("\n") + more
}

const escapeXml = (s) =>
  String(s)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")

/** Plain notes as the HTML of Sparkle's window: paragraphs, and `•` lines as a list. */
export function notesHtml(text) {
  return text
    .split(/\n\s*\n/)
    .map((block) => {
      const lines = block.split("\n").filter((l) => l.trim())
      if (lines.every((l) => l.startsWith("• ")))
        return `<ul>${lines.map((l) => `<li>${escapeXml(l.slice(2))}</li>`).join("")}</ul>`
      return `<p>${escapeXml(lines.join(" "))}</p>`
    })
    .join("\n")
}

/** One <item> of the appcast. */
export function buildItem({
  version,
  url,
  length,
  signature,
  notes,
  releaseUrl,
  pubDate,
  minimumSystem,
}) {
  const { build, channel } = parseTag(`v${version}`)
  if (!/^[A-Za-z0-9+/]{86}==$/.test(signature)) throw new Error(`"${signature}" is not an EdDSA signature`)
  if (!Number.isInteger(length) || length <= 0) throw new Error(`"${length}" is not a length`)
  const lines = [
    "    <item>",
    `      <title>Retouche ${escapeXml(version)}</title>`,
    `      <pubDate>${pubDate.toUTCString()}</pubDate>`,
    `      <sparkle:version>${build}</sparkle:version>`,
    `      <sparkle:shortVersionString>${escapeXml(version)}</sparkle:shortVersionString>`,
    `      <sparkle:minimumSystemVersion>${escapeXml(minimumSystem)}</sparkle:minimumSystemVersion>`,
    ...(channel ? [`      <sparkle:channel>${channel}</sparkle:channel>`] : []),
    `      <sparkle:fullReleaseNotesLink>${escapeXml(releaseUrl)}</sparkle:fullReleaseNotesLink>`,
    `      <description><![CDATA[${notesHtml(notes).replaceAll("]]>", "]]&gt;")}]]></description>`,
    `      <enclosure url="${escapeXml(url)}" length="${length}" type="application/octet-stream" sparkle:edSignature="${signature}"/>`,
    "    </item>",
  ]
  return lines.join("\n")
}

/** The items of an appcast this script wrote: `{ build, prerelease, xml }`, newest first. */
export function parseItems(appcast) {
  return [...(appcast ?? "").matchAll(/ {4}<item>[\s\S]*?<\/item>/g)]
    .map(([xml]) => ({
      build: Number(/<sparkle:version>(\d+)<\/sparkle:version>/.exec(xml)?.[1]),
      prerelease: /<sparkle:channel>/.test(xml),
      xml,
    }))
    .filter((i) => Number.isInteger(i.build))
    .sort((a, b) => b.build - a.build)
}

/** The appcast with `item` in it (replacing one of the same build), trimmed to the items that matter. */
export function mergeAppcast(current, item, { keep = KEEP } = {}) {
  const [added] = parseItems(item)
  let items = [added, ...parseItems(current).filter((i) => i.build !== added.build)].sort(
    (a, b) => b.build - a.build,
  )
  const newestRelease = items.find((i) => !i.prerelease)
  if (newestRelease) items = items.filter((i) => !i.prerelease || i.build > newestRelease.build)
  items = items.slice(0, keep)
  return [
    '<?xml version="1.0" encoding="utf-8"?>',
    '<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">',
    "  <channel>",
    "    <title>Retouche</title>",
    ...items.map((i) => i.xml),
    "  </channel>",
    "</rss>",
    "",
  ].join("\n")
}

/** The public download URL of an asset: no API, no token: what an installed app fetches. */
export function assetDownloadUrl(repository, tag, name, server = "https://github.com") {
  const root = `${server.replace(/\/$/, "")}/${repository}/releases/download`
  return `${root}/${encodeURIComponent(tag)}/${encodeURIComponent(name)}`
}

/** A release's `upload_url` is a URI template (`…/assets{?name,label}`). */
export function uploadUrl(template, name) {
  return `${template.replace(/\{[^}]*\}$/, "")}?name=${encodeURIComponent(name)}`
}

/**
 * The few GitHub REST calls the publication needs. `publishAppcast` only
 * talks to this object, so the tests hand it an in-memory GitHub instead.
 */
export function createGitHub({
  token,
  repository,
  api = "https://api.github.com",
  fetch = globalThis.fetch,
}) {
  const base = `${api.replace(/\/$/, "")}/repos/${repository}`
  const auth = { authorization: `Bearer ${token}`, "x-github-api-version": "2022-11-28" }

  async function call(method, url, { json, body, type, allow = [] } = {}) {
    const response = await fetch(url.startsWith("/") ? `${base}${url}` : url, {
      method,
      headers: {
        ...auth,
        accept: "application/vnd.github+json",
        ...(json ? { "content-type": "application/json" } : type ? { "content-type": type } : {}),
      },
      body: json ? JSON.stringify(json) : body,
    })
    if (allow.includes(response.status)) return null
    if (!response.ok) {
      const path = url.startsWith("/") ? url : new URL(url).pathname
      const detail = (await response.text()).slice(0, 300)
      throw new Error(`${method} ${path} → ${response.status} ${detail}`)
    }
    return response.status === 204 ? null : response.json()
  }

  return {
    releaseByTag: (tag) =>
      call("GET", `/releases/tags/${encodeURIComponent(tag)}`, { allow: [404] }),
    // 422: a release for that tag already exists (another run got there first).
    createRelease: (fields) => call("POST", "/releases", { json: fields, allow: [422] }),
    async assets(release) {
      const all = []
      for (let page = 1; ; page++) {
        const batch = await call("GET", `/releases/${release.id}/assets?per_page=100&page=${page}`)
        all.push(...batch)
        if (batch.length < 100) return all
      }
    },
    // The API answers with a redirect to a signed storage URL, fetched
    // without our token (it carries its own authorization).
    async download(asset) {
      const response = await fetch(`${base}/releases/assets/${asset.id}`, {
        headers: { ...auth, accept: "application/octet-stream" },
        redirect: "manual",
      })
      const location = response.headers.get("location")
      const redirected = response.status >= 300 && response.status < 400 && location
      const final = redirected ? await fetch(location) : response
      if (!final.ok) throw new Error(`download ${asset.name} → ${final.status}`)
      return final.text()
    },
    upload: (release, name, body, type) =>
      call("POST", uploadUrl(release.upload_url, name), { body, type }),
    remove: (asset) => call("DELETE", `/releases/assets/${asset.id}`, { allow: [404] }),
    // 422: the name is taken (a concurrent publication renamed its own first).
    rename: (asset, name) =>
      call("PATCH", `/releases/assets/${asset.id}`, { json: { name }, allow: [422] }),
  }
}

/**
 * Replace an asset without a moment where it is missing: upload under a
 * temporary name, then drop the old one and take its name. GitHub assets
 * cannot be overwritten in place, and a delete-then-upload would answer 404
 * to an app checking at that moment.
 */
async function replaceAsset(gh, release, name, body, type) {
  const fresh = await gh.upload(release, `${name}.${randomUUID().slice(0, 8)}.tmp`, body, type)
  for (let attempt = 0; attempt < 3; attempt++) {
    for (const old of (await gh.assets(release)).filter((a) => a.name === name))
      await gh.remove(old)
    if (await gh.rename(fresh, name)) return
  }
  await gh.remove(fresh)
  throw new Error(`could not replace ${name} on ${release.tag_name}`)
}

async function feedRelease(gh) {
  const existing = await gh.releaseByTag(FEED_TAG)
  if (existing) return existing
  const created = await gh.createRelease({
    tag_name: FEED_TAG,
    name: "Update feed",
    body: "What the app reads to find updates: `appcast.xml`, rewritten at every release. Nothing to download here: see the releases.",
    draft: false,
    prerelease: true,
    make_latest: "false",
  })
  return created ?? (await gh.releaseByTag(FEED_TAG))
}

/** The whole publication; returns the appcast written. */
export async function publishAppcast({
  gh,
  repository,
  server = "https://github.com",
  tag,
  notes,
  now = new Date(),
  minimumSystem = minimumSystemVersion(),
  log = console.log,
}) {
  const { version } = parseTag(tag)
  const release = await gh.releaseByTag(tag)
  if (!release) throw new Error(`no release for ${tag}`)
  if (release.draft) throw new Error(`${tag} is a draft: an installed app could not download it`)

  const assets = await gh.assets(release)
  const name = updateArchiveName(version)
  const archive = assets.find((a) => a.name === name)
  const sig = assets.find((a) => a.name === `${name}.sig`)
  if (!archive || !sig) throw new Error(`${tag} lacks ${name} or ${name}.sig`)
  const signature = (await gh.download(sig)).trim()

  const item = buildItem({
    version,
    url: assetDownloadUrl(repository, tag, archive.name, server),
    length: archive.size,
    signature,
    notes,
    releaseUrl: `${server.replace(/\/$/, "")}/${repository}/releases/tag/${encodeURIComponent(tag)}`,
    pubDate: now,
    minimumSystem,
  })

  const feed = await feedRelease(gh)
  const current = (await gh.assets(feed)).find((a) => a.name === "appcast.xml")
  let currentXml = ""
  if (current) {
    try {
      currentXml = await gh.download(current)
    } catch (error) {
      log(`  appcast.xml is unreadable (${error.message}): written afresh`)
    }
  }
  const appcast = mergeAppcast(currentXml, item)
  await replaceAsset(gh, feed, "appcast.xml", appcast, "application/xml")
  log(`${FEED_TAG}/appcast.xml: Retouche ${version}`)
  return appcast
}

async function main() {
  const tag = process.argv[2]
  const { GITHUB_TOKEN, GITHUB_REPOSITORY, GITHUB_API_URL, GITHUB_SERVER_URL } = process.env
  const fail = (message) => {
    console.error(`appcast: ${message}`)
    process.exit(1)
  }
  if (!GITHUB_TOKEN) fail("GITHUB_TOKEN is not set")
  if (!GITHUB_REPOSITORY) fail("GITHUB_REPOSITORY is not set (owner/name)")
  try {
    const { version } = parseTag(tag)
    const changelog = existsSync(join(REPO, "CHANGELOG.md"))
      ? readFileSync(join(REPO, "CHANGELOG.md"), "utf8")
      : ""
    await publishAppcast({
      gh: createGitHub({ token: GITHUB_TOKEN, repository: GITHUB_REPOSITORY, api: GITHUB_API_URL }),
      repository: GITHUB_REPOSITORY,
      server: GITHUB_SERVER_URL,
      tag,
      notes: extractNotes(changelog, version) ?? `Retouche ${version}`,
    })
  } catch (error) {
    fail(error.message)
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) await main()
