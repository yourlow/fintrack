import CloudKit
import Foundation
import Testing
@testable import FinTrack

/// The pure parts of iCloud sync: what local writes queue, how a row becomes a record and back, and
/// how incoming records apply (order, last-writer-wins, conflicts). No CloudKit server involved.
@MainActor
struct SyncTests {
    private func makeLedger() throws -> Ledger {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FinTrackTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Ledger(url: folder.appending(path: "fintrack.sqlite"))
    }

    /// Every queued record, as it would be uploaded, after a trip through `CKRecord`.
    private func outgoing(_ ledger: Ledger) throws -> [SyncRecord] {
        try ledger.pendingSyncNames(after: 0).compactMap { try ledger.syncRecord(named: $0.name) }.map { record in
            let ck = record.makeRecord(systemFields: nil, file: nil)
            return try #require(SyncRecord(ck))
        }
    }

    /// Bank account, two categories and one categorised, AI-marked transaction.
    private func seed(_ ledger: Ledger) throws -> (bank: Account, groceries: Account, transactionID: String) {
        let bank = try ledger.saveAccount(id: nil, name: "Everyday", type: .asset)
        let groceries = try ledger.saveAccount(id: nil, name: "Groceries", type: .expense)
        let id = try ledger.saveTransaction(
            id: nil,
            fields: .init(date: "2026-11-02", rawDescription: "WOOLWORTHS 1234", amountCents: -4520, sourceAccountID: bank.id, isImported: true),
            entries: [Entry(accountID: groceries.id, side: .debit, amountCents: 4520),
                      Entry(accountID: bank.id, side: .credit, amountCents: 4520)],
            ai: AICategorisation(model: "test", reason: "supermarket", categorisedAt: "2026-11-03T00:00:00Z"))
        return (bank, groceries, id)
    }

    @Test func localWritesAreQueuedAndStamped() throws {
        let ledger = try makeLedger()
        let (bank, _, id) = try seed(ledger)
        let names = Set(try ledger.pendingSyncNames(after: 0).map(\.name))
        #expect(names.contains("Account:\(bank.id)"))
        #expect(names.contains("Transaction:\(id)"))

        let record = try #require(try ledger.syncRecord(named: "Transaction:\(id)"))
        #expect(record.fields["amount_cents"] == .int(-4520))
        #expect(record.fields["description"] == nil)
        #expect(record.children["entries"]?.count == 2)
        #expect(record.children["ai_categorisations"]?.first?["model"] == .text("test"))
        #expect(record.modifiedAt.hasSuffix("Z"))

        // Changing only an entry restamps (and requeues) the parent transaction.
        try ledger.db.run("DELETE FROM sync_pending")
        let before = record.modifiedAt
        Thread.sleep(forTimeInterval: 0.01)
        try ledger.db.run("UPDATE entries SET position = position WHERE transaction_id = ?", id)
        #expect(try ledger.pendingSyncNames(after: 0).map(\.name) == ["Transaction:\(id)"])
        #expect(try #require(try ledger.syncModifiedAt(named: "Transaction:\(id)")) > before)
    }

    @Test func deletionQueuesTheRowAndItsCascade() throws {
        let ledger = try makeLedger()
        let (_, _, id) = try seed(ledger)
        try ledger.attach(data: Data("receipt".utf8), filename: "r.pdf", to: id)
        try ledger.db.run("DELETE FROM sync_pending")
        try ledger.deleteTransactions([id], undoManager: nil)
        let names = try ledger.pendingSyncNames(after: 0).map(\.name)
        #expect(names.contains("Transaction:\(id)"))
        #expect(names.contains { $0.hasPrefix("Attachment:") })
        #expect(try ledger.syncRecord(named: "Transaction:\(id)") == nil)
    }

    @Test func recordNamesRoundTrip() {
        #expect(SyncTable.parse("Transaction:ABC")?.table == .transaction)
        #expect(SyncTable.parse("Transaction:ABC")?.key == ["ABC"])
        #expect(SyncTable.parse("TransferRejection:A:B")?.key == ["A", "B"])
        #expect(SyncTable.parse("TransferRejection:A") == nil)
        #expect(SyncTable.parse("Nope:A") == nil)
    }

