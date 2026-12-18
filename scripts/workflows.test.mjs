// node --test "scripts/*.test.mjs"
//
// The workflows of .github/workflows, held to the rules docs/releasing.md
// states: actions pinned to exact releases, checkouts without credentials, no
// `${{ }}` inside a script, write permissions on jobs only, secrets only in
// release.yml and only in the jobs of the `release` environment, no build tool
// where a secret is, one Xcode, and signing scripts that import Node.js
// built-ins only. Each rule comes with a mutation of the files it must catch.
//
// The workflows are read as text, by indentation (no YAML package: the
// repository has no Node dependency): jobs at two spaces under `jobs:`,
// steps at `      - `, a step's `run:` block below it.
import assert from "node:assert/strict"
import { readdirSync, readFileSync } from "node:fs"
import { join } from "node:path"
import { describe, test } from "node:test"

import { PINS } from "./fixtures/action-pins.mjs"

const REPO = join(import.meta.dirname, "..")
const WORKFLOWS = join(REPO, ".github", "workflows")
const FILES = Object.fromEntries(
  readdirSync(WORKFLOWS)
    .filter((f) => f.endsWith(".yml"))
    .sort()
    .map((f) => [`.github/workflows/${f}`, readFileSync(join(WORKFLOWS, f), "utf8")]),
)
const RELEASE = ".github/workflows/release.yml"
const CI = ".github/workflows/ci.yml"
const expr = (e) => `\${{ ${e} }}`

/** The lines of a block: those after `start` more indented than it. */
function block(lines, start) {
  const indent = lines[start].search(/\S/)
  const out = []
  for (let i = start + 1; i < lines.length; i++) {
    if (lines[i].trim() && lines[i].search(/\S/) <= indent) break
    out.push(lines[i])
  }
  return out
}

/** `{ jobs: { name: { text, environment, permissions, steps: [{ text, uses, run }] } }, permissions }`. */
export function parseWorkflow(text) {
  const lines = text.split("\n")
  const top = lines.findIndex((l) => l === "permissions:")
  const permissions = top === -1 ? [] : block(lines, top).map((l) => l.trim()).filter(Boolean)
  const jobs = {}
  const at = lines.findIndex((l) => l === "jobs:")
  const jobLines = block(lines, at)
  for (let i = 0; i < jobLines.length; i++) {
    const m = /^ {2}([\w-]+):\s*$/.exec(jobLines[i])
    if (!m) continue
    const body = block(jobLines, i)
    const steps = []
    let current = null
    for (const l of body) {
      if (/^ {6}- /.test(l)) steps.push((current = [l.replace(/^( {6})- /, "$1  ")]))
      else if (current && (l.search(/\S/) > 6 || !l.trim())) current.push(l)
      else current = null
    }
    const perm = body.findIndex((l) => /^ {4}permissions:/.test(l))
    jobs[m[1]] = {
      text: body.join("\n"),
      environment: /^ {4}environment:\s*(\S+)/m.exec(body.join("\n"))?.[1] ?? null,
      permissions:
        perm === -1 ? null : block(body, perm).map((l) => l.trim()).filter(Boolean),
      steps: steps.map((s) => {
        const runAt = s.findIndex((l) => /^\s+run:/.test(l))
        const inline = runAt === -1 ? "" : s[runAt].replace(/^\s+run:\s*/, "")
        const run =
          runAt === -1
            ? null
            : inline === "|"
              ? block(s, runAt).join("\n")
              : inline
        return {
          text: s.join("\n"),
          name: /^\s+name:\s*(.+)$/m.exec(s.join("\n"))?.[1] ?? null,
          uses: /^\s+uses:\s*(\S+)/m.exec(s.join("\n"))?.[1] ?? null,
          run,
        }
      }),
    }
  }
  return { permissions, jobs }
}

const parsed = (files) =>
  Object.entries(files).map(([path, text]) => ({ path, text, wf: parseWorkflow(text) }))
const stepsOf = (files) =>
  parsed(files).flatMap(({ path, wf }) =>
    Object.entries(wf.jobs).flatMap(([job, j]) =>
      j.steps.map((s) => ({ where: `${path} › ${job} › ${s.name ?? s.uses}`, ...s })),
    ),
  )

