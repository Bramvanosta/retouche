# CI and releases

The app installed in `/Applications` comes from one place: a GitHub release, built, signed with a Developer ID and notarized by the release workflow. It then updates itself with [Sparkle](https://sparkle-project.org). Everything runs on GitHub Actions, from the workflows in `.github/workflows/`:

| Workflow | When | What |
|---|---|---|
| `ci.yml` | push to `main`, pull requests | `swift test` in `Packages/RetoucheCore` and in `retouche-mcp`; the app built as a release builds it; the tests of `scripts/` |
| `release.yml` | version tags | checks the tag is a commit of `main` whose CI passed, creates the GitHub release as a draft, builds the app **without any secret**, signs and notarizes it on a fresh runner of the `release` environment, attaches it, then publishes the release, the update and the Homebrew casks |

The workflows use their own `GITHUB_TOKEN`: there is no token to create or rotate.

## CI

- **core**: `swift test` in `Packages/RetoucheCore`.
- **mcp**: `swift test` in `retouche-mcp`, its end-to-end run included, at the versions of its `Package.resolved`.
- **app**: `scripts/build-app.sh`, the build a release makes (below), without a tag.
- **scripts**: `node --test "scripts/*.test.mjs"`: the release scripts against stand-ins, and the workflows against their rules.

Every job runs on `macos-26` with one Xcode, named by `DEVELOPER_DIR` (`/Applications/Xcode_26.6.app`) in both workflows; a test holds them to the same one. To bump it, change both, and check the runner image lists that Xcode.

**Pinned actions**: every action is pinned to the commit of an exact release, the tag written beside it (`# v5.1.0`). `scripts/fixtures/action-pins.mjs` lists them, and `scripts/workflows.test.mjs` holds every workflow to that list. The same test checks that checkouts keep no credential, that no `${{ }}` sits inside a script, that write permissions belong to jobs, that secrets appear only in the `release` environment's jobs of `release.yml`, and that no build tool runs where a secret is. To bump an action, resolve the new tag's commit (`gh api repos/<owner>/<repo>/git/ref/tags/<tag>`, dereferencing an annotated tag) and change both.

### The build

`scripts/build-app.sh [<tag>]` is the one build of the app, for CI and releases, and on a laptop too:

1. `xcodegen generate` (CI installs XcodeGen with `scripts/install-xcodegen.sh`: a pinned release, its archive checked against its sha256);
2. `RetoucheApp/Package.resolved` copied into the generated project, then `xcodebuild -onlyUsePackageVersionsFromResolvedFile`: KeyboardShortcuts, Sparkle and GRDB at exactly those versions. `retouche-mcp`, built by the *Embed retouche-mcp* phase, is held to `retouche-mcp/Package.resolved` the same way (`RETOUCHE_LOCKED_PACKAGES=YES`);
3. Release, universal (Apple Silicon and Intel, `retouche-mcp` and the Safari extension included, checked by `lipo`), signed ad hoc, without the `get-task-allow` entitlement Xcode adds to ad hoc builds.

With a tag, the version comes from it (below). A build without one keeps `Config/Base.xcconfig`'s version and has no update feed, so it never updates itself.

**Updating a package**: `scripts/build-app.sh --update-packages` resolves the app's packages again, to the newest versions `project.yml` allows, and writes `RetoucheApp/Package.resolved`; commit it. For `retouche-mcp`: `swift package update` in `retouche-mcp`, and commit its `Package.resolved`. A package added to `project.yml` or to `RetoucheCore` without its resolved file updated fails the build, in CI first.

## Releasing

```bash
git tag -a v0.1.0-rc.1 -m "Retouche 0.1.0-rc.1" && git push origin v0.1.0-rc.1    # pre-release
git tag -a v0.1.0 -m "Retouche 0.1.0"           && git push origin v0.1.0         # release
```

Tags are annotated (`-a`): they keep who tagged and when.

Tag a commit of `main` once its CI has passed: `release.yml` checks it (`scripts/check-release-commit.sh`) and stops otherwise. A tag pushed right after `main` waits for that CI, up to 25 minutes; past that, re-run the failed job once it is green.

Write the CHANGELOG section, with its summary paragraph, **before** tagging a release: the release page and the update window both take their text from the tag.

**The tag is the version.** `scripts/version.mjs` reads it, and `scripts/build-app.sh` hands it to `xcodebuild` on its command line, which wins over `Config/Base.xcconfig` and `Local.xcconfig`. Nothing is bumped by hand, and nothing is committed back.

| Tag | `CFBundleShortVersionString` | `CFBundleVersion` | GitHub release | Update channel |
|---|---|---|---|---|
| `v0.2.0-beta.3` | `0.2.0-beta.3` | `20003` | pre-release | beta |
| `v0.2.0-rc.1` | `0.2.0-rc.1` | `20050` | pre-release | beta |
| `v0.2.0` | `0.2.0` | `20099` | release, the latest | default |

Sparkle decides what is newer by `CFBundleVersion`, so it grows with every tag: `MAJOR × 1000000 + MINOR × 10000 + PATCH × 100`, plus 1 to 49 for `beta.1` to `beta.49`, 50 to 98 for `rc.1` to `rc.49`, and 99 for the release itself. A tag of another form (minor or patch of 100 or more, `-alpha`, `+build`) fails the run before anything is built.

`release.yml` runs in five jobs. The signing keys never share a runner with code from a dependency (see [What the workflow trusts](#what-the-workflow-trusts)), so the app is **built** by a job that holds no secret, then **signed** by a job on a fresh runner that runs this repository's scripts only:

| Job | Runner | Holds | Does |
|---|---|---|---|
| **release** | `ubuntu-24.04` | the `release` environment, but sees each secret only as *set or not* | checks the tag (`scripts/version.mjs`) and the commit (above); checks what the environment holds, each set all or nothing (`scripts/release-preflight.mjs`: a partial set fails the run here, naming what is missing); creates the release as a **draft** (a pre-release for `-beta` and `-rc`), or updates it on a re-run. Its notes are the summary paragraph of the version's section of `CHANGELOG.md`, when there is one, then how to install. |
| **build** | `macos-26` | nothing: no secret, no variable, no environment, `contents: read` | `scripts/build-app.sh <tag>`, with the update feed in `Info.plist` when updates are on. Packs the app with `/usr/bin/tar` (the links kept), gives its sha256 as the job's output, uploads it as an artifact. |
| **sign** | a fresh `macos-26` | the `release` environment: the Apple set and the EdDSA key | checks the artifact against the build job's sha256 before unpacking it; imports the certificate into a temporary keychain (`scripts/ci-keychain.sh`); `scripts/sign-macos.mjs` (below); then the update archive's EdDSA signature (`scripts/sparkle-eddsa.mjs`). The keychain and every key file are removed in a last step that always runs. |
| **attach** | `ubuntu-24.04` | `contents: write`, and `id-token: write` with `attestations: write` for the attestations; no signing secret | checks the signing job's files against its sums, then `scripts/attach-release.sh`: `SHA256SUMS.txt` and `gh release upload --clobber`. Then a **build provenance attestation** of every file that ships (the DMG and the update archive, not the `.sig`), by `actions/attest-build-provenance`. |
| **publish** | `ubuntu-24.04` | the `release` environment: the tap's deploy key | only for a Developer ID build: makes the release public (and the latest one, for a release), publishes the update (`scripts/appcast.mjs`), then updates the Homebrew tap. The tap comes last and its failure fails nothing: the release and the update are out by then. |

`scripts/sign-macos.mjs`, in order:

1. the app must be the tag's version, and universal;
2. every piece of code it carries is signed inside-out with the Developer ID, the hardened runtime and a secure timestamp. That means Sparkle's `Installer.xpc` and `Downloader.xpc` (its entitlements kept), `Autoupdate`, `Updater.app` and `Sparkle.framework`, in the order Sparkle's documentation gives, then `retouche-mcp`, then the Safari extension (`RetoucheSafari.appex`, with the entitlements of `RetoucheApp/RetoucheSafari/RetoucheSafari.entitlements`: its sandbox, and the one port it reaches the app on), then the app. The app carries the Developer ID provisioning profile (`Contents/embedded.provisionprofile`) and the entitlements of `RetoucheApp/Retouche/Retouche-DeveloperID.entitlements`, read from the checkout, `$(TEAM_ID)` replaced by `APPLE_TEAM_ID`: Apple events, and iCloud on the container's production environment ([iCloud sync](icloud-sync.md)). Before anything is signed, the profile must be a Developer ID profile of the team, for the app's bundle ID, not expired, allowing every entitlement Apple restricts (the identifiers, iCloud, push). Any other Mach-O file in the app, or one of these missing, stops the signature: teach `NESTED` about it first;
3. the app is notarized as a `ditto` zip with the App Store Connect key, then stapled;
4. the update archive `Retouche-<version>.zip` is made from the stapled app, the way Sparkle asks (`ditto -c -k --sequesterRsrc --keepParent`);
5. the DMG `Retouche-<version>.dmg` (the app and a link to Applications) is made by `hdiutil`, signed, notarized and stapled;
6. the checks: `codesign --verify --deep --strict`, `APPLE_TEAM_ID`, the Developer ID and the hardened runtime on every signature, the entitlements of the app and of its Safari extension, value for value, and the app's profile, Gatekeeper (`spctl`: accepted, `source=Notarized Developer ID`) for the app and the DMG, and both tickets.

The sign job runs no build tool, no package and no Homebrew: checkout, Node (`actions/setup-node`), the artifact, then `node scripts/sign-macos.mjs`, `node scripts/sparkle-eddsa.mjs`, `bash scripts/ci-keychain.sh` and the system's tools (`codesign`, `xcrun`, `hdiutil`, `spctl`, `ditto`, `xattr`, `lipo`, `security`, `/usr/bin/openssl`, `/usr/bin/tar`). Those scripts import Node.js built-ins only; `scripts/workflows.test.mjs` walks their imports and fails on anything else.

**Without the Apple set** the run still goes through: the app is signed ad hoc and attached to a **draft** release, which stays a draft. Nothing is published: no public release, no update, no cask. It rehearses the pipeline, and you can download the draft's DMG to try it (see the end of [Signing and notarizing](#signing-and-notarizing)).

**Re-runs.** Re-running a job replaces what it attached, public release or not: keep the repository's *immutable releases* setting off (the update feed replaces its asset at every release too). There is one exception. Once `publish` has put a version in the appcast, installed copies are told to download its `Retouche-<version>.zip` and check it against the signature the appcast carries. From then on, a re-run of the signing and attach jobs **keeps the published archive and `.sig`**: `attach-release.sh` downloads them, checks them against the app's public key, lists them in the sums and does not upload them again. It replaces only the DMG. A re-run can never make the feed serve another archive than the one it already points at; a fixed update is a new version.

## Secrets: the `release` environment

The signing secrets live in the **`release` environment** (Settings → Environments → `release`), not in the repository's secrets. Only the jobs that name the environment (`release`, `sign`, `publish`) can read them, and only on a `v*` tag (the environment's deployment rule, below). Each set is optional, and all or nothing: a set with some of its secrets fails the `release` job, naming the missing ones.

| Set | Secrets | Without it |
|---|---|---|
| Apple | `APPLE_CERTIFICATE`, `APPLE_CERTIFICATE_PASSWORD`, `APPLE_SIGNING_IDENTITY`, `APPLE_TEAM_ID`, `APPLE_API_KEY`, `APPLE_API_ISSUER`, `APPLE_API_KEY_P8`, `APPLE_PROVISIONING_PROFILE` | the app is signed ad hoc and the release **stays a draft**: no update, no cask |
| Updates | `SPARKLE_PRIVATE_KEY` | the update archive is not made, and the appcast does not move |
| Tap | `HOMEBREW_TAP_DEPLOY_KEY` | the Homebrew casks are not updated |

The updates set also needs the public key in `RetoucheApp/Retouche/Info.plist` (`SUPublicEDKey`): with the secret but without the key, the `release` job fails.

### Signing and notarizing

It needs a paid Apple Developer account. The same certificate and API key can sign several apps:

1. developer.apple.com → Certificates → **Developer ID Application**; install it, then export it from Keychain Access **with its private key and Apple's Developer ID intermediate certificate** as a `.p12` with a password.
2. App Store Connect → Users and Access → Integrations → **App Store Connect API** → a *Team key* with the *Developer* role; download its `AuthKey_<id>.p8` (once only) and note its key id and the issuer id.
3. The App ID `app.retouche.Retouche` with iCloud, and its **Developer ID** provisioning profile: the steps are in [iCloud sync](icloud-sync.md#setup-on-the-apple-developer-portal). The profile lasts years, but a change of the App ID's capabilities makes a new one: replace the secret.
4. Secrets of the `release` environment:
   - `APPLE_CERTIFICATE` = `base64 -i cert.p12`
   - `APPLE_CERTIFICATE_PASSWORD` = that password
   - `APPLE_SIGNING_IDENTITY` = `Developer ID Application: <Name> (<TEAMID>)`
   - `APPLE_TEAM_ID`
   - `APPLE_API_KEY` = the key id
   - `APPLE_API_ISSUER` = the issuer id
   - `APPLE_API_KEY_P8` = the content of the `.p8`
   - `APPLE_PROVISIONING_PROFILE` = `base64 -i Retouche_Developer_ID.provisionprofile`

   Then delete the files.

In the sign job, the certificate goes into a temporary keychain (`scripts/ci-keychain.sh`). The private key is imported **non-extractable** (`-x`: codesign may use it, nothing can export it). Every password reaches `security` on its standard input rather than its command line. The keychain is deleted in a final step that always runs. The `.p8` and the profile are `0600` files under `$RUNNER_TEMP`, removed with it.

An ad hoc build is quarantined once downloaded, and macOS answers *"Apple could not verify that Retouche.app is free of malware"*. For a draft you trust: `xattr -dr com.apple.quarantine /Applications/Retouche.app`, or System Settings → Privacy & Security → *Open Anyway* right after the refused launch.

### The update key

Sparkle installs an update only if its archive is signed by the private half of the EdDSA key whose public half is in the app (`SUPublicEDKey`). Generate the pair once, with Node alone (nothing to install):

```bash
node scripts/sparkle-eddsa.mjs generate --out ~/Desktop/retouche-sparkle.key --write-plist
```

It writes the private key into that file (readable by you alone, never over an existing file) and the public key into `RetoucheApp/Retouche/Info.plist`. Then:

1. commit `Info.plist`: the public key is public;
2. `gh secret set SPARKLE_PRIVATE_KEY --env release < ~/Desktop/retouche-sparkle.key`;
3. put the file's content in your password manager, then delete the file.

**Lose the private key and installed apps can never be updated again**: they trust that key only. The key has no password; its form is the one Sparkle's own `generate_keys -x` exports, so Sparkle's tools can use it too. `scripts/sparkle-eddsa.mjs` signs in Node.js alone, so the sign job runs none of Sparkle's tools. Its signatures were checked against Sparkle's `sign_update`, and a test holds it to Ed25519's published test vector. Before writing a `.sig` it checks the key is the one `Info.plist` trusts, then verifies the signature it made.

### The Homebrew tap

[`Bramvanosta/homebrew-tap`](https://github.com/Bramvanosta/homebrew-tap) holds two casks of the DMG: `retouche` follows releases, `retouche@beta` follows every version, pre-releases and releases, so it is never behind `retouche`. Both say `auto_updates true`: Sparkle updates the app, and Homebrew leaves it be. The `publish` job writes the casks of the tag (`scripts/homebrew-cask.mjs`, with the DMG's checksum from `SHA256SUMS.txt`; a cask never moves back to an older version) and pushes them to the tap with `HOMEBREW_TAP_DEPLOY_KEY`, the private half of an SSH deploy key that may write to the tap and to nothing else.

GitHub accepts a deploy key on one repository only, so the tap has one key, which every app's release environment uses: set `HOMEBREW_TAP_DEPLOY_KEY` to the private key the other apps' environments already hold. A new key replaces it everywhere: `ssh-keygen -t ed25519 -N "" -f tap_key`, `gh repo deploy-key add tap_key.pub --repo Bramvanosta/homebrew-tap --allow-write`, then `gh secret set HOMEBREW_TAP_DEPLOY_KEY --env release < tap_key` in each repository, and delete both files.

## GitHub settings, by hand

The workflows write none of these; the repository's owner sets them once, in the repository's settings.

1. **The environment.** Settings → Environments → *New environment* → `release`.
   - *Deployment branches and tags* → *Selected branches and tags* → add a rule of type **Tag** with the pattern `v*`, and nothing else: a run from a branch, a pull request or any other tag cannot reach its secrets.
   - *Environment secrets*: the sets above. No repository secret of the same names: a repository secret is readable by any job of any workflow that names it, on any branch.
   - No *required reviewers*, unless you want to approve every release by hand: each of the three jobs that name the environment would wait for it.
2. **A ruleset on the tags.** Settings → Rules → Rulesets → *New tag ruleset*: target the pattern `v*`, enforcement *Active*, rules *Restrict creations*, *Restrict updates* and *Restrict deletions*, and add the *Repository admin* role to the bypass list. Only an admin can then push, move or delete a version tag, which is what deploys to the environment. The feed's tag, `update-feed`, is outside that pattern: the `publish` job creates it with the feed's release.
3. **Main.** Settings → Rules → Rulesets → *New branch ruleset* on the default branch: *Require a pull request before merging*, *Require status checks to pass* (the jobs of `ci.yml`: `core`, `mcp`, `app`, `scripts`), *Block force pushes*, *Restrict deletions*. A tag must be a commit of `main` whose CI passed (`scripts/check-release-commit.sh`): main's protection is what makes that mean something.
4. **Immutable releases** stays off (Settings → General → Releases): see *Re-runs* above.

## Updates

The app checks for updates with Sparkle 2: by itself once a day (`SUEnableAutomaticChecks`, set so that it never asks first), and from *Check for Updates…* in its menu bar menu (`RetoucheApp/Retouche/Updater.swift`). Sparkle shows the notes and installs only when you click *Install*. The feed lives on one fixed release, **`update-feed`**, whose asset is replaced at every publication:

```
releases/download/<tag>/Retouche-<version>.zip          what Sparkle downloads, made from the stapled app
releases/download/<tag>/Retouche-<version>.zip.sig      its EdDSA signature
releases/download/update-feed/appcast.xml               the feed (SUFeedURL)
```

(all under `https://github.com/Bramvanosta/retouche/`). `update-feed` is marked pre-release, so it is never shown as the latest release; the first publication creates it.

- **Two channels, one feed.** A pre-release's item carries `<sparkle:channel>beta</sparkle:channel>`. A release build follows the default channel only, so it is never offered a pre-release. A pre-release build (its version has a `-`) also follows `beta`, so it gets the next pre-release and the final release. The whole flow can be rehearsed with two `-rc` tags before a release.
- **Who publishes.** The `publish` job, once the release is public: `scripts/appcast.mjs <tag>` builds the version's item from the attached archive (its size, its URL, the `.sig`), adds it to the appcast (replacing an item of the same build), keeps the ten newest items and no pre-release older than the newest release, and replaces `appcast.xml` through a temporary name, so the feed is never missing while it is rewritten. Sparkle takes the newest item it may, by `sparkle:version`, so publishing an older tag again never moves anyone back.
- **Only release builds update.** `scripts/build-app.sh` puts the feed in `Info.plist` only for a tag with updates on. A local or CI build has none, and its *Check for Updates…* item stays disabled.
- **The notes** are decided at release time, from `CHANGELOG.md` as it is at the tag: the **summary paragraph** of the version's section (what stands between `## [X.Y.Z]` and its first `###`), as HTML in Sparkle's window, with a link to the release page. Without a summary, the bold lead of each bullet (eight at most); a pre-release has no section, so it says `Retouche X.Y.Z-rc.N`.
- **Trust.** Sparkle checks the archive's EdDSA signature against the key in the installed app, and that the new app is signed by the same Developer ID team. Whoever controls the downloads can withhold an update, never forge one.
- **Public downloads only.** An installed app downloads without credentials: the repository is public.
- Replaying a publication by hand (the release must be public): `GITHUB_TOKEN=$(gh auth token) GITHUB_REPOSITORY=Bramvanosta/retouche node scripts/appcast.mjs v0.1.0`.

## Verifying a download

Each release has its `SHA256SUMS.txt`, and each file a build provenance attestation:

```bash
gh attestation verify Retouche-0.1.0.dmg --repo Bramvanosta/retouche
```

It checks the file's sha256 against an attestation GitHub keeps, signed for a run of this repository's `release.yml`. `--signer-workflow Bramvanosta/retouche/.github/workflows/release.yml` and `--source-ref refs/tags/v0.1.0` narrow it to that workflow and that tag. The app is also signed with the Developer ID and notarized (`spctl -a -vv /Applications/Retouche.app`), and Sparkle checks every update against the key in the app.

## What the workflow trusts

- It runs on pushed `v*` tags only, never on a pull request, with read-only permissions by default. `contents: write` goes only to the three jobs that call `gh` (`release`, `attach`, `publish`), which run no build tool, and the job token only to the steps that call `gh` or publish the update. Every action is GitHub's own, pinned to the commit of an exact release. Checkouts keep no credential, and no `${{ }}` is expanded inside a script (values come through `env:`).
- **The signing keys never share a runner with code from a dependency.** On a hosted runner every step of a job runs as the same user, and a process one step leaves behind lives until the job ends: it can read the other processes' environments, the files written for signing, and use an unlocked keychain. So the build job, which runs the dependencies' code (SwiftPM, package plugins, XcodeGen), holds no secret, no variable and no environment. The sign job, which holds the keys, runs on a fresh runner and runs only this repository's scripts, whose imports are Node.js built-ins, and the system's tools.
- **What the build job built is what gets signed.** The sign job checks that the artifact is the very file the build job packed (its sha256, passed as a job output), and signs it. It trusts the build itself: a compromised dependency could still put its own code into the app, which would then be signed and notarized. What holds today: every package is the version its `Package.resolved` names (the app's and `retouche-mcp`'s), fetched afresh, never from a cache; XcodeGen is a pinned release checked against its sha256; Xcode is the runner image's, named by its version. What it does not cover: a package whose pinned version is itself malicious, Sparkle's prebuilt binary (as its release ships it), and the runner image.
- **Build provenance attestations.** The `attach` job attests every file that ships: a Sigstore-signed statement, kept by GitHub, that this file (its sha256) came out of `release.yml` in this repository, at this tag and commit, in this run. It proves where and from what a file was built, not that the code was harmless. The OIDC token that signs the attestations is minted in `attach`, which runs no build tool and holds no signing key.
- `scripts/workflows.test.mjs` reads both workflows and holds them to these rules, each with a mutation of the workflow it must catch. The scripts have their own tests against stand-ins (`sign-macos.test.mjs`, `ci-keychain.test.mjs`, `attach-release.test.mjs`, `appcast.test.mjs`, `sparkle-eddsa.test.mjs`, `release-preflight.test.mjs`, `homebrew-cask.test.mjs`, `version.test.mjs`): no test reaches the real keychain, Apple or GitHub.
- **Only a real run proves the whole chain.** Tested on a laptop: the build (`scripts/build-app.sh v0.1.0-rc.1`, universal, the feed in `Info.plist`), and `sign-macos.mjs` ad hoc on that app (the nested code as `NESTED` expects, `codesign --verify --deep --strict`, the entitlements, the DMG and the update archive). Tested with stand-ins only, and so first proven by the first tag:
  - the runners and their Xcode;
  - the import of the real `.p12` into a keychain;
  - `codesign` with the real identity and timestamp server, on Sparkle's helpers too;
  - notarization: the API key, Apple's answer, stapling;
  - `spctl`'s verdict on the real app and DMG;
  - the artifact upload and download between jobs;
  - the environment's deployment rule;
  - `gh release` and the appcast against the real releases;
  - the attestation itself;
  - an update from one signed version to the next.

  Make the first tag a pre-release (`v0.1.0-rc.1`): it goes through every job, and the beta channel only. A second one (`v0.1.0-rc.2`) proves the update.
