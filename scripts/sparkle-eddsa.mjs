#!/usr/bin/env node
// Release pipeline: Sparkle's EdDSA (Ed25519) key and signatures, in Node.js
// alone, so the signing job runs none of Sparkle's tools.
//
//   node scripts/sparkle-eddsa.mjs generate --out <file> [--write-plist]
//        a new key pair: the private key (base64 of its 32-byte seed, the form
//        Sparkle's `generate_keys -x` exports) into <file>, readable by you
//        alone; the public key printed, and written into Info.plist
//        (SUPublicEDKey) with --write-plist. Never overwrites a file.
//   node scripts/sparkle-eddsa.mjs public --key-file <file>
//        the public key of a private key
//   node scripts/sparkle-eddsa.mjs sign <archive> --key-file <file> [--plist <Info.plist>]
//        <archive>.sig: the archive's signature, base64 (an appcast's
//        sparkle:edSignature). Refused unless the key is the one Info.plist
//        trusts; the signature is verified before it is written.
//   node scripts/sparkle-eddsa.mjs verify <archive> --signature <file> [--plist <Info.plist>]
//        exits 0 when the signature is good for the key Info.plist trusts
//
// Info.plist is RetoucheApp/Retouche/Info.plist unless --plist names another.
// An installed app checks every update against that key: lose the private
// key and no installed copy can ever be updated again.
import { createPrivateKey, createPublicKey, generateKeyPairSync, sign, verify } from "node:crypto"
import { existsSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { fileURLToPath } from "node:url"

const REPO = join(import.meta.dirname, "..")
export const INFO_PLIST = join(REPO, "RetoucheApp", "Retouche", "Info.plist")
const PKCS8_PREFIX = Buffer.from("302e020100300506032b657004220420", "hex")
const SPKI_PREFIX = Buffer.from("302a300506032b6570032100", "hex")

export class KeyError extends Error {}

/** A private key object from Sparkle's text form: base64 of the 32-byte seed. */
export function privateKey(text) {
  const seed = Buffer.from((text ?? "").trim(), "base64")
  if (seed.length !== 32 || seed.toString("base64") !== (text ?? "").trim()) {
    throw new KeyError(
      "not a Sparkle EdDSA private key (base64 of a 32-byte seed, as `generate_keys -x` exports it)",
    )
  }
  return createPrivateKey({ key: Buffer.concat([PKCS8_PREFIX, seed]), format: "der", type: "pkcs8" })
}

/** The public key, as SUPublicEDKey writes it: base64 of its 32 bytes. */
export function publicKeyOf(key) {
  const der = createPublicKey(key).export({ format: "der", type: "spki" })
  return der.subarray(SPKI_PREFIX.length).toString("base64")
}

function publicKeyObject(base64) {
  const raw = Buffer.from(base64, "base64")
  if (raw.length !== 32) throw new KeyError(`"${base64}" is not an EdDSA public key`)
  return createPublicKey({ key: Buffer.concat([SPKI_PREFIX, raw]), format: "der", type: "spki" })
}

/** `{ privateText, publicKey }` of a new pair. */
export function generate() {
  const { privateKey: key } = generateKeyPairSync("ed25519")
  const der = key.export({ format: "der", type: "pkcs8" })
  return { privateText: der.subarray(PKCS8_PREFIX.length).toString("base64"), publicKey: publicKeyOf(key) }
}

/** The base64 signature of `data`. */
export function signData(data, key) {
  return sign(null, data, key).toString("base64")
}

/** Whether `signature` (base64) is `data`'s for the public key `publicKey` (base64). */
export function verifyData(data, signature, publicKey) {
  const sig = Buffer.from((signature ?? "").trim(), "base64")
  return sig.length === 64 && verify(null, data, publicKeyObject(publicKey), sig)
}

const PLIST_KEY = /(<key>SUPublicEDKey<\/key>\s*<string>)([^<]*)(<\/string>)/

/** The public key Info.plist trusts; throws when it has none. */
export function trustedKey(plist) {
  const key = PLIST_KEY.exec(readFileSync(plist, "utf8"))?.[2].trim()
  if (!key) throw new KeyError(`${plist} has no SUPublicEDKey: the app trusts no update`)
  return key
}

/** Writes `publicKey` as Info.plist's SUPublicEDKey. */
export function writeTrustedKey(plist, publicKey) {
  const xml = readFileSync(plist, "utf8")
  if (!PLIST_KEY.test(xml)) throw new KeyError(`${plist} has no SUPublicEDKey entry`)
  writeFileSync(plist, xml.replace(PLIST_KEY, `$1${publicKey}$3`))
}

/** Signs `archive` into `archive.sig` with the key Info.plist trusts; returns the signature. */
export function signArchive(archive, keyText, plist = INFO_PLIST) {
  const key = privateKey(keyText)
  const trusted = trustedKey(plist)
  if (publicKeyOf(key) !== trusted) {
    throw new KeyError(
      "SPARKLE_PRIVATE_KEY is not the key Info.plist trusts (SUPublicEDKey): installed apps would refuse the update",
    )
  }
  const data = readFileSync(archive)
  const signature = signData(data, key)
  if (!verifyData(data, signature, trusted)) throw new KeyError("the signature made does not verify")
  writeFileSync(`${archive}.sig`, `${signature}\n`)
  return signature
}

function main(argv) {
  const [cmd, ...rest] = argv
  const flag = (name) => {
    const i = rest.indexOf(name)
    return i === -1 ? undefined : rest[i + 1]
  }
  const plist = flag("--plist") ?? INFO_PLIST
  const keyText = () => {
    const file = flag("--key-file")
    if (!file) throw new KeyError("--key-file is required")
    return readFileSync(file, "utf8")
  }
  if (cmd === "generate") {
    const out = flag("--out")
    if (!out) throw new KeyError("--out is required")
    if (existsSync(out)) throw new KeyError(`${out} exists: a key is never overwritten`)
    const { privateText, publicKey } = generate()
    writeFileSync(out, `${privateText}\n`, { mode: 0o600, flag: "wx" })
    if (rest.includes("--write-plist")) writeTrustedKey(plist, publicKey)
    console.log(publicKey)
  } else if (cmd === "public") {
    console.log(publicKeyOf(privateKey(keyText())))
  } else if (cmd === "sign") {
    const archive = rest[0]
    if (!archive || archive.startsWith("--")) throw new KeyError("sign <archive> --key-file <file>")
    signArchive(archive, keyText(), plist)
    console.error(`sparkle-eddsa: ${archive}.sig`)
  } else if (cmd === "verify") {
    const archive = rest[0]
    const sigFile = flag("--signature")
    if (!archive || !sigFile) throw new KeyError("verify <archive> --signature <file>")
    if (!verifyData(readFileSync(archive), readFileSync(sigFile, "utf8"), trustedKey(plist))) {
      throw new KeyError(`${archive}: the signature does not match the key Info.plist trusts`)
    }
  } else {
    throw new KeyError("usage: sparkle-eddsa.mjs generate|public|sign|verify (see the file's header)")
  }
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  try {
    main(process.argv.slice(2))
  } catch (e) {
    console.error(`sparkle-eddsa: ${e instanceof KeyError ? e.message : (e?.stack ?? e)}`)
    process.exit(1)
  }
}