/** The local modules a script imports, recursively, and every other import it makes. */
function importsOf(script, seen = new Set()) {
  const outside = []
  if (seen.has(script)) return outside
  seen.add(script)
  const src = readFileSync(join(REPO, "scripts", script), "utf8")
  for (const [, spec] of src.matchAll(/^import [^"]*"([^"]+)"/gm)) {
    if (spec.startsWith("./")) outside.push(...importsOf(spec.slice(2), seen))
    else if (!spec.startsWith("node:")) outside.push(`${script}: ${spec}`)
  }
  return outside
}

/** What may never run where a secret is: build tools, package managers (a command, at the start of a line). */
const BUILD_TOOLS =
  /^\s*(?:\S+=\S*\s+)*(?:xcodebuild|xcodegen|swift|brew|npm|npx|pnpm|yarn|bash scripts\/(?:build-app|install-xcodegen)\.sh)\b/m

const RULES = {
  "every action is pinned to the commit of an exact release, the tag beside it, and is a known one":
    (files) => {
      const p = []
      const used = new Set()
      for (const [path, text] of Object.entries(files)) {
        for (const line of text.split("\n").filter((l) => /^\s*-?\s*uses:/.test(l))) {
          const m = /uses:\s*([\w.-]+\/[\w.-]+)@([0-9a-f]{40})\s+#\s+(v\d+\.\d+\.\d+)\s*$/.exec(
            line,
          )
          if (!m) p.push(`${path}: not pinned to an exact release: ${line.trim()}`)
          else if (JSON.stringify(PINS[m[1]]) !== JSON.stringify([m[2], m[3]]))
            p.push(`${path}: unexpected pin: ${line.trim()}`)
          else used.add(m[1])
        }
      }
      for (const a of Object.keys(PINS)) if (!used.has(a)) p.push(`${a} is pinned but used nowhere`)
      return p
    },

  "every checkout keeps no credential": (files) =>
    stepsOf(files)
      .filter(
        (s) =>
          s.uses?.startsWith("actions/checkout@") && !/persist-credentials: false/.test(s.text),
      )
      .map((s) => `${s.where}: persist-credentials`),

  "no ${{ }} inside a script": (files) =>
    stepsOf(files)
      .filter((s) => s.run?.includes("${{"))
      .map((s) => `${s.where}: \${{ in run`),

  "the workflow reads by default; a write permission belongs to the job that needs it": (files) =>
    parsed(files)
      .filter(({ wf }) => JSON.stringify(wf.permissions) !== JSON.stringify(["contents: read"]))
      .map(({ path, wf }) => `${path}: ${wf.permissions.join(", ")}`),

  "secrets only in release.yml, only in jobs of the release environment, never the job token as a secret":
    (files) =>
      parsed(files).flatMap(({ path, text, wf }) => {
        const p = []
        if (/secrets\.GITHUB_TOKEN/.test(text)) p.push(`${path}: secrets.GITHUB_TOKEN`)
        for (const [job, j] of Object.entries(wf.jobs)) {
          if (!/secrets\./.test(j.text)) continue
          if (path !== RELEASE) p.push(`${path} › ${job} reads a secret`)
          else if (j.environment !== "release")
            p.push(`${path} › ${job} reads a secret outside the release environment`)
        }
        return p
      }),

  "no build tool where a secret is, and the build job holds nothing": (files) => {
    const { jobs } = parseWorkflow(files[RELEASE])
    const p = []
    for (const [job, j] of Object.entries(jobs)) {
      if (j.environment === null) continue
      for (const s of j.steps)
        if (BUILD_TOOLS.test(s.run ?? "")) p.push(`release.yml › ${job} runs a build tool: ${s.name}`)
    }
    const build = jobs.build
    if (!build) return ["release.yml has no build job"]
    if (build.environment) p.push("the build job names an environment")
    if (/secrets\.|vars\./.test(build.text)) p.push("the build job reads a secret or a variable")
    if (JSON.stringify(build.permissions) !== JSON.stringify(["contents: read"]))
      p.push(`the build job's permissions: ${build.permissions}`)
    return p
  },

  "one Xcode: the same DEVELOPER_DIR in CI and the release builds": (files) => {
    const dirs = Object.entries(files).flatMap(([path, text]) =>
      [...text.matchAll(/DEVELOPER_DIR: (\S+)/g)].map((m) => `${path}: ${m[1]}`),
    )
    const values = new Set(dirs.map((d) => d.split(": ")[1]))
    const p = []
    if (values.size !== 1) p.push(`several Xcodes: ${dirs.join("; ")}`)
    for (const job of ["build", "sign"])
      if (!/DEVELOPER_DIR:/.test(parseWorkflow(files[RELEASE]).jobs[job]?.text ?? ""))
        p.push(`release.yml › ${job} names no DEVELOPER_DIR`)
    if (!/^env:\n {2}# .*\n {2}DEVELOPER_DIR:/m.test(files[CI])) p.push("ci.yml names no DEVELOPER_DIR")
    return p
  },
}

const mutate = (path, from, to) => (files) => {
  assert.ok(files[path].includes(from), `${path}: "${from}" is not there any more, update the mutation`)
  files[path] = files[path].replace(from, to)
}
const MUTATIONS = {
  "every action is pinned to the commit of an exact release, the tag beside it, and is a known one":
    mutate(CI, "a0853c24544627f65ddf259abe73b1d18a591444 # v5.0.0", "a0853c24544627f65ddf259abe73b1d18a591444 # v5"),
  "every checkout keeps no credential": mutate(CI, "persist-credentials: false", "persist-credentials: true"),
  "no ${{ }} inside a script": mutate(
    CI,
    "run: bash scripts/build-app.sh",
    `run: bash scripts/build-app.sh "${expr("github.head_ref")}"`,
  ),
  "the workflow reads by default; a write permission belongs to the job that needs it": mutate(
    RELEASE,
    "permissions:\n  contents: read\n",
    "permissions:\n  contents: write\n",
  ),
  "secrets only in release.yml, only in jobs of the release environment, never the job token as a secret":
    mutate(
      RELEASE,
      "          GITHUB_TOKEN: ${{ github.token }}\n        run: node scripts/appcast.mjs",
      "          GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}\n        run: node scripts/appcast.mjs",
    ),
  "no build tool where a secret is, and the build job holds nothing": mutate(
    RELEASE,
    "          node scripts/sparkle-eddsa.mjs sign",
    "          swift build -c release\n          node scripts/sparkle-eddsa.mjs sign",
  ),
  "one Xcode: the same DEVELOPER_DIR in CI and the release builds": mutate(
    RELEASE,
    "      # The Xcode CI tests with (ci.yml).\n      DEVELOPER_DIR: /Applications/Xcode_26.6.app",
    "      # The Xcode CI tests with (ci.yml).\n      DEVELOPER_DIR: /Applications/Xcode_26.5.app",
  ),
}

describe("the workflows: their rules, each caught by its mutation", () => {
  for (const [name, rule] of Object.entries(RULES)) {
    test(name, () => {
      assert.deepEqual(rule(FILES), [])
      const files = { ...FILES }
      MUTATIONS[name](files)
      assert.notDeepEqual(rule(files), [], `the mutation of "${name}" went unnoticed`)
    })
  }

  test("every rule has its mutation, and only rules have one", () => {
    assert.deepEqual(Object.keys(MUTATIONS).sort(), Object.keys(RULES).sort())
  })

  test("the rules read every workflow there is", () => {
    assert.deepEqual(Object.keys(FILES), [CI, RELEASE])
  })

  test("more mutations: a secret in CI, a secret in the build job, an environment on the build job", () => {
    const secretsRule =
      RULES[
        "secrets only in release.yml, only in jobs of the release environment, never the job token as a secret"
      ]
    const buildRule = RULES["no build tool where a secret is, and the build job holds nothing"]
    const ci = { ...FILES }
    mutate(CI, "        run: bash scripts/build-app.sh\n", "        env:\n          K: ${{ secrets.K }}\n        run: bash scripts/build-app.sh\n")(ci)
    assert.notDeepEqual(secretsRule(ci), [])
    const build = { ...FILES }
    mutate(RELEASE, "          UPDATES: ${{ needs.release.outputs.updates }}\n        run: bash scripts/build-app.sh", "          UPDATES: ${{ secrets.SPARKLE_PRIVATE_KEY }}\n        run: bash scripts/build-app.sh")(build)
    assert.notDeepEqual(secretsRule(build), [])
    assert.notDeepEqual(buildRule(build), [])
    const env = { ...FILES }
    mutate(RELEASE, "  build:\n    needs: release\n", "  build:\n    needs: release\n    environment: release\n")(env)
    assert.notDeepEqual(buildRule(env), [])
  })
})

describe("the scripts the release environment's jobs run", () => {
  test("they import Node.js built-ins only, through every local import", () => {
    for (const script of [
      "release-preflight.mjs",
      "sign-macos.mjs",
      "sparkle-eddsa.mjs",
      "appcast.mjs",
      "homebrew-cask.mjs",
      "version.mjs",
    ])
      assert.deepEqual(importsOf(script), [], script)
  })

  test("every script a job of release.yml runs exists", () => {
    const named = new Set(
      [...FILES[RELEASE].matchAll(/scripts\/([\w-]+\.(?:mjs|sh))/g)].map((m) => m[1]),
    )
    const there = new Set(readdirSync(join(REPO, "scripts")))
    for (const s of named) assert.ok(there.has(s), s)
    assert.ok(named.has("sign-macos.mjs") && named.has("ci-keychain.sh"))
  })

  test("the release guard waits on this repository's CI workflow", () => {
    assert.match(
      readFileSync(join(REPO, "scripts", "check-release-commit.sh"), "utf8"),
      /gh run list --workflow ci\.yml --branch main --event push/,
    )
    assert.match(FILES[CI], /^ {2}push:\n {4}branches: \[main\]$/m)
  })
})
