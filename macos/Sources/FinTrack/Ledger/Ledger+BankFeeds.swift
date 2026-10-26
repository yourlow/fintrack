import Foundation

/// Bank feeds: Redbark accounts matched to ledger accounts, and the transactions synced from them.
extension Ledger {
    struct BankFeed: Identifiable, Hashable {
        var remoteID: String
        var institution: String
        var institutionLogo: String?
        var name: String
        var accountNumber: String?
        var accountID: String?
        var syncFrom: String
        var syncedThrough: String?
        var balanceCents: Int?
        var balanceAt: String?
        var lastSyncedAt: String?
        var productName: String?

        var id: String { remoteID }
        var isLinked: Bool { accountID != nil }
    }

    func bankFeeds() -> [BankFeed] { memoised("bankFeeds", loadBankFeeds) }

    private func loadBankFeeds() -> [BankFeed] {
        read {
            try db.query("""
                SELECT remote_id, institution, institution_logo, name, account_number, account_id,
                       sync_from, synced_through, balance_cents, balance_at, last_synced_at, product_name
                FROM bank_feeds ORDER BY institution COLLATE NOCASE, name COLLATE NOCASE
                """) { row in
                BankFeed(remoteID: row.string(0), institution: row.string(1), institutionLogo: row.optionalString(2),
                         name: row.string(3), accountNumber: row.optionalString(4), accountID: row.optionalString(5),
                         syncFrom: row.string(6), syncedThrough: row.optionalString(7),
                         balanceCents: row.isNull(8) ? nil : row.int(8), balanceAt: row.optionalString(9),
                         lastSyncedAt: row.optionalString(10), productName: row.optionalString(11))
            }
        }
    }

    /// Adds accounts Redbark has that we haven't seen, and refreshes names of ones we have.
    func rememberFeeds(_ accounts: [Redbark.Account]) throws {
        try db.transaction {
            for account in accounts {
                try db.run("""
                    INSERT INTO bank_feeds (remote_id, institution, institution_logo, name, account_number, sync_from)
                    VALUES (?1, ?2, ?3, ?4, ?5, ?6)
                    ON CONFLICT (remote_id) DO UPDATE SET institution = ?2, institution_logo = ?3, name = ?4, account_number = ?5
                    """, account.id, account.institution.name, account.institution.logo, account.name,
                    account.account_number, Self.defaultSyncFrom)
            }
        }
        changed()
    }

    /// Without history, take everything the bank shares.
    static var defaultSyncFrom: String {
        Day.string(Redbark.historyFloor)
    }

    /// Points a feed at a ledger account (nil stops importing). Starts the day after the newest
    /// transaction already in that account, so a feed picks up where your CSV imports left off.
    func link(_ feed: BankFeed, to accountID: String?) throws {
        var syncFrom = feed.syncFrom
        if let accountID, accountID != feed.accountID {
            let newest = try db.query("SELECT MAX(date) FROM transactions WHERE source_account_id = ?", accountID) {
                $0.optionalString(0)
            }.first ?? nil
            syncFrom = newest.flatMap(Day.date).flatMap { Calendar.current.date(byAdding: .day, value: 1, to: $0) }
                .map(Day.string) ?? Self.defaultSyncFrom
        }
        try db.run("UPDATE bank_feeds SET account_id = ?, sync_from = ?, synced_through = NULL WHERE remote_id = ?",
                   accountID, syncFrom, feed.remoteID)
        changed()
    }

    func setSyncFrom(_ date: String, for feed: BankFeed) throws {
        try db.run("UPDATE bank_feeds SET sync_from = ?, synced_through = NULL WHERE remote_id = ?", date, feed.remoteID)
        changed()
    }