    @Test func cloudKitMappingKeepsEveryValue() throws {
        let ledger = try makeLedger()
        let (_, _, id) = try seed(ledger)
        try ledger.setNotes("Weekly shop", for: id)
        let record = try #require(try ledger.syncRecord(named: "Transaction:\(id)"))
        let ck = record.makeRecord(systemFields: nil, file: nil)
        #expect(ck.recordType == "Transaction")
        #expect(ck.recordID.recordName == "Transaction:\(id)")
        #expect(ck.recordID.zoneID == SyncRecord.zoneID)
        #expect(SyncRecord(ck) == record)

        // Clearing a value must clear it on the record too, even one rebuilt from system fields.
        let rebuilt = try #require(SyncRecord.record(fromSystemFields: SyncRecord.systemFields(of: ck)))
        var cleared = record
        cleared.fields["notes"] = nil
        cleared.fill(rebuilt, file: nil)
        #expect(SyncRecord(rebuilt)?.fields["notes"] == nil)
        #expect(rebuilt.changedKeys().contains("notes"))
    }

    @Test func childArrivingBeforeParentWaitsThenApplies() throws {
        let mac = try makeLedger()
        let (_, groceries, id) = try seed(mac)
        let records = try outgoing(mac)
        let phone = try makeLedger()

        // The transaction comes first, alone: its accounts aren't there yet, so it's parked.
        let transaction = records.filter { $0.table == .transaction }
        var result = try phone.applyRemote(saves: transaction, deletions: [])
        #expect(result.deferred == 1)
        #expect(phone.transactions().isEmpty)

        // The accounts arrive; the parked transaction goes in with them, balanced.
        result = try phone.applyRemote(saves: records.filter { $0.table != .transaction }, deletions: [])
        #expect(result.deferred == 0)
        let applied = try #require(phone.transaction(id))
        #expect(applied.isBalanced)
        #expect(applied.ai?.model == "test")
        #expect(phone.entries(for: id).map(\.accountID).contains(groceries.id))
        #expect(phone.balances()[groceries.id] == 4520)

        // Applying didn't queue anything to go back up, and the rows match the Mac's exactly.
        #expect(try phone.pendingSyncNames(after: 0).isEmpty)
        for record in records {
            #expect(try phone.syncRecord(named: record.name) == record)
        }
    }

    @Test func lastWriterWins() throws {
        let mac = try makeLedger()
        let (_, _, id) = try seed(mac)
        let phone = try makeLedger()
        try phone.applyRemote(saves: try outgoing(mac), deletions: [])
        let name = "Transaction:\(id)"
        let original = try #require(try mac.syncRecord(named: name))

        // The phone edits later; the Mac's older copy arriving again changes nothing and the edit stays queued.
        Thread.sleep(forTimeInterval: 0.01)
        try phone.setDescription("Groceries", for: id)
        let result = try phone.applyRemote(saves: [original], deletions: [])
        #expect(result.skipped == 1)
        #expect(phone.transaction(id)?.description == "Groceries")
        #expect(try phone.pendingSyncNames(after: 0).map(\.name) == [name])

        // A newer edit from the Mac wins, and the phone's now-stale edit leaves the queue.
        var newer = original
        newer.fields["description"] = .text("Woolies")
        newer.modifiedAt = Ledger.syncNow
        try phone.applyRemote(saves: [newer], deletions: [])
        #expect(phone.transaction(id)?.description == "Woolies")
        #expect(try phone.pendingSyncNames(after: 0).isEmpty)
    }

    @Test func remoteDeletionOfAnAccountStillInUseIsUndone() throws {
        let mac = try makeLedger()
        let (_, groceries, _) = try seed(mac)
        let phone = try makeLedger()
        try phone.applyRemote(saves: try outgoing(mac), deletions: [])

        let name = "Account:\(groceries.id)"
        var result = try phone.applyRemote(saves: [], deletions: [name])
        #expect(result.deferred == 1)
        result = try phone.applyRemote(saves: [], deletions: [], finalPass: true)
        #expect(result.deferred == 0)
        #expect(phone.accounts().contains { $0.id == groceries.id })
        #expect(try phone.pendingSyncNames(after: 0).map(\.name) == [name])
    }

