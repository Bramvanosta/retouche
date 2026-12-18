#!/usr/bin/env node
// Release pipeline: write the Homebrew casks of a version into the tap.
//
//   node scripts/homebrew-cask.mjs v0.2.0 --sha256 <dmg sha256> --tap ./homebrew-tap
//
// `Casks/retouche.rb` follows releases only; `Casks/retouche@beta.rb` follows
// every version, pre-releases and releases alike, so a beta install never
// stays behind the release. Both install the DMG of the GitHub release. A cask
// is never moved back to an older version (a re-run of an old tag leaves it
// alone). The app updates itself (Sparkle): `auto_updates true`.
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

import { compareVersions, parseTag, REPOSITORY } from "./version.mjs"

/** One cask's file name and content: `retouche@beta` when `beta`, else `retouche`. */
export function buildCask({ version, sha256, beta = version.includes("-") }) {
  parseTag(`v${version}`)
  if (!/^[0-9a-f]{64}$/.test(sha256)) throw new Error(`"${sha256}" is not a sha256`)
  if (version.includes("-") && !beta) {
    throw new Error(`${version} is a pre-release: only retouche@beta follows it`)
  }
  const token = beta ? "retouche@beta" : "retouche"
  const other = beta ? "retouche" : "retouche@beta"
  // The beta is found among every release; the stable one is the latest.
  const livecheck = beta
    ? `  livecheck do
    url :url
    regex(/^v?(\\d+(?:\\.\\d+)+(?:-[0-9A-Za-z.-]+)?)$/i)
    strategy :github_releases
  end`
    : `  livecheck do
    url :url
    strategy :github_latest
  end`
  // The zap leaves ~/Library/Application Support/Retouche alone: it holds the
  // remarks and their captures, which outlive the app.
  const content = `cask "${token}" do
  version "${version}"
  sha256 "${sha256}"

  url "https://github.com/${REPOSITORY}/releases/download/v#{version}/Retouche-#{version}.dmg"
  name "Retouche"
  desc "Capture a window, file a remark and fix it with Claude Code"
  homepage "https://github.com/${REPOSITORY}"

${livecheck}

  auto_updates true
  conflicts_with cask: "${other}"
  depends_on macos: ">= :sequoia"

  app "Retouche.app"

  zap trash: [
    "~/Library/Caches/app.retouche.Retouche",
    "~/Library/HTTPStorages/app.retouche.Retouche",
    "~/Library/Preferences/app.retouche.Retouche.plist",
  ]
end
`
  return { file: `${token}.rb`, content }
}

/** The casks a version updates: both for a release, the beta alone for a pre-release. */
export function buildCasks({ version, sha256 }) {
  const beta = buildCask({ version, sha256, beta: true })
  return version.includes("-") ? [beta] : [buildCask({ version, sha256, beta: false }), beta]
}

/** The version a cask's content names, or `null`. */
export function caskVersion(content) {
  return /^\s*version "([^"]+)"/m.exec(content ?? "")?.[1] ?? null
}

/** Writes the casks of `version` into `tap`, except over a newer one; returns what was written. */
export function writeCasks({ version, sha256, tap, log = console.log }) {
  mkdirSync(join(tap, "Casks"), { recursive: true })
  const written = []
  for (const { file, content } of buildCasks({ version, sha256 })) {
    const path = join(tap, "Casks", file)
    const current = existsSync(path) ? caskVersion(readFileSync(path, "utf8")) : null
    if (current && compareVersions(version, current) < 0) {
      log(`Casks/${file} is at ${current}: left alone (this is ${version})`)
      continue
    }
    writeFileSync(path, content)
    written.push(file)
    log(`Casks/${file}`)
  }
  return written
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const [tag, ...rest] = process.argv.slice(2)
  const flag = (name) => {
    const i = rest.indexOf(name)
    return i === -1 ? undefined : rest[i + 1]
  }
  const sha256 = flag("--sha256")
  const tap = flag("--tap")
  if (!tag || !sha256 || !tap) {
    console.error("usage: homebrew-cask.mjs <tag> --sha256 <hex> --tap <dir>")
    process.exit(1)
  }
  try {
    writeCasks({ version: parseTag(tag).version, sha256, tap })
  } catch (e) {
    console.error(`homebrew-cask: ${e.message}`)
    process.exit(1)
  }
}