    /// Where the next sync starts reading: a week before the last one reached (banks post late),
    /// never before `sync_from`. Re-read rows are recognised by id and skipped.
    func readFrom(_ feed: BankFeed) -> String {
        guard let through = feed.syncedThrough.flatMap(Day.date),
              let overlap = Calendar.current.date(byAdding: .day, value: -7, to: through) else { return feed.syncFrom }
        return max(Day.string(overlap), feed.syncFrom)
    }

    /// Imports a feed's transactions into its account; returns how many were new. A transaction you
    /// already imported by CSV (same day and amount, no bank id yet) is claimed instead of duplicated.
    func importFeed(_ feed: BankFeed, transactions: [Redbark.Transaction], balance: Redbark.Balance?) throws -> Int {
        guard let accountID = feed.accountID else { return 0 }
        var imported = 0
        var through = feed.syncedThrough
        try db.transaction {
            for transaction in transactions where transaction.date >= feed.syncFrom {
                // Zero-amount rows ("Welcome Bonus Component ($96.24)") are notes, not money, and can't be categorised.
                guard let cents = transaction.cents, cents != 0, Day.date(transaction.date) != nil else { continue }
                through = max(through ?? transaction.date, transaction.date)
                let known = try db.query("SELECT 1 FROM transactions WHERE source_account_id = ? AND external_id = ?",
                                         accountID, transaction.id) { _ in true }
                guard known.isEmpty else { continue }
                let fromCSV = try db.query("""
                    SELECT id FROM transactions
                    WHERE source_account_id = ? AND origin = 'import' AND external_id IS NULL AND date = ? AND amount_cents = ?
                    ORDER BY created_at LIMIT 1
                    """, accountID, transaction.date, cents) { $0.string(0) }.first
                if let fromCSV {
                    try db.run("UPDATE transactions SET external_id = ? WHERE id = ?", transaction.id, fromCSV)
                    continue
                }
                try db.run("""
                    INSERT INTO transactions (id, date, raw_description, amount_cents, source_account_id, origin, external_id, created_at)
                    VALUES (?, ?, ?, ?, ?, 'import', ?, ?)
                    """, UUID().uuidString, transaction.date, transaction.tidyDescription, cents, accountID, transaction.id, Self.now)
                imported += 1
            }
            try db.run("""
                UPDATE bank_feeds SET synced_through = ?, last_synced_at = ?,
                    balance_cents = COALESCE(?, balance_cents), balance_at = COALESCE(?, balance_at)
                WHERE remote_id = ?
                """, through, Self.now, balance?.current?.amount, balance?.observed_at ?? (balance?.current == nil ? nil : Self.now),
                feed.remoteID)
        }
        changed()
        return imported
    }

    /// Sets the opening balance, the day before the account's first transaction, to whatever makes
    /// FinTrack's balance equal the bank's. Only on a feed's first sync: after that a gap is worth
    /// seeing, not hiding.
    func alignOpeningBalance(for feed: BankFeed) throws {
        guard let accountID = feed.accountID, let bank = feed.balanceCents,
              openingBalance(for: accountID) == nil,
              let account = accounts().first(where: { $0.id == accountID }),
              let first = try db.query("SELECT MIN(date) FROM transactions WHERE source_account_id = ?", accountID, map: { $0.optionalString(0) }).first ?? nil,
              let day = Day.date(first).flatMap({ Calendar.current.date(byAdding: .day, value: -1, to: $0) })
        else { return }
        let needed = bank - bankStyleBalance(of: accountID)
        // A liability's opening balance is stored as what's owed.
        try setOpeningBalance(for: account, cents: account.type == .liability ? -needed : needed, date: Day.string(day))
    }

    /// The account's balance as the bank would show it: money held for an asset, negative when owed
    /// on a card. Counts categorised and not-yet-categorised transactions alike.
    func bankStyleBalance(of accountID: String) -> Int {
        read {
            try db.query("SELECT COALESCE(SUM(amount_cents), 0) FROM transactions WHERE source_account_id = ?", accountID) { $0.int(0) }
        }.first ?? 0
    }
}