    @Test func deletionAppliesChildrenFirst() throws {
        let mac = try makeLedger()
        let (_, groceries, id) = try seed(mac)
        let phone = try makeLedger()
        try phone.applyRemote(saves: try outgoing(mac), deletions: [])
        // Account listed first, but the transaction using it must go first.
        try phone.applyRemote(saves: [], deletions: ["Account:\(groceries.id)", "Transaction:\(id)"])
        #expect(phone.transaction(id) == nil)
        #expect(!phone.accounts().contains { $0.id == groceries.id })
        #expect(phone.deferredSyncCount() == 0)
    }

    @Test func sameNamedAccountsSettleTheSameWayOnBothDevices() throws {
        let a = try makeLedger()
        let b = try makeLedger()
        let first = try a.saveAccount(id: nil, name: "Fuel", type: .expense)
        let second = try b.saveAccount(id: nil, name: "Fuel", type: .expense)
        let fromA = try #require(try a.syncRecord(named: "Account:\(first.id)"))
        let fromB = try #require(try b.syncRecord(named: "Account:\(second.id)"))
        try b.applyRemote(saves: [fromA], deletions: [])
        try a.applyRemote(saves: [fromB], deletions: [])

        let loser = max(first.id, second.id)
        for ledger in [a, b] {
            let names = Dictionary(uniqueKeysWithValues: ledger.accounts().map { ($0.id, $0.name) })
            #expect(names[loser] == "Fuel (2)")
            #expect(names[min(first.id, second.id)] == "Fuel")
            // The renamed row goes up so the other device and iCloud agree.
            #expect(try ledger.pendingSyncNames(after: 0).map(\.name).contains("Account:\(loser)"))
        }
    }

    @Test func markSyncedKeepsRowsChangedInFlight() throws {
        let ledger = try makeLedger()
        let (bank, _, _) = try seed(ledger)
        let name = "Account:\(bank.id)"
        let sent = try #require(try ledger.syncModifiedAt(named: name))
        Thread.sleep(forTimeInterval: 0.01)
        _ = try ledger.saveAccount(id: bank.id, name: "Everyday Account", type: .asset)
        #expect(try !ledger.markSynced(name, modifiedAt: sent))
        #expect(try ledger.markSynced(name, modifiedAt: ledger.syncModifiedAt(named: name)))
        #expect(try !ledger.pendingSyncNames(after: 0).map(\.name).contains(name))
    }

    /// Set FINTRACK_MIGRATION_DB to a copy of a real database to check the migration keeps every row,
    /// leaves references intact and queues everything for the first upload.
    @Test func migratesARealDatabase() throws {
        guard let path = ProcessInfo.processInfo.environment["FINTRACK_MIGRATION_DB"] else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: "FinTrackMigration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let copy = folder.appending(path: "fintrack.sqlite")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)

        let before = try Database(path: copy.path)
        let tables = SyncTable.allCases.map(\.table) + ["entries", "ai_categorisations", "bank_feed_rates"]
        let counts = try Dictionary(uniqueKeysWithValues: tables.map { table in
            (table, try before.query("SELECT COUNT(*) FROM \(table)") { $0.int(0) }[0])
        })

        let ledger = try Ledger(url: copy)
        let backups = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix("fintrack-backup-") }
        #expect(backups.count == 1)
        for table in tables {
            #expect(try ledger.db.query("SELECT COUNT(*) FROM \(table)") { $0.int(0) }[0] == counts[table], "\(table)")
        }
        #expect(try ledger.db.query("PRAGMA foreign_key_check") { $0.string(0) }.isEmpty)
        #expect(try ledger.db.query("PRAGMA integrity_check") { $0.string(0) } == ["ok"])
        let synced = SyncTable.allCases.reduce(0) { $0 + counts[$1.table]! }
        #expect(ledger.pendingSyncCount() == synced)

        // Everything it queued reads back as a record, and replays into an empty database intact.
        let records = try ledger.pendingSyncNames(after: 0).map { try #require(try ledger.syncRecord(named: $0.name)) }
        let fresh = try makeLedger()
        let result = try fresh.applyRemote(saves: records.shuffled(), deletions: [], finalPass: true)
        #expect(result.deferred == 0)
        for table in tables {
            #expect(try fresh.db.query("SELECT COUNT(*) FROM \(table)") { $0.int(0) }[0] == counts[table], "\(table)")
        }
        #expect(fresh.balances() == ledger.balances())
    }
}
