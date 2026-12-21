# iCloud sync

With **Sync with iCloud** on (Settings → General), every Mac signed in to the same iCloud account has the same remarks: you capture on the Mac you test on, Claude works on another one, and each sees what the other did within seconds.

## How it works

- **The private database of your iCloud account**, in a zone named `Retouche` of the container `iCloud.app.retouche.Retouche`. Nothing goes through a server of ours, and nobody else can read it.
- **`CKSyncEngine`**, in the app (`RetoucheApp/Retouche/Sync/SyncController.swift`). The app must be open to sync: turn on *Open Retouche at login* on both Macs.
- **When**: a change leaves within two seconds. The other Mac hears of it through a push, and fetches it. Pushes can get lost, and a resumed engine fetches only after one, so the app also fetches the zone's changes itself: at launch, every minute, and when its menu opens.
- **The MCP server and the CLI do not change.** They write to the database of their Mac, as before. Every write, whichever process makes it, records the shared records it changed in the `sync_outbox` table, in the same transaction; the app hands them to the engine every two seconds.
- **What travels**: projects (key, name, detection rules), captures (with the original image, and the clip and its storyboard when there are some, as assets), remarks and their history, checklists. Each Mac keeps its own repository folders, and draws the focus and close-up images of a capture it received.
- **Deleting a project** (Settings → Projects) deletes it on every Mac. Its captures, remarks and history leave iCloud; its own record stays there, carrying only the date of the deletion, so a Mac that was offline deletes it too when it comes back. Nothing else is ever deleted.

The merging is in `RetoucheCore` (`Sync/RetoucheStore+Sync.swift`), tested by `swift test` without iCloud:

- **History**: the events of both Macs add up; none conflicts.
- **Status**: worked out from the whole history (`RemarkReplay`), in date order: a status change applies when the transition rules allow it from the status reached so far. One that no longer does (Claude hands over a remark you discarded meanwhile on the other Mac) stays in the history, marked *not applied*. The same history gives the same status on every Mac.
- **Sorting** (bug or impression, category, priority): each change is an event that holds the whole of it, and the latest wins.
- **Checklists**: merged item by item, each with the result set last. Put away on one Mac, a checklist is put away everywhere.
- **Versions**: an event of a kind this version does not know waits in `sync_inbox` for an update. A migration that adds something to sync can delete the zone's change token, so the Mac reads the whole zone once more after the update (see `v8-checklists`).
- **Numbers**: two remarks created offline on two Macs may get the same number. The one created first keeps it; the other takes the next free number, and its history keeps its former ID.
- **Projects**: the same key is the same project. Name and rules follow the latest change.
- **Archives** (Export and Import Remarks) carry the same records by hand, and import them through the same merge, with two differences: what a Mac has is never overwritten (a project's name, a remark's number), and an archive never deletes anything.
- **Deletions**: a record of a deleted project made before the deletion (a remark captured offline on the other Mac) is left aside wherever it arrives, and removed from iCloud. A project made again with the same key after the deletion is a new one, and syncs as usual.

## Setup, on the Apple Developer portal

CloudKit needs the app signed with an App ID that has iCloud, and a provisioning profile. All of it belongs to the team whose Developer ID signs the releases: if your Apple account is in several teams, do it in that one.

1. **Identifiers → `+` → iCloud Containers**: `iCloud.app.retouche.Retouche`.
2. **Identifiers → the App ID `app.retouche.Retouche`**: turn on **iCloud** (with CloudKit, and assign the container above) and **Push Notifications**. Push lets one Mac tell the other at once that something changed.
3. **Profiles → `+` → Developer ID**: for this App ID, with the Developer ID Application certificate. This profile signs the releases: it goes in the `APPLE_PROVISIONING_PROFILE` secret ([Releasing](releasing.md#signing-and-notarizing)).
4. **Xcode → Settings → Accounts**: your developer account, for local builds with iCloud (below).

## Two environments

The container has two environments, with their own data and schema:

- **development**, for local builds signed with a Development profile;
- **production**, for releases, signed with the Developer ID profile.

A Mac on a release and a Mac on a local build do not see each other's remarks.

The development environment makes its schema as records arrive. Production does not: **before the first release with sync**, deploy the schema in the [CloudKit Console](https://icloud.developer.apple.com): CloudKit Database → the container → Deploy Schema Changes. It takes the record types of development (`Project`, `Capture`, `Remark`, `RemarkEvent`, `Checklist`), so a local build must have synced once. Deploy again whenever a new field travels.

## A local build with iCloud

A build signed ad hoc cannot carry iCloud: Settings shows *This build is not signed for iCloud*. To sync from a local build, in `RetoucheApp/Config/Local.xcconfig`:

```
DEVELOPMENT_TEAM = <the team of the App ID>
RETOUCHE_ICLOUD = YES
```

Then let Xcode make the Development profile and register the Mac:

```bash
xcodebuild -project RetoucheApp/Retouche.xcodeproj -scheme Retouche -configuration Debug \
  -derivedDataPath RetoucheApp/build -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
```

The app is signed with `Retouche-iCloud.entitlements`, against the development environment. To try sync without touching your data, give each instance a folder of its own with `RETOUCHE_HOME`:

```bash
open -n -a RetoucheApp/build/Build/Products/Debug/Retouche.app --env RETOUCHE_HOME=/tmp/retouche-a
```

Two instances on one Mac get no push from each other: CloudKit does not notify the device that made a change. They meet through the fetch every minute.

## What it does

The app logs what sync sends, receives and fails at:

```bash
log stream --predicate 'subsystem == "app.retouche.Retouche" AND category == "sync"' --info
```
