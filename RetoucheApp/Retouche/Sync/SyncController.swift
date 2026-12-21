import AppKit
import CloudKit
import Foundation
import Observation
import os
import RetoucheCore
import Security

/// What the settings show about iCloud sync.
@MainActor
@Observable
final class SyncStatus {
    static let shared = SyncStatus()

    /// False in a build signed without iCloud (a local build signed ad hoc).
    let isAvailable = SyncController.isEntitled
    var isEnabled = false
    var lastSync: Date?
    var problem: String?
}

/// Syncs the database with the private iCloud database of the user's account, through
/// `CKSyncEngine`, so that the remarks of every Mac of the account are the same.
///
/// The store does the merging (see `RetoucheStore+Sync.swift`); this actor moves records:
/// it hands the changes every process queued (the MCP server's too) to the engine, turns
/// local records into `CKRecord`s when the engine sends them, and applies what it fetches.
/// A capture's original image travels as an asset; its other images are drawn on arrival.
actor SyncController: CKSyncEngineDelegate {
    static let shared = SyncController()

    /// `iCloud.<bundle ID>`, as registered on the Apple Developer portal.
    static let containerIdentifier = "iCloud.\(Bundle.main.bundleIdentifier ?? "app.retouche.Retouche")"
    private static let stateKey = "engineState"
    private static let zoneTokenKey = "zoneChangeToken"
    /// Records the server refused (a field the production schema lacks): sent again at the next launch.
    private static let refusedKey = "refusedRecords"
    private static let zoneID = CKRecordZone.ID(zoneName: "Retouche", ownerName: CKCurrentUserDefaultName)
    /// What sync does, for Console or `log stream --predicate 'subsystem == "app.retouche.Retouche"'`.
    private static let log = Logger(subsystem: "app.retouche.Retouche", category: "sync")

    /// Whether this build is signed with iCloud: without it, CloudKit stops the app.
    nonisolated static let isEntitled: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        return (value as? [String])?.contains("CloudKit") == true
    }()

    private let dataDirectory = RetoucheStore.defaultDirectory()
    private var store: RetoucheStore?
    private var engine: CKSyncEngine?
    private var drainTask: Task<Void, Never>?
    /// The latest server copy of each project and remark: their change tags let the next
    /// change of these records go through without a conflict. Captures and events never change.
    private var serverRecords: [String: CKRecord] = [:]

    // MARK: - Control

    /// Starts syncing when it is on. Called at launch.
    func start() async {
        guard Self.isEntitled, let store = openStore() else { return }
        let enabled = (try? store.isSyncEnabled()) ?? false
        await report { $0.isEnabled = enabled }
        guard enabled, engine == nil else { return }

        let saved = (try? store.syncSetting(Self.stateKey))
            .flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let container = CKContainer(identifier: Self.containerIdentifier)
        let engine = CKSyncEngine(CKSyncEngine.Configuration(
            database: container.privateCloudDatabase, stateSerialization: saved, delegate: self
        ))
        self.engine = engine
        Self.log.info("Started, \(saved == nil ? "first sync" : "resuming", privacy: .public)")
        if saved == nil {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        let refused = refusedRecords(in: store)
        if !refused.isEmpty {
            Self.log.info("\(refused.count) refused records to send again")
            engine.state.add(pendingRecordZoneChanges: refused.map {
                .saveRecord(CKRecord.ID(recordName: $0, zoneID: Self.zoneID))
            })
            try? store.setSyncSetting(Self.refusedKey, nil)
        }
        drain()
        // A resumed engine fetches only when a push says the database changed: what changed
        // while the app was closed is fetched now.
        Task { await self.fetch() }
        // The MCP server and the CLI write from their own processes: their changes are
        // picked up here, as the review window picks them up. A push can get lost: a fetch
        // every minute catches up, at the cost of one small request when nothing changed.
        drainTask = Task { [weak self] in
            var ticks = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await self?.drain()
                ticks += 1
                if ticks.isMultiple(of: 30) {
                    await self?.fetch()
                }
            }
        }
    }

    /// Turns sync on (sending every record at the first sync) or off (this Mac keeps its
    /// data; iCloud keeps its copy).
    func setEnabled(_ enabled: Bool) async {
        guard let store = openStore() else { return }
        do {
            try store.setSyncEnabled(enabled)
        } catch {
            await report { $0.problem = error.localizedDescription }
            return
        }
        if enabled {
            await report { $0.problem = nil }
            await start()
        } else {
            stop()
            await report {
                $0.isEnabled = false
                $0.problem = nil
            }
        }
    }

    /// Fetches and sends now, as when the menu opens.
    func syncNow() async {
        guard let engine else { return }
        drain()
        await fetch()
        try? await engine.sendChanges()
    }

    /// Fetches the zone's changes since the last fetch, apart from the engine, which asks the
    /// server only after a push. Records the engine fetches too are applied twice, which
    /// changes nothing.
    private func fetch() async {
        guard engine != nil, let store else { return }
        let database = CKContainer(identifier: Self.containerIdentifier).privateCloudDatabase
        var token = (try? store.syncSetting(Self.zoneTokenKey)).flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        do {
            var moreComing = true
            while moreComing {
                let changes = try await database.recordZoneChanges(inZoneWith: Self.zoneID, since: token)
                let records = changes.modificationResultsByID.values.compactMap { try? $0.get().record }
                if !records.isEmpty {
                    await receive(records)
                }
                try? store.forgetSyncRecords(changes.deletions.map(\.recordID.recordName))
                token = changes.changeToken
                moreComing = changes.moreComing
                let data = try NSKeyedArchiver.archivedData(withRootObject: changes.changeToken, requiringSecureCoding: true)
                try store.setSyncSetting(Self.zoneTokenKey, data)
            }
        } catch let error as CKError where error.code == .changeTokenExpired {
            try? store.setSyncSetting(Self.zoneTokenKey, nil)
        } catch let error as CKError where error.code == .zoneNotFound {
            // Not made yet: the engine saves it with the first records.
        } catch {
            Self.log.error("Fetching failed: \(error, privacy: .public)")
        }
    }

    private func stop() {
        drainTask?.cancel()
        drainTask = nil
        engine = nil
        serverRecords = [:]
    }

    private func openStore() -> RetoucheStore? {
        if store == nil {
            store = try? RetoucheStore.openDefault()
        }
        return store
    }

    private func report(_ change: @MainActor @Sendable (SyncStatus) -> Void) async {
        await MainActor.run { change(SyncStatus.shared) }
    }

    /// Hands the changes queued in the database to the engine, which sends them soon.
    private func drain() {
        guard let engine, let store else { return }
        guard let pending = try? store.pendingSyncChanges(), !pending.isEmpty else { return }
        engine.state.add(pendingRecordZoneChanges: pending.map {
            $0.isDeletion ? .deleteRecord(recordID($0.id)) : .saveRecord(recordID($0.id))
        })
        try? store.removePendingSyncChanges(pending)
        Self.log.info("\(pending.count) changes to send")
    }

    private func recordID(_ id: SyncRecordID) -> CKRecord.ID {
        CKRecord.ID(recordName: id.recordName, zoneID: Self.zoneID)
    }

    // MARK: - CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case let .stateUpdate(update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) {
                try? store?.setSyncSetting(Self.stateKey, data)
            }

        case let .accountChange(change):
            await accountChanged(change.changeType)

        case let .fetchedDatabaseChanges(changes):
            // The zone deleted: the user removed Retouche's data from iCloud. This Mac sends it all again.
            if changes.deletions.contains(where: { $0.zoneID == Self.zoneID }) {
                serverRecords = [:]
                try? store?.setSyncSetting(Self.zoneTokenKey, nil)
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
                try? store?.enqueueAllForSync()
                drain()
            }

        case let .fetchedRecordZoneChanges(changes):
            await receive(changes.modifications.map(\.record))
            // Records of a deleted project: one still waiting for another here is forgotten.
            try? store?.forgetSyncRecords(changes.deletions.map(\.recordID.recordName))

        case let .sentRecordZoneChanges(sent):
            await sentChanges(sent, engine: syncEngine)

        case .didFetchChanges, .didSendChanges:
            await report {
                $0.lastSync = Date()
                $0.problem = nil
            }

        case let .didFetchRecordZoneChanges(fetched):
            if let error = fetched.error {
                Self.log.error("Fetching failed: \(error, privacy: .public)")
                await report { $0.problem = error.localizedDescription }
            }

        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext,
        syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let changes = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { recordID in
            await self.record(for: recordID, engine: syncEngine)
        }
    }

    // MARK: - Sending

    /// The record as it stands on this Mac, on the latest server copy when there is one.
    private func record(for recordID: CKRecord.ID, engine: CKSyncEngine) -> CKRecord? {
        guard let id = SyncRecordID(recordName: recordID.recordName),
              let local = try? store?.syncRecord(for: id) else {
            engine.state.remove(pendingRecordZoneChanges: [.saveRecord(recordID)])
            return nil
        }
        let record = serverRecords[recordID.recordName] ?? CKRecord(recordType: id.type.rawValue, recordID: recordID)
        for key in record.allKeys() where local.fields[key] == nil && !SyncRecord.assets.contains(where: { $0.field == key }) {
            record[key] = nil
        }
        for (key, value) in local.fields {
            record[key] = Self.ckValue(value)
        }
        if id.type == .capture {
            for (field, path) in SyncRecord.assets where record[field] == nil {
                let file = dataDirectory.appendingPathComponent(path(id.id))
                if FileManager.default.fileExists(atPath: file.path) {
                    record[field] = CKAsset(fileURL: file)
                }
            }
        }
        return record
    }

    private func sentChanges(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) async {
        for record in sent.savedRecords {
            remember(record)
        }
        var serverCopies: [CKRecord] = []
        var retry: [CKRecord.ID] = []
        var refused: [String] = []
        var zoneMissing = false
        for failure in sent.failedRecordSaves {
            let recordID = failure.record.recordID
            let type = SyncRecordID(recordName: recordID.recordName)?.type
            switch failure.error.code {
            case .serverRecordChanged:
                // Another Mac saved it first: merge its copy, then send this Mac's version
                // of what can change (a project's name, a remark's number, a checklist's results) on top of it.
                if let server = failure.error.serverRecord {
                    remember(server)
                    serverCopies.append(server)
                }
                if type?.isMutable == true {
                    retry.append(recordID)
                }
            case .zoneNotFound:
                zoneMissing = true
                retry.append(recordID)
            case .unknownItem:
                serverRecords[recordID.recordName] = nil
                retry.append(recordID)
            case .batchRequestFailed:
                // Another record of the batch was refused, and the zone saves a batch whole.
                retry.append(recordID)
            default:
                // The engine retries network and account errors by itself. Anything else (a field
                // the production schema lacks) waits for the next launch, after a fix.
                Self.log.error("\(recordID.recordName, privacy: .public) not saved: \(failure.error, privacy: .public)")
                refused.append(recordID.recordName)
                await report { $0.problem = failure.error.localizedDescription }
            }
        }
        if !refused.isEmpty, let store {
            let all = Set(refusedRecords(in: store)).union(refused).sorted()
            try? store.setSyncSetting(Self.refusedKey, try? JSONEncoder().encode(all))
        }
        // The records of a deleted project.
        for recordID in sent.deletedRecordIDs {
            serverRecords[recordID.recordName] = nil
        }
        var retryDeletes: [CKRecord.ID] = []
        for (recordID, error) in sent.failedRecordDeletes {
            switch error.code {
            case .unknownItem:
                // Already gone.
                serverRecords[recordID.recordName] = nil
            case .batchRequestFailed, .zoneNotFound:
                retryDeletes.append(recordID)
            default:
                Self.log.error("\(recordID.recordName, privacy: .public) not deleted: \(error, privacy: .public)")
            }
        }
        Self.log.info(
            "Saved \(sent.savedRecords.count) records, \(sent.failedRecordSaves.count) failed; deleted \(sent.deletedRecordIDs.count), \(sent.failedRecordDeletes.count) failed"
        )
        if !serverCopies.isEmpty {
            await receive(serverCopies)
        }
        if zoneMissing {
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: Self.zoneID))])
        }
        if !retry.isEmpty || !retryDeletes.isEmpty {
            engine.state.add(
                pendingRecordZoneChanges: retry.map { .saveRecord($0) } + retryDeletes.map { .deleteRecord($0) }
            )
        }
    }

    private func refusedRecords(in store: RetoucheStore) -> [String] {
        (try? store.syncSetting(Self.refusedKey)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
    }

    private func remember(_ record: CKRecord) {
        let type = SyncRecordID(recordName: record.recordID.recordName)?.type
        if type?.isMutable == true {
            serverRecords[record.recordID.recordName] = record
        }
    }

    // MARK: - Receiving

    private func receive(_ records: [CKRecord]) async {
        guard let store else { return }
        var received: [SyncRecord] = []
        for record in records where record.recordID.zoneID == Self.zoneID {
            guard let id = SyncRecordID(recordName: record.recordID.recordName) else { continue }
            remember(record)
            if id.type == .capture {
                saveFiles(of: record, captureId: id.id)
            }
            received.append(SyncRecord(id: id, fields: Self.fields(of: record)))
        }
        guard !received.isEmpty else { return }
        do {
            let result = try store.applySyncRecords(received)
            RetoucheStore.removeCaptureFolders(result.deletedCaptures, dataDirectory: dataDirectory)
            Self.log.info(
                "Received \(received.count) records: \(result.renumbered.count) renumbered, \(result.waiting) waiting"
            )
            for captureId in result.capturesToRender {
                try? store.renderRemarkImages(captureId: captureId, dataDirectory: dataDirectory)
            }
        } catch {
            Self.log.error("Applying received records failed: \(error, privacy: .public)")
            await report { $0.problem = error.localizedDescription }
        }
        // Merging may renumber a remark, whose new number goes back to iCloud.
        drain()
    }

    /// Writes the capture's image, and its clip when it has one, where the store expects them,
    /// before the capture is applied.
    private func saveFiles(of record: CKRecord, captureId: String) {
        for (field, path) in SyncRecord.assets {
            guard let asset = record[field] as? CKAsset, let source = asset.fileURL else { continue }
            let destination = dataDirectory.appendingPathComponent(path(captureId))
            guard !FileManager.default.fileExists(atPath: destination.path) else { continue }
            try? FileManager.default.createDirectory(
                at: destination.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try? FileManager.default.copyItem(at: source, to: destination)
        }
    }

    // MARK: - Account

    private func accountChanged(_ change: CKSyncEngine.Event.AccountChange.ChangeType) async {
        switch change {
        case .signIn:
            Self.log.info("Signed in to iCloud")
            try? store?.enqueueAllForSync()
            drain()
        case .signOut:
            Self.log.info("Signed out of iCloud")
            await report { $0.problem = "Sign in to iCloud in System Settings to sync." }
        case .switchAccounts:
            Self.log.info("Another iCloud account")
            // Another account: its iCloud gets this Mac's remarks from a fresh start.
            try? store?.setSyncSetting(Self.stateKey, nil)
            try? store?.setSyncSetting(Self.zoneTokenKey, nil)
            try? store?.enqueueAllForSync()
            stop()
            await start()
        @unknown default:
            break
        }
    }

    // MARK: - Values

    private static func ckValue(_ value: SyncValue) -> any CKRecordValueProtocol {
        switch value {
        case let .string(string): string
        case let .int(int): int
        case let .double(double): double
        case let .date(date): date
        case let .strings(strings): strings
        }
    }

    private static func fields(of record: CKRecord) -> [String: SyncValue] {
        var fields: [String: SyncValue] = [:]
        for key in record.allKeys() {
            switch record[key] {
            case let string as String:
                fields[key] = .string(string)
            case let date as Date:
                fields[key] = .date(date)
            case let strings as [String]:
                fields[key] = .strings(strings)
            case let number as NSNumber:
                fields[key] = CFNumberIsFloatType(number) ? .double(number.doubleValue) : .int(number.int64Value)
            default:
                break
            }
        }
        return fields
    }
}
