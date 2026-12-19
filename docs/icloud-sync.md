# iCloud sync

With **Sync with iCloud** on (Settings → General), every Mac signed in to the same iCloud account has the same remarks: you capture on the Mac you test on, Claude works on another one, and each sees what the other did within seconds.

## How it works

- **The private database of your iCloud account**, in a zone named `Retouche` of the container `iCloud.app.retouche.Retouche`. Nothing goes through a server of ours, and nobody else can read it.
- **`CKSyncEngine`**, in the app (`RetoucheApp/Retouche/Sync/SyncController.swift`). The app must be open to sync: turn on *Open Retouche at login* on both Macs.
- **The MCP server and the CLI do not change.** They write to the database of their Mac, as before. Every write, whichever process makes it, records the shared records it changed in the `sync_outbox` table, in the same transaction; the app hands them to the engine every two seconds.
- **What travels**: projects (key, name, detection rules), captures (with the original image as an asset), remarks and their history. Each Mac keeps its own repository folders, and draws the focus and close-up images of a capture it received.
- **Nothing is deleted**, so only additions and changes travel.

The merging is in `RetoucheCore` (`Sync/RetoucheStore+Sync.swift`), tested by `swift test` without iCloud:

- **History**: the events of both Macs add up; none conflicts.
- **Status**: worked out from the whole history (`RemarkReplay`), in date order: a status change applies when the transition rules allow it from the status reached so far. One that no longer does (Claude hands over a remark you discarded meanwhile on the other Mac) stays in the history, marked *not applied*. The same history gives the same status on every Mac.
- **Numbers**: two remarks created offline on two Macs may get the same number. The one created first keeps it; the other takes the next free number, and its history keeps its former ID.
- **Projects**: the same key is the same project. Name and rules follow the latest change.

## Setup, on the Apple Developer portal

CloudKit needs the app signed with an App ID that has iCloud, and a provisioning profile.

1. **Identifiers → `+` → iCloud Containers**: `iCloud.app.retouche.Retouche`.
2. **Identifiers → the App ID `app.retouche.Retouche`**: turn on **iCloud** (with CloudKit, and assign the container above) and **Push Notifications**. Push lets one Mac tell the other at once that something changed.
3. **Profiles → `+` → Developer ID**: for this App ID, with the Developer ID Application certificate. This profile signs the releases.
4. **To try sync from a local build**: sign in to your developer account in Xcode (Settings → Accounts). A Development profile then signs a local build with iCloud, against the container's *development* environment.

Releases use the container's **production** environment: before the first release with sync, deploy the schema to production in the [CloudKit Console](https://icloud.developer.apple.com) (Schema → Deploy Schema Changes). The development environment gets the schema when a development build saves its first records.

A build signed without iCloud, such as a local build signed ad hoc, keeps the switch off, with *This build is not signed for iCloud*.
