import CloudKit
import Foundation
import Observation
#if os(macOS)
import Security
#endif

/// Keeps the database in step with the user's private iCloud database through `CKSyncEngine`, in one
/// zone of the container both apps share. The database stays the source of truth: local writes are
/// queued by triggers (`sync_pending`) and picked up after each write; fetched records are written
/// straight into SQLite (`Ledger+Sync`) and the ledger's revision bumped so views re-read.
///
/// Everything runs on the main actor, like every other use of the ledger's connection. Works offline:
/// the queue and the engine's state live in the database, and sending resumes when it can.
@MainActor
@Observable
final class CloudSync {
    static let containerID = "iCloud.com.mholloway.FinTrack"

    enum Status: Equatable {
        /// This build can't use iCloud (not signed with the iCloud entitlement).
        case off(String)
        case idle
        case syncing
    }

    private(set) var status: Status = .idle
    /// The last problem, shown quietly until a later sync goes through.
    private(set) var problem: String? {
        didSet { if let problem { FileHandle.standardError.write(Data("Sync problem: \(problem)\n".utf8)) } }
    }
    private(set) var lastSynced: Date?
    /// Local changes not yet confirmed by iCloud, and incoming ones waiting for a parent.
    private(set) var waiting = 0
    private(set) var parked = 0

    @ObservationIgnored private var engine: CKSyncEngine?
    /// The engine only holds its delegate weakly, so it's kept here for as long as the engine runs.
    @ObservationIgnored private var engineDelegate: SyncEngineDelegate?
    @ObservationIgnored private var ledger: Ledger?
    @ObservationIgnored private var container: CKContainer?
    /// The highest `sync_pending.seq` handed to the engine.
    @ObservationIgnored private var queuedThrough = 0

    private static let stateKey = "engine_state"
    private static let zoneReadyKey = "zone_ready"

    func start(_ ledger: Ledger) {
        guard engine == nil, status == .idle else { return }
        guard Self.isEntitled else {
            status = .off("This copy of FinTrack isn't signed for iCloud, so it doesn't sync.")
            return
        }
        self.ledger = ledger
        let container = CKContainer(identifier: Self.containerID)
        self.container = container
        let saved = ledger.syncMeta(Self.stateKey).flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let delegate = SyncEngineDelegate(sync: self)
        engineDelegate = delegate
        let engine = CKSyncEngine(.init(database: container.privateCloudDatabase, stateSerialization: saved,
                                        delegate: delegate))
        self.engine = engine
        if ledger.syncMeta(Self.zoneReadyKey) == nil { engine.state.add(pendingDatabaseChanges: [.saveZone(Self.zone)]) }
        ledger.onChange = { [weak self] in MainActor.assumeIsolated { self?.queueLocalChanges() } }
        queueLocalChanges()
        Task { await syncNow() }
    }

    /// Fetches, then sends. Called on launch, on returning to the app and from the status button.
    func syncNow() async {
        guard let engine, let container else { return }
        do {
            switch try await container.accountStatus() {
            case .available: break
            case .noAccount: problem = "Sign in to iCloud to sync."; return
            case .restricted: problem = "iCloud is restricted on this device."; return
            default: problem = "iCloud isn't available right now."; return
            }
            status = .syncing
            defer { status = .idle }
            try await engine.fetchChanges()
            try await engine.sendChanges()
            problem = nil
            lastSynced = Date()
        } catch {
            problem = Self.describe(error)
        }
        refreshCounts()
    }

    // MARK: Local changes

    /// Hands rows queued since last time to the engine, which sends them soon after.
    private func queueLocalChanges() {
        guard let engine, let ledger else { return }
        do {
            let queued = try ledger.pendingSyncNames(after: queuedThrough)
            guard let last = queued.last else { return }
            queuedThrough = last.seq
            engine.state.add(pendingRecordZoneChanges: try queued.map { try change(for: $0.name) })
        } catch {
            problem = error.localizedDescription
        }
        refreshCounts()
        // Send now rather than on the engine's own schedule. Detached because this can run inside a
        // delegate callback, and CKSyncEngine traps if a task started there awaits it.
        Task.detached { @MainActor [weak self] in
            do { try await engine.sendChanges() } catch { self?.problem = Self.describe(error) }
            self?.refreshCounts()
        }
    }

    /// A save if the row exists, a delete if it's gone.
    private func change(for name: String) throws -> CKSyncEngine.PendingRecordZoneChange {
        let id = SyncRecord.recordID(name)
        return try ledger?.syncModifiedAt(named: name) == nil ? .deleteRecord(id) : .saveRecord(id)
    }

    private func refreshCounts() {
        guard let ledger else { return }
        waiting = ledger.pendingSyncCount()
        parked = ledger.deferredSyncCount()
    }

    // MARK: Sending

