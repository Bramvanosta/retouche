// node --test "scripts/*.test.mjs"
//
// scripts/sparkle-eddsa.mjs on throwaway keys and a copy of Info.plist. Its
// signatures were checked once against Sparkle's own `sign_update` (identical
// bytes, and `sign_update --verify` accepts them); the known answer below
// (RFC 8032, test 1) holds the format to Ed25519 itself.
import assert from "node:assert/strict"
import { spawnSync } from "node:child_process"
import { copyFileSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { after, test } from "node:test"

import {
  generate,
  INFO_PLIST,
  privateKey,
  publicKeyOf,
  signArchive,
  signData,
  trustedKey,
  verifyData,
  writeTrustedKey,
} from "./sparkle-eddsa.mjs"

const tmp = mkdtempSync(join(tmpdir(), "retouche-eddsa-"))
after(() => rmSync(tmp, { recursive: true, force: true }))
let n = 0
// The app's Info.plist, without the key it trusts: the repository's may have one already.
const plistCopy = () => {
  const p = join(tmp, `Info-${n++}.plist`)
  copyFileSync(INFO_PLIST, p)
  writeFileSync(p, readFileSync(p, "utf8").replace(
    /(<key>SUPublicEDKey<\/key>\s*<string>)[^<]*(<\/string>)/, "$1$2",
  ))
  return p
}
const SCRIPT = join(import.meta.dirname, "sparkle-eddsa.mjs")
const cli = (...args) => spawnSync(process.execPath, [SCRIPT, ...args], { encoding: "utf8" })

test("Ed25519 itself: RFC 8032's first test vector", () => {
  const seed = Buffer.from("9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60", "hex")
  const key = privateKey(seed.toString("base64"))
  assert.equal(
    Buffer.from(publicKeyOf(key), "base64").toString("hex"),
    "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
  )
  assert.equal(
    Buffer.from(signData(Buffer.alloc(0), key), "base64").toString("hex"),
    "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
  )
})

test("a new pair signs, and its public key verifies; another key or another file does not", () => {
  const { privateText, publicKey } = generate()
  assert.equal(Buffer.from(privateText, "base64").length, 32)
  assert.equal(Buffer.from(publicKey, "base64").length, 32)
  const data = Buffer.from("an archive")
  const sig = signData(data, privateKey(privateText))
  assert.ok(verifyData(data, sig, publicKey))
  assert.ok(!verifyData(Buffer.from("another archive"), sig, publicKey))
  assert.ok(!verifyData(data, sig, generate().publicKey))
  assert.ok(!verifyData(data, "bm90IGEgc2lnbmF0dXJl", publicKey))
})

test("a private key that is not Sparkle's form is refused", () => {
  for (const text of ["", "not base64!", Buffer.alloc(64).toString("base64"), "-----BEGIN"]) {
    assert.throws(() => privateKey(text), /not a Sparkle EdDSA private key/)
  }
})

test("an archive is signed only with the key Info.plist trusts, into <archive>.sig", () => {
  const plist = plistCopy()
  const { privateText, publicKey } = generate()
  const archive = join(tmp, "Retouche-0.5.0.zip")
  writeFileSync(archive, "zip bytes")
  assert.throws(() => signArchive(archive, privateText, plist), /has no SUPublicEDKey/)
  writeTrustedKey(plist, publicKey)
  assert.equal(trustedKey(plist), publicKey)
  assert.throws(
    () => signArchive(archive, generate().privateText, plist),
    /not the key Info\.plist trusts/,
  )
  const sig = signArchive(archive, privateText, plist)
  assert.equal(readFileSync(`${archive}.sig`, "utf8"), `${sig}\n`)
  assert.ok(verifyData(readFileSync(archive), sig, publicKey))
})

test("the command: generate (never over a file, 0600, Info.plist written), sign, verify", () => {
  const plist = plistCopy()
  const key = join(tmp, "sparkle.key")
  const gen = cli("generate", "--out", key, "--plist", plist, "--write-plist")
  assert.equal(gen.status, 0, gen.stderr)
  assert.equal(statSync(key).mode & 0o777, 0o600)
  assert.equal(trustedKey(plist), gen.stdout.trim())
  assert.equal(cli("public", "--key-file", key).stdout.trim(), gen.stdout.trim())
  const again = cli("generate", "--out", key)
  assert.equal(again.status, 1)
  assert.match(again.stderr, /never overwritten/)

  const archive = join(tmp, "cli.zip")
  writeFileSync(archive, "zip")
  assert.equal(cli("sign", archive, "--key-file", key, "--plist", plist).status, 0)
  const ok = cli("verify", archive, "--signature", `${archive}.sig`, "--plist", plist)
  assert.equal(ok.status, 0, ok.stderr)
  writeFileSync(archive, "zap")
  const bad = cli("verify", archive, "--signature", `${archive}.sig`, "--plist", plist)
  assert.equal(bad.status, 1)
  assert.match(bad.stderr, /does not match/)
})
