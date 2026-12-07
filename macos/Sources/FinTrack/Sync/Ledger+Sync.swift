import Foundation

/// The database side of iCloud sync: what's waiting to go up, reading a row as a `SyncRecord`, and
/// applying records that came down. Knows nothing of CloudKit (`CloudSync` does), so it can be tested
/// against a plain database.
///
/// Conflicts are last-writer-wins on `modified_at`, which the triggers in `Schema` stamp on every
/// local write. Incoming rows are written with the `applying` flag set, so they aren't stamped or
/// queued to go back up.
extension Ledger {
    static var syncNow: String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: Date())
    }

    // MARK: Outgoing

    /// Record names queued since `seq` (0 for all), oldest first.
    func pendingSyncNames(after seq: Int) throws -> [(seq: Int, name: String)] {
        try db.query("SELECT seq, name FROM sync_pending WHERE seq > ? ORDER BY seq", seq) { ($0.int(0), $0.string(1)) }
    }

    func pendingSyncCount() -> Int {
        (try? db.query("SELECT COUNT(*) FROM sync_pending") { $0.int(0) })?.first ?? 0
    }

    func queueForSync(_ name: String) throws {
        try db.run("INSERT OR REPLACE INTO sync_pending (name) VALUES (?)", name)
    }

    /// Queues every synced row, e.g. after signing in to a different iCloud account.
    func queueEverythingForSync() throws {
        try db.transaction {
            for table in SyncTable.allCases {
                let key = table.key.joined(separator: " || ':' || ")
                try db.run("INSERT OR REPLACE INTO sync_pending (name) SELECT '\(table.rawValue):' || \(key) FROM \(table.table)")
            }
        }
    }

    /// The row as it should be uploaded, or nil if it's been deleted.
    func syncRecord(named name: String) throws -> SyncRecord? {
        guard let (table, key) = SyncTable.parse(name) else { return nil }
        let columns = table.columns + ["modified_at"]
        let rows = try db.query("SELECT \(columns.joined(separator: ", ")) FROM \(table.table) WHERE \(Self.keyMatch(table))",
                                parameters: key) { row in
            (Dictionary(uniqueKeysWithValues: table.columns.enumerated().compactMap { index, column in
                SyncValue(row.value(Int32(index))).map { (column, $0) }
            }), row.string(Int32(table.columns.count)))
        }
        guard let (fields, modifiedAt) = rows.first else { return nil }
        var record = SyncRecord(table: table, fields: fields, modifiedAt: modifiedAt)
        for child in table.children {
            record.children[child.table] = try db.query("""
                SELECT \(child.columns.joined(separator: ", ")) FROM \(child.table) WHERE \(child.parentColumn) = ? ORDER BY \(child.order)
                """, key[0]) { row in
                Dictionary(uniqueKeysWithValues: child.columns.enumerated().compactMap { index, column in
                    SyncValue(row.value(Int32(index))).map { (column, $0) }
                })
            }
        }
        return record
    }

    /// When the row last changed, or nil if it doesn't exist.
    func syncModifiedAt(named name: String) throws -> String? {
        guard let (table, key) = SyncTable.parse(name) else { return nil }
        return try db.query("SELECT modified_at FROM \(table.table) WHERE \(Self.keyMatch(table))", parameters: key) {
            $0.optionalString(0) ?? ""
        }.first
    }

    /// Takes a record off the queue once CloudKit has the version that was sent (`modifiedAt`, or nil
    /// for a deletion). Returns false if the row has changed since, so it still needs sending.
    @discardableResult
    func markSynced(_ name: String, modifiedAt: String?) throws -> Bool {
        guard try syncModifiedAt(named: name) == modifiedAt else { return false }
        try db.run("DELETE FROM sync_pending WHERE name = ?", name)
        return true
    }

    // MARK: CloudKit bookkeeping

    func syncSystemFields(for name: String) -> Data? {
        (try? db.query("SELECT system_fields FROM sync_records WHERE name = ?", name) { $0.data(0) })?.first ?? nil
    }

    func setSyncSystemFields(_ data: Data?, for name: String) throws {
        if let data {
            try db.run("INSERT OR REPLACE INTO sync_records (name, system_fields) VALUES (?, ?)", name, data)
        } else {
            try db.run("DELETE FROM sync_records WHERE name = ?", name)
        }
    }

    func syncMeta(_ key: String) -> Data? {
        (try? db.query("SELECT value FROM sync_meta WHERE key = ?", key) { $0.data(0) })?.first ?? nil
    }

    func setSyncMeta(_ key: String, _ value: Data?) throws {
        if let value {
            try db.run("INSERT OR REPLACE INTO sync_meta (key, value) VALUES (?, ?)", key, value)
        } else {
            try db.run("DELETE FROM sync_meta WHERE key = ?", key)
        }
    }

    /// Forgets everything CloudKit told us (change tags, engine state, parked records) and queues
    /// every row, so the next sync uploads it all. Local data is never touched.
    func resetSync() throws {
        try db.transaction {
            try db.execute("DELETE FROM sync_records; DELETE FROM sync_deferred; DELETE FROM sync_meta;")
        }
        try queueEverythingForSync()
    }

    /// Incoming records waiting for a parent.
    func deferredSyncCount() -> Int {
        (try? db.query("SELECT COUNT(*) FROM sync_deferred") { $0.int(0) })?.first ?? 0
    }

    // MARK: Incoming

    struct SyncApplyResult: Equatable {
        var applied = 0
        var skipped = 0
        var deferred = 0
        var deleted = 0
    }

    /// Parked until it can apply: a save whose parent hasn't arrived, or a delete something still uses.
    private enum DeferredChange: Codable {
        case save(SyncRecord)
        case delete
    }

    private enum Outcome { case applied, skipped, deferred }

    /// Applies one fetched batch in a single database transaction: saves parents-first, then deletions
    /// children-first, then anything parked earlier that can now go in. `finalPass` (end of a fetch)
    /// gives up on parked deletions of rows still in use, and uploads those rows again instead.
    @discardableResult
    func applyRemote(saves: [SyncRecord], deletions: [String], finalPass: Bool = false) throws -> SyncApplyResult {
        var result = SyncApplyResult()
        guard !saves.isEmpty || !deletions.isEmpty || deferredSyncCount() > 0 else { return result }
        try db.transaction {
            try db.run("INSERT OR REPLACE INTO sync_meta (key, value) VALUES ('applying', 1)")
            for record in saves.sorted(by: { $0.table < $1.table }) {
                switch try applySave(record) {
                case .applied: result.applied += 1
                case .skipped: result.skipped += 1
                case .deferred: break
                }
            }
            let parsed = deletions.compactMap { name in SyncTable.parse(name).map { (name, $0.table) } }
            for (name, _) in parsed.sorted(by: { $0.1 > $1.1 }) {
                if try applyDeletion(name) == .applied { result.deleted += 1 }
            }
            try retryDeferred(&result, finalPass: finalPass)
            try db.run("DELETE FROM sync_meta WHERE key = 'applying'")
        }
        changed()
        return result
    }

    private func retryDeferred(_ result: inout SyncApplyResult, finalPass: Bool) throws {
        while true {
            var saves: [SyncRecord] = []
            var deletes: [String] = []
            for (name, change) in try parkedChanges() {
                switch change {
                case .save(let record)?: saves.append(record)
                case .delete?: deletes.append(name)
                case nil: try db.run("DELETE FROM sync_deferred WHERE name = ?", name)
                }
            }
            var progress = false
            for record in saves.sorted(by: { $0.table < $1.table }) {
                if try applySave(record) != .deferred {
                    progress = true
                    result.applied += 1
                }
            }
            for name in deletes.sorted(by: { (SyncTable.parse($0)?.table ?? .account) > (SyncTable.parse($1)?.table ?? .account) }) {
                if try applyDeletion(name) == .applied {
                    progress = true
                    result.deleted += 1
                }
            }
            if !progress { break }
        }
        defer { result.deferred = deferredSyncCount() }
        guard finalPass else { return }
        // Something here still uses the row the other device deleted: keep it and send it back up.
        for (name, change) in try parkedChanges() {
            guard case .delete? = change else { continue }
            try db.run("DELETE FROM sync_deferred WHERE name = ?", name)
            if try syncModifiedAt(named: name) != nil { try queueForSync(name) }
        }
    }

    private func parkedChanges() throws -> [(String, DeferredChange?)] {
        try db.query("SELECT name, record FROM sync_deferred") { row in
            (row.string(0), try? JSONDecoder().decode(DeferredChange.self, from: Data(row.string(1).utf8)))
        }
    }

    private func applySave(_ incoming: SyncRecord) throws -> Outcome {
        let name = incoming.name
        if let local = try syncModifiedAt(named: name), local >= incoming.modifiedAt {
            // Ours is as new or newer. If newer, make sure it goes up and wins there too.
            if local > incoming.modifiedAt { try db.run("INSERT OR IGNORE INTO sync_pending (name) VALUES (?)", name) }
            try db.run("DELETE FROM sync_deferred WHERE name = ?", name)
            return .skipped
        }
        var record = incoming
        var reupload = false
        for attempt in 0..<3 {
            do {
                try write(record)
                break
            } catch let error as SQLiteError where error.message.contains("UNIQUE constraint failed") && attempt < 2 {
                guard let fixed = try resolveUnique(record, error.message) else { return try park(name, .save(incoming)) }
                record = fixed.record
                reupload = reupload || fixed.changedIncoming
            } catch is SQLiteError {
                // Usually FOREIGN KEY: a parent that hasn't arrived yet. Anything else is parked too
                // rather than failing the batch, since the engine won't fetch these records again.
                return try park(name, .save(incoming))
            }
        }
        try db.run("DELETE FROM sync_deferred WHERE name = ?", name)
        if reupload { try queueForSync(name) } else { try db.run("DELETE FROM sync_pending WHERE name = ?", name) }
        return .applied
    }

    private func park(_ name: String, _ change: DeferredChange) throws -> Outcome {
        let json = String(decoding: try JSONEncoder().encode(change), as: UTF8.self)
        try db.run("INSERT OR REPLACE INTO sync_deferred (name, record) VALUES (?, ?)", name, json)
        return .deferred
    }

    private func applyDeletion(_ name: String) throws -> Outcome {
        guard let (table, key) = SyncTable.parse(name) else { return .skipped }
        do {
            try savepoint { try db.run("DELETE FROM \(table.table) WHERE \(Self.keyMatch(table))", parameters: key) }
        } catch is SQLiteError {
            // RESTRICT: something here still uses the row. Retried, then undone at the end of the fetch.
            return try park(name, .delete)
        }
        try db.run("DELETE FROM sync_deferred WHERE name = ?", name)
        try db.run("DELETE FROM sync_pending WHERE name = ?", name)
        try db.run("DELETE FROM sync_records WHERE name = ?", name)
        return .applied
    }

    /// Upserts the row (never INSERT OR REPLACE, which would cascade-delete its children) and
    /// replaces its child rows, all or nothing.
    private func write(_ record: SyncRecord) throws {
        let table = record.table
        let columns = table.columns + ["modified_at"]
        let values: [Any?] = table.columns.map { record.fields[$0]?.sqlValue } + [record.modifiedAt]
        let updates = columns.filter { !table.key.contains($0) }.map { "\($0) = excluded.\($0)" }
        try savepoint {
            try db.run("""
                INSERT INTO \(table.table) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))
                ON CONFLICT (\(table.key.joined(separator: ", "))) DO UPDATE SET \(updates.joined(separator: ", "))
                """, parameters: values)
            for child in table.children {
                try db.run("DELETE FROM \(child.table) WHERE \(child.parentColumn) = ?", record.key[0])
                let childColumns = [child.parentColumn] + child.columns
                for row in record.children[child.table] ?? [] {
                    try db.run("""
                        INSERT INTO \(child.table) (\(childColumns.joined(separator: ", ")))
                        VALUES (\(childColumns.map { _ in "?" }.joined(separator: ", ")))
                        """, parameters: [record.key[0]] + child.columns.map { row[$0]?.sqlValue })
                }
            }
        }
    }

    private func savepoint(_ body: () throws -> Void) throws {
        try db.execute("SAVEPOINT sync_row")
        do {
            try body()
            try db.execute("RELEASE sync_row")
        } catch {
            try? db.execute("ROLLBACK TO sync_row; RELEASE sync_row")
            throw error
        }
    }

    /// Two devices made rows that can't both exist (two "Groceries" accounts, two shortcuts on one key).
    /// Both devices settle it the same way: the row with the larger id gives way. If that's the
    /// incoming row, it's changed here and uploaded again so the other device gets the change.
    private func resolveUnique(_ record: SyncRecord, _ message: String) throws -> (record: SyncRecord, changedIncoming: Bool)? {
        func text(_ column: String) -> String? {
            if case .text(let value)? = record.fields[column] { value } else { nil }
        }
        let id = record.key.joined(separator: ":")
        let now = Self.syncNow

        func giveWay(column: String, newValue: (String) throws -> Any?) throws -> (SyncRecord, Bool)? {
            let table = record.table
            guard let value = text(column),
                  let local = try db.query("SELECT \(table.key[0]) FROM \(table.table) WHERE \(column) = ? AND \(table.key[0]) <> ?",
                                           value, id, map: { $0.string(0) }).first
            else { return nil }
            let replacement = try newValue(value)
            if local > id {
                try db.run("UPDATE \(table.table) SET \(column) = ?, modified_at = ? WHERE \(table.key[0]) = ?", replacement, now, local)
                try queueForSync(table.recordName([local]))
                return (record, false)
            }
            var changed = record
            changed.fields[column] = SyncValue(replacement)
            changed.modifiedAt = now
            return (changed, true)
        }

        switch record.table {
        case .account where message.hasSuffix("accounts.name"), .accountGroup where message.hasSuffix("account_groups.name"):
            return try giveWay(column: "name") { name in try freeName(name, in: record.table.table) }
        case .shortcut where message.hasSuffix("shortcuts.key"):
            return try giveWay(column: "key") { _ in
                let used = Set(try db.query("SELECT key FROM shortcuts") { $0.string(0) })
                return "abcdefghilmnopqstvwyz0123456789".map(String.init).first { !used.contains($0) && !ReservedKeys.all.contains($0) }
            }
        case .bankFeed where message.hasSuffix("bank_feeds.account_id"):
            return try giveWay(column: "account_id") { _ in nil }
        case .transfer where message.hasSuffix("transfers.in_id"):
            // The other device's pairing wins; ours is dropped (and the drop synced).
            guard let inID = text("in_id"),
                  let local = try db.query("SELECT out_id FROM transfers WHERE in_id = ?", inID, map: { $0.string(0) }).first
            else { return nil }
            try db.run("DELETE FROM transfers WHERE out_id = ?", local)
            try queueForSync(SyncTable.transfer.recordName([local]))
            return (record, false)
        default:
            return nil
        }
    }

    private func freeName(_ name: String, in table: String) throws -> String {
        var number = 2
        while true {
            let candidate = "\(name) (\(number))"
            if try db.query("SELECT 1 FROM \(table) WHERE name = ? COLLATE NOCASE", candidate, map: { _ in true }).isEmpty {
                return candidate
            }
            number += 1
        }
    }

    private static func keyMatch(_ table: SyncTable) -> String {
        table.key.map { "\($0) = ?" }.joined(separator: " AND ")
    }
}