    func nextBatch(_ context: CKSyncEngine.SendChangesContext, engine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let scope = context.options.scope
        // Parents first, so the other device can apply each batch as it lands.
        let pending = engine.state.pendingRecordZoneChanges.filter { scope.contains($0) }.sorted { order($0) < order($1) }
        guard !pending.isEmpty else { return nil }
        // A row may have been deleted (or re-created) since it was queued.
        var changes: [CKSyncEngine.PendingRecordZoneChange] = []
        for change in pending.prefix(400) {
            guard let current = try? self.change(for: name(of: change)) else { continue }
            if current != change {
                engine.state.remove(pendingRecordZoneChanges: [change])
                engine.state.add(pendingRecordZoneChanges: [current])
            }
            changes.append(current)
        }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: changes) { id in
            await self.record(for: id)
        }
    }

    private func record(for id: CKRecord.ID) -> CKRecord? {
        guard let ledger, let record = try? ledger.syncRecord(named: id.recordName) else {
            engine?.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
        return record.makeRecord(systemFields: ledger.syncSystemFields(for: id.recordName), file: attachmentFile(record))
    }

    private func attachmentFile(_ record: SyncRecord) -> URL? {
        guard record.table == .attachment, let ledger,
              case .text(let sha)? = record.fields["sha256"], case .text(let ext)? = record.fields["extension"] else { return nil }
        let url = ledger.fileURL(sha256: sha, fileExtension: ext)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func name(of change: CKSyncEngine.PendingRecordZoneChange) -> String {
        switch change {
        case .saveRecord(let id), .deleteRecord(let id): id.recordName
        @unknown default: ""
        }
    }

    private func order(_ change: CKSyncEngine.PendingRecordZoneChange) -> Int {
        let table = SyncTable.parse(name(of: change))?.table
        let rank = table.flatMap { SyncTable.allCases.firstIndex(of: $0) } ?? 0
        // Saves parents-first, then deletes children-first.
        if case .deleteRecord = change { return 100 - rank }
        return rank
    }

    // MARK: Events

    func handle(_ event: CKSyncEngine.Event, engine: CKSyncEngine) {
        guard let ledger else { return }
        do {
            switch event {
            case .stateUpdate(let update):
                try ledger.setSyncMeta(Self.stateKey, JSONEncoder().encode(update.stateSerialization))

            case .accountChange(let change):
                switch change.changeType {
                case .signIn:
                    // Hand over everything still queued, in case the engine dropped what it had before.
                    problem = nil
                    queuedThrough = 0
                    queueLocalChanges()
                case .signOut, .switchAccounts:
                    // Local data stays; everything goes up to whichever account is signed in next.
                    try startOver()
                @unknown default:
                    break
                }

            case .fetchedDatabaseChanges(let changes):
                // Our zone was deleted (iCloud data reset, or deleted from Settings): upload it all again.
                if changes.deletions.contains(where: { $0.zoneID == SyncRecord.zoneID }) {
                    try startOver()
                }

            case .fetchedRecordZoneChanges(let changes):
                try applyFetched(changes.modifications.map(\.record), deletions: changes.deletions.map(\.recordID.recordName))

            case .didFetchChanges:
                // Parents arrive by the end of a fetch; whatever still can't apply is reported.
                try ledger.applyRemote(saves: [], deletions: [], finalPass: true)
                lastSynced = Date()

            case .sentDatabaseChanges(let sent):
                if sent.savedZones.contains(where: { $0.zoneID == SyncRecord.zoneID }) {
                    try ledger.setSyncMeta(Self.zoneReadyKey, Data([1]))
                }
                if let failure = sent.failedZoneSaves.first { problem = Self.describe(failure.error) }

            case .sentRecordZoneChanges(let sent):
                try handleSent(sent, engine: engine)

            case .willFetchChanges, .willSendChanges:
                status = .syncing

            case .didSendChanges:
                status = .idle
                lastSynced = Date()

            case .willFetchRecordZoneChanges, .didFetchRecordZoneChanges:
                break

            @unknown default:
                break
            }
        } catch {
            problem = error.localizedDescription
        }
        refreshCounts()
    }

    private func applyFetched(_ records: [CKRecord], deletions: [String]) throws {
        guard let ledger else { return }
        var saves: [SyncRecord] = []
        for record in records {
            guard let synced = SyncRecord(record) else { continue }
            try ledger.setSyncSystemFields(SyncRecord.systemFields(of: record), for: synced.name)
            // Receipt files are stored by hash, so copying one in is safe even if the row has to wait.
            if synced.table == .attachment, let asset = record[SyncRecord.fileKey] as? CKAsset, let source = asset.fileURL,
               case .text(let sha)? = synced.fields["sha256"], case .text(let ext)? = synced.fields["extension"] {
                let destination = ledger.fileURL(sha256: sha, fileExtension: ext)
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.createDirectory(at: ledger.attachmentsFolder, withIntermediateDirectories: true)
                    try FileManager.default.copyItem(at: source, to: destination)
                }
            }
            saves.append(synced)
        }
        try ledger.applyRemote(saves: saves, deletions: deletions)
    }

    private func handleSent(_ sent: CKSyncEngine.Event.SentRecordZoneChanges, engine: CKSyncEngine) throws {
        guard let ledger else { return }
        for record in sent.savedRecords {
            let name = record.recordID.recordName
            try ledger.setSyncSystemFields(SyncRecord.systemFields(of: record), for: name)
            // Changed again while it was on its way: send the newer version too.
            if try !ledger.markSynced(name, modifiedAt: record.encryptedValues[SyncRecord.modifiedKey] as? String) {
                engine.state.add(pendingRecordZoneChanges: [try change(for: name)])
            }
        }
        for id in sent.deletedRecordIDs {
            try ledger.setSyncSystemFields(nil, for: id.recordName)
            try ledger.markSynced(id.recordName, modifiedAt: nil)
        }
        for (id, error) in sent.failedRecordDeletes {
            if error.code == .unknownItem {
                try ledger.setSyncSystemFields(nil, for: id.recordName)
                try ledger.markSynced(id.recordName, modifiedAt: nil)
            } else if !Self.isTransient(error) {
                problem = Self.describe(error)
            }
        }
        for failure in sent.failedRecordSaves {
            let id = failure.record.recordID
            let name = id.recordName
            switch failure.error.code {
            case .serverRecordChanged:
                // Someone else saved it first. Last writer wins: take theirs if it's newer, else resend ours over it.
                guard let server = failure.error.serverRecord else { break }
                try ledger.setSyncSystemFields(SyncRecord.systemFields(of: server), for: name)
                if let theirs = SyncRecord(server), theirs.modifiedAt > (try ledger.syncModifiedAt(named: name) ?? "") {
                    try ledger.applyRemote(saves: [theirs], deletions: [])
                } else {
                    engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
                }
            case .zoneNotFound:
                try ledger.setSyncMeta(Self.zoneReadyKey, nil)
                engine.state.add(pendingDatabaseChanges: [.saveZone(Self.zone)])
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .batchRequestFailed:
                // Failed only because another record in the same request did; try it again.
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            case .unknownItem:
                // Deleted on the server since we last saw it: our edit brings it back.
                try ledger.setSyncSystemFields(nil, for: name)
                engine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
            default:
                if !Self.isTransient(failure.error) { problem = Self.describe(failure.error) }
            }
        }
    }

    /// Forgets what iCloud told us and queues every row to go up again. Local data is never deleted.
    private func startOver() throws {
        guard let ledger, let engine else { return }
        try ledger.resetSync()
        queuedThrough = 0
        engine.state.add(pendingDatabaseChanges: [.saveZone(Self.zone)])
        queueLocalChanges()
    }

    // MARK: Helpers

    private static var zone: CKRecordZone { CKRecordZone(zoneID: SyncRecord.zoneID) }

    /// Errors the engine retries by itself.
    private static func isTransient(_ error: CKError) -> Bool {
        [.networkFailure, .networkUnavailable, .zoneBusy, .serviceUnavailable, .requestRateLimited,
         .operationCancelled, .notAuthenticated, .accountTemporarilyUnavailable].contains(error.code)
    }

    static func describe(_ error: Error) -> String {
        guard let error = error as? CKError else { return error.localizedDescription }
        switch error.code {
        case .notAuthenticated: return "Sign in to iCloud to sync."
        case .networkFailure, .networkUnavailable: return "Offline. Changes will sync when you're back online."
        case .quotaExceeded: return "Your iCloud storage is full."
        case .badContainer, .missingEntitlement, .permissionFailure:
            return "iCloud container \(containerID) isn't set up for this app (\(error.localizedDescription))."
        default: return error.localizedDescription
        }
    }

    /// Whether this build carries the CloudKit entitlement. Without it, touching CloudKit would crash
    /// (e.g. when run unsigned from `swift run` or Xcode's package scheme).
    static var isEntitled: Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let services = SecTaskCopyValueForEntitlement(task, "com.apple.developer.icloud-services" as CFString, nil)
        else { return false }
        return (services as? [String])?.contains("CloudKit") == true
        #else
        return true
        #endif
    }
}

/// The engine's delegate: hops each call onto the main actor, where `CloudSync` and the ledger live.
private final class SyncEngineDelegate: CKSyncEngineDelegate {
    let sync: CloudSync

    init(sync: CloudSync) { self.sync = sync }

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        await sync.handle(event, engine: syncEngine)
    }

    func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext,
                                   syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        await sync.nextBatch(context, engine: syncEngine)
    }
}
