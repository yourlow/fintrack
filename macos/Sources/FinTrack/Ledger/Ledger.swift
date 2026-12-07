import Foundation
import Observation

/// The app's only data access. SQLite is the source of truth: every read queries the database
/// and every write bumps `revision`, which views depend on through the reads.
///
/// Split across files by area: this one has accounts, transactions, categorising, shortcuts and
/// import; `Ledger+Receipts`, `Ledger+Interest` and `Ledger+Reports` have the rest.
@Observable
final class Ledger {
    private(set) var revision = 0
    var errorMessage: String?

    let url: URL
    @ObservationIgnored let db: Database

    init(url: URL) throws {
        self.url = url
        db = try Database(path: url.path)
        // Before changing an existing database's shape, keep a copy beside it.
        let version = db.userVersion
        if version > 0, version < Schema.migrations.count {
            let stamp = Date().formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                                   timeZone: .current, calendar: .current))
            let backup = url.deletingLastPathComponent().appending(path: "fintrack-backup-\(stamp)-before-v\(Schema.migrations.count).sqlite")
            try db.run("VACUUM INTO ?", backup.path)
        }
        try Schema.migrate(db)
        // Refreshes the query planner's statistics when they're stale; cheap when they aren't.
        try? db.execute("PRAGMA optimize")
        removeOrphanedAttachmentFiles()
    }

    static func openDefault() throws -> Ledger {
        // For trying a build against a scratch database instead of the real one.
        if let path = ProcessInfo.processInfo.environment["FINTRACK_DATABASE"] {
            return try Ledger(url: URL(fileURLWithPath: path))
        }
        let folder = URL.applicationSupportDirectory.appending(path: "FinTrack", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try Ledger(url: folder.appending(path: "fintrack.sqlite"))
    }

    /// Runs a write, surfacing any error in an alert instead of throwing.
    func perform(_ body: () throws -> Void) {
        do { try body() } catch { errorMessage = error.localizedDescription }
    }

    /// Told after every write, local or synced in; iCloud sync uses it to pick up queued rows.
    @ObservationIgnored var onChange: (() -> Void)?

    func changed() {
        revision += 1
        onChange?()
    }

    /// Results of reads since the last write. Views call reads in every `body`, and the inbox redraws
    /// on each keypress, so repeating a query is wasted work until something actually changes.
    @ObservationIgnored private var memo: [String: Any] = [:]
    @ObservationIgnored private var memoRevision = -1

    func memoised<T>(_ key: String, _ load: () -> T) -> T {
        _ = revision
        if memoRevision != revision {
            memo.removeAll()
            memoRevision = revision
        }
        if let hit = memo[key] as? T { return hit }
        let value = load()
        memo[key] = value
        return value
    }

    func read<T>(_ body: () throws -> [T]) -> [T] {
        _ = revision
        do { return try body() } catch {
            print("FinTrack read failed: \(error)")
            return []
        }
    }

    static var now: String { ISO8601DateFormatter().string(from: Date()) }

    // MARK: Accounts

    func accounts() -> [Account] { memoised("accounts", loadAccounts) }

    private func loadAccounts() -> [Account] {
        read {
            try db.query("""
                SELECT a.id, a.name, a.type, a.group_id, g.name FROM accounts a
                JOIN account_types t ON t.code = a.type
                LEFT JOIN account_groups g ON g.id = a.group_id
                ORDER BY t.sort_order, a.name COLLATE NOCASE
                """) {
                Account(id: $0.string(0), name: $0.string(1), type: AccountType(rawValue: $0.string(2)) ?? .expense,
                        groupID: $0.optionalString(3), groupName: $0.optionalString(4))
            }
        }
    }

    /// Each account's balance on its normal side (positive = the usual direction), optionally as at a date.
    func balances(asOf date: String = "9999-12-31") -> [String: Int] {
        memoised("balances \(date)") { loadBalances(asOf: date) }
    }

    private func loadBalances(asOf date: String) -> [String: Int] {
        Dictionary(uniqueKeysWithValues: read {
            try db.query("""
                SELECT a.id,
                       COALESCE(SUM(CASE WHEN t.date <= ?1 THEN
                                CASE WHEN e.side = at.normal_side THEN e.amount_cents ELSE -e.amount_cents END END), 0)
                FROM accounts a
                JOIN account_types at ON at.code = a.type
                LEFT JOIN entries e ON e.account_id = a.id
                LEFT JOIN transactions t ON t.id = e.transaction_id
                GROUP BY a.id
                """, date) { ($0.string(0), $0.int(1)) }
        })
    }

    @discardableResult
    func saveAccount(id: String?, name: String, type: AccountType, groupID: String? = nil) throws -> Account {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw SQLiteError(message: "Give the account a name.") }
        let duplicate = try db.query("SELECT 1 FROM accounts WHERE name = ? COLLATE NOCASE AND id IS NOT ?", name, id) { _ in true }
        guard duplicate.isEmpty else { throw SQLiteError(message: "There's already an account called “\(name)”.") }

        let account = Account(id: id ?? UUID().uuidString, name: name, type: type, groupID: groupID)
        if id == nil {
            try db.run("INSERT INTO accounts (id, name, type, group_id, created_at) VALUES (?, ?, ?, ?, ?)",
                       account.id, account.name, account.type.rawValue, groupID, Self.now)
        } else {
            try db.run("UPDATE accounts SET name = ?, type = ?, group_id = ? WHERE id = ?",
                       account.name, account.type.rawValue, groupID, account.id)
        }
        changed()
        return account
    }

    func deleteAccount(_ id: String) throws {
        let uses = try db.query("""
            SELECT (SELECT COUNT(*) FROM entries WHERE account_id = ?1)
                 + (SELECT COUNT(*) FROM transactions WHERE source_account_id = ?1)
            """, id) { $0.int(0) }.first ?? 0
        guard uses == 0 else {
            throw SQLiteError(message: "This account is used by \(uses) transaction line\(uses == 1 ? "" : "s"). Move those first, then delete it.")
        }
        try db.run("DELETE FROM accounts WHERE id = ?", id)
        changed()
    }

    // MARK: Groups

    func groups() -> [AccountGroup] {
        read {
            try db.query("SELECT id, name FROM account_groups ORDER BY name COLLATE NOCASE") {
                AccountGroup(id: $0.string(0), name: $0.string(1))
            }
        }
    }

    /// The group with this name, created if needed.
    func group(named name: String) throws -> String {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw SQLiteError(message: "Give the group a name.") }
        if let id = try db.query("SELECT id FROM account_groups WHERE name = ? COLLATE NOCASE", name, map: { $0.string(0) }).first {
            return id
        }
        let id = UUID().uuidString
        try db.run("INSERT INTO account_groups (id, name, created_at) VALUES (?, ?, ?)", id, name, Self.now)
        changed()
        return id
    }

    /// Removes groups no account uses any more.
    func pruneGroups() throws {
        try db.run("DELETE FROM account_groups WHERE id NOT IN (SELECT group_id FROM accounts WHERE group_id IS NOT NULL)")
        changed()
    }

    // MARK: Opening balances

    static let openingBalancesName = "Opening Balances"

    /// The opening-balance transaction for an account, if one has been set.
    func openingBalance(for accountID: String) -> (transactionID: String, cents: Int, date: String)? {
        read {
            try db.query("""
                SELECT t.id, t.amount_cents, t.date FROM transactions t
                JOIN entries e ON e.transaction_id = t.id
                JOIN accounts a ON a.id = e.account_id
                WHERE t.source_account_id = ? AND a.name = ? COLLATE NOCASE AND a.type = 'equity'
                LIMIT 1
                """, accountID, Self.openingBalancesName) { ($0.string(0), $0.int(1), $0.string(2)) }
        }.first
    }

    /// Sets what an account held (or owed, for a liability) on a date, balanced against an
    /// "Opening Balances" equity account. Zero removes it.
    func setOpeningBalance(for account: Account, cents: Int, date: String) throws {
        let existing = openingBalance(for: account.id)
        if cents == 0 {
            if let existing { try db.run("DELETE FROM transactions WHERE id = ?", existing.transactionID); changed() }
            return
        }
        let equity = try accounts().first { $0.name.caseInsensitiveCompare(Self.openingBalancesName) == .orderedSame }
            ?? saveAccount(id: nil, name: Self.openingBalancesName, type: .equity)
        // Money owed on a card is "money out" of the card.
        let signed = account.type == .liability ? -abs(cents) : cents
        let id = try saveTransaction(id: existing?.transactionID, fields: TransactionFields(
            date: date, rawDescription: "Opening balance", amountCents: signed, sourceAccountID: account.id), entries: [])
        let transaction = transactions().first { $0.id == id }!
        try db.transaction { try writeEntries(categorisingEntries(transaction, as: equity.id), for: id) }
        changed()
    }

    // MARK: Transactions

    enum Filter: String, CaseIterable, Identifiable {
        case all = "All", pending = "To Categorise", balanced = "Done", ai = "Categorised by AI"
        case deductible = "Deductible", needsReceipt = "Needs Receipt"
        var id: String { rawValue }
    }

    func transactions(_ filter: Filter = .all, search: String = "", ascending: Bool = false, accountID: String? = nil) -> [Transaction] {
        memoised("transactions \(filter.rawValue) \(ascending) \(accountID ?? "-") \(search)") {
            loadTransactions(filter, search: search, ascending: ascending, accountID: accountID)
        }
    }

    private func loadTransactions(_ filter: Filter, search: String, ascending: Bool, accountID: String?) -> [Transaction] {
        let balanced = "(tt.entry_count > 0 AND tt.debit_cents = tt.credit_cents AND tt.debit_cents = abs(t.amount_cents))"
        let condition = switch filter {
        case .all: "1"
        case .pending: "NOT \(balanced) AND NOT \(Self.isRecordedTransferIn)"
        case .balanced: "(\(balanced) OR \(Self.isRecordedTransferIn))"
        case .ai: "t.categorised_by_ai"
        case .deductible: "t.deduction_code IS NOT NULL"
        case .needsReceipt: "t.deduction_code IS NOT NULL AND NOT EXISTS (SELECT 1 FROM attachments x WHERE x.transaction_id = t.id)"
        }
        let pattern = "%\(search.trimmingCharacters(in: .whitespaces))%"
        let order = ascending ? "ASC" : "DESC"
        return read {
            try db.query("""
                SELECT t.id, t.date, t.raw_description, t.description, t.amount_cents, t.source_account_id,
                       tt.debit_cents, tt.credit_cents, tt.entry_count,
                       (SELECT group_concat(a.name, ', ') FROM entries e JOIN accounts a ON a.id = e.account_id
                         WHERE e.transaction_id = t.id AND e.side = 'debit'),
                       (SELECT group_concat(a.name, ', ') FROM entries e JOIN accounts a ON a.id = e.account_id
                         WHERE e.transaction_id = t.id AND e.side = 'credit'),
                       t.notes, t.deduction_code, t.origin = 'import',
                       (SELECT COUNT(*) FROM attachments x WHERE x.transaction_id = t.id),
                       s.name, t.ai_model, t.ai_reason, t.ai_categorised_at,
                       (SELECT ps.name FROM transfers tr
                        JOIN transactions p ON p.id = CASE WHEN tr.out_id = t.id THEN tr.in_id ELSE tr.out_id END
                        JOIN accounts ps ON ps.id = p.source_account_id
                        WHERE tr.out_id = t.id OR tr.in_id = t.id),
                       \(Self.isRecordedTransferIn)
                FROM transaction_details t
                JOIN transaction_totals tt ON tt.transaction_id = t.id
                LEFT JOIN accounts s ON s.id = t.source_account_id
                WHERE \(condition)
                  AND (t.raw_description LIKE ?1 OR t.description LIKE ?1 OR t.notes LIKE ?1 OR t.date LIKE ?1)
                  AND (?2 IS NULL OR t.source_account_id = ?2
                       OR EXISTS (SELECT 1 FROM entries e WHERE e.transaction_id = t.id AND e.account_id = ?2))
                ORDER BY t.date \(order), t.created_at \(order), t.id \(order)
                """, pattern, accountID) { row in
                Transaction(id: row.string(0), date: row.string(1), rawDescription: row.string(2),
                            description: row.optionalString(3), amountCents: row.int(4),
                            sourceAccountID: row.optionalString(5), debitCents: row.int(6),
                            creditCents: row.int(7), entryCount: row.int(8),
                            debitAccounts: row.string(9), creditAccounts: row.string(10),
                            notes: row.optionalString(11), deductionCode: row.optionalString(12),
                            isImported: row.bool(13), attachmentCount: row.int(14), sourceAccountName: row.optionalString(15),
                            ai: row.isNull(16) ? nil : AICategorisation(model: row.string(16), reason: row.optionalString(17),
                                                                        categorisedAt: row.string(18)),
                            transferPartnerAccount: row.optionalString(19), isRecordedTransferIn: row.bool(20))
            }
        }
    }

    func transaction(_ id: String) -> Transaction? {
        transactions().first { $0.id == id }
    }

    func entries(for transactionID: String) -> [Entry] {
        read {
            try db.query("SELECT id, account_id, side, amount_cents FROM entries WHERE transaction_id = ? ORDER BY position",
                         transactionID) { row in
                Entry(id: row.string(0), accountID: row.string(1), side: Side(rawValue: row.string(2)) ?? .debit,
                      amountCents: row.int(3))
            }
        }
    }

    struct TransactionFields {
        var date: String
        var rawDescription: String
        var description: String?
        var amountCents: Int
        var sourceAccountID: String?
        var notes: String?
        var deductionCode: String?
        var isImported = false
    }

    /// Creates (id nil) or updates a transaction together with its entries, atomically.
    @discardableResult
    func saveTransaction(id: String?, fields: TransactionFields, entries: [Entry], ai: AICategorisation? = nil) throws -> String {
        guard Day.date(fields.date) != nil else { throw SQLiteError(message: "The date isn't valid.") }
        let id = id ?? UUID().uuidString
        func clean(_ text: String?) -> String? {
            let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed?.isEmpty == false ? trimmed : nil
        }
        try db.transaction {
            try db.run("""
                INSERT INTO transactions (id, date, raw_description, description, amount_cents, source_account_id,
                                          notes, deduction_code, origin, created_at)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)
                ON CONFLICT (id) DO UPDATE SET date = ?2, raw_description = ?3, description = ?4,
                    amount_cents = ?5, source_account_id = ?6, notes = ?7, deduction_code = ?8
                """, id, fields.date, fields.rawDescription, clean(fields.description), fields.amountCents,
                fields.sourceAccountID, clean(fields.notes), fields.deductionCode,
                fields.isImported ? "import" : "manual", Self.now)
            try writeEntries(entries, for: id, ai: ai)
        }
        changed()
        return id
    }

    func setDescription(_ description: String, for id: String) throws {
        let trimmed = description.trimmingCharacters(in: .whitespaces)
        try db.run("UPDATE transactions SET description = ? WHERE id = ?", trimmed.isEmpty ? nil : trimmed, id)
        changed()
    }

    func setNotes(_ notes: String, for id: String) throws {
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        try db.run("UPDATE transactions SET notes = ? WHERE id = ?", trimmed.isEmpty ? nil : trimmed, id)
        changed()
    }

    func setDeduction(_ code: String?, for id: String) throws {
        try db.run("UPDATE transactions SET deduction_code = ? WHERE id = ?", code, id)
        changed()
    }

    func deductionTypes() -> [DeductionType] {
        read {
            try db.query("SELECT code, name FROM deduction_types ORDER BY sort_order") {
                DeductionType(code: $0.string(0), name: $0.string(1))
            }
        }
    }

    /// Replaces a transaction's entries, registering an undo that puts the old ones (and the AI mark) back.
    func setEntries(_ entries: [Entry], for transactionID: String, ai: AICategorisation? = nil,
                    undoManager: UndoManager?, actionName: String) throws {
        let previous = self.entries(for: transactionID)
        let previousAI = try aiCategorisation(for: transactionID)
        try db.transaction { try writeEntries(entries, for: transactionID, ai: ai) }
        changed()
        undoManager?.registerUndo(withTarget: self) { ledger in
            ledger.perform {
                try ledger.setEntries(previous, for: transactionID, ai: previousAI, undoManager: undoManager, actionName: actionName)
            }
        }
        undoManager?.setActionName(actionName)
    }

    /// `ai` marks the entries as the AI's choice. Without it the mark survives only if the lines are
    /// unchanged, so saving notes keeps it but picking a different category makes it yours.
    func writeEntries(_ entries: [Entry], for transactionID: String, ai: AICategorisation? = nil) throws {
        // A negative amount is the same line on the other side.
        let lines = entries.filter { $0.amountCents != 0 }.map {
            (accountID: $0.accountID, side: $0.amountCents < 0 ? $0.side.opposite : $0.side, cents: abs($0.amountCents))
        }
        let stored = try db.query("SELECT account_id, side, amount_cents FROM entries WHERE transaction_id = ?", transactionID) {
            "\($0.string(0)) \($0.string(1)) \($0.int(2))"
        }
        let unchanged = stored.sorted() == lines.map { "\($0.accountID) \($0.side.rawValue) \($0.cents)" }.sorted()

        try db.run("DELETE FROM entries WHERE transaction_id = ?", transactionID)
        for (position, line) in lines.enumerated() {
            try db.run("INSERT INTO entries (id, transaction_id, account_id, side, amount_cents, position) VALUES (?, ?, ?, ?, ?, ?)",
                       UUID().uuidString, transactionID, line.accountID, line.side.rawValue, line.cents, position)
        }
        if let ai {
            try db.run("""
                INSERT OR REPLACE INTO ai_categorisations (transaction_id, model, reason, categorised_at) VALUES (?, ?, ?, ?)
                """, transactionID, ai.model, ai.reason, ai.categorisedAt)
        } else if !unchanged {
            try db.run("DELETE FROM ai_categorisations WHERE transaction_id = ?", transactionID)
        }
    }

    func aiCategorisation(for transactionID: String) throws -> AICategorisation? {
        try db.query("SELECT model, reason, categorised_at FROM ai_categorisations WHERE transaction_id = ?", transactionID) {
            AICategorisation(model: $0.string(0), reason: $0.optionalString(1), categorisedAt: $0.string(2))
        }.first
    }

    func deleteTransactions(_ ids: Set<String>, undoManager: UndoManager?) throws {
        let saved = transactions().filter { ids.contains($0.id) }.map { ($0, entries(for: $0.id), attachmentRows(for: $0.id)) }
        try db.transaction {
            for id in ids { try db.run("DELETE FROM transactions WHERE id = ?", id) }
        }
        changed()
        undoManager?.registerUndo(withTarget: self) { ledger in
            ledger.perform {
                for (transaction, entries, attachments) in saved {
                    try ledger.saveTransaction(id: transaction.id, fields: TransactionFields(
                        date: transaction.date, rawDescription: transaction.rawDescription,
                        description: transaction.description, amountCents: transaction.amountCents,
                        sourceAccountID: transaction.sourceAccountID, notes: transaction.notes,
                        deductionCode: transaction.deductionCode, isImported: transaction.isImported),
                        entries: entries, ai: transaction.ai)
                    try ledger.restoreAttachmentRows(attachments)
                }
            }
        }
        undoManager?.setActionName(ids.count == 1 ? "Delete Transaction" : "Delete Transactions")
    }

    // MARK: Categorising

    /// The bank side is fixed; this claims the other side. Money out goes *to* `accountID` (debit it),
    /// money in comes *from* `accountID` (credit it). Several claims split the amount.
    func claimingEntries(_ transaction: Transaction, claims: [(accountID: String, cents: Int)]) throws -> [Entry] {
        guard let source = transaction.sourceAccountID else {
            throw SQLiteError(message: "This transaction has no bank account. Open it with E and choose one.")
        }
        let claimedSide: Side = transaction.isMoneyOut ? .debit : .credit
        return claims.map { Entry(accountID: $0.accountID, side: claimedSide, amountCents: $0.cents) }
            + [Entry(accountID: source, side: claimedSide.opposite, amountCents: abs(transaction.amountCents))]
    }

    func categorisingEntries(_ transaction: Transaction, as accountID: String) throws -> [Entry] {
        try claimingEntries(transaction, claims: [(accountID, abs(transaction.amountCents))])
    }

    func categorise(_ transaction: Transaction, as accountID: String, undoManager: UndoManager?) throws {
        try setEntries(categorisingEntries(transaction, as: accountID), for: transaction.id,
                       undoManager: undoManager, actionName: "Categorise")
        try pairIfTransfer(to: accountID)
    }

    /// Categorising to one of your own bank accounts is a transfer: pair it with the other side.
    private func pairIfTransfer(to accountID: String) throws {
        if accounts().first(where: { $0.id == accountID })?.type.canBeSource == true { try matchTransfers() }
    }

    /// The same single-category entries as `categorise`, marked as the AI's choice.
    func categoriseByAI(_ transaction: Transaction, as accountID: String, model: String, reason: String?,
                        undoManager: UndoManager?) throws {
        let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        try setEntries(categorisingEntries(transaction, as: accountID), for: transaction.id,
                       ai: AICategorisation(model: model, reason: reason?.isEmpty == false ? reason : nil, categorisedAt: Self.now),
                       undoManager: undoManager, actionName: "Categorise with AI")
        try pairIfTransfer(to: accountID)
    }

    func apply(_ shortcut: Shortcut, to transaction: Transaction, undoManager: UndoManager?) throws {
        try setEntries(categorisingEntries(transaction, as: shortcut.accountID), for: transaction.id,
                       undoManager: undoManager, actionName: shortcut.name)
    }

    // MARK: Shortcuts

    func shortcuts() -> [Shortcut] { memoised("shortcuts", loadShortcuts) }

    private func loadShortcuts() -> [Shortcut] {
        read {
            try db.query("SELECT id, name, key, account_id FROM shortcuts ORDER BY key") {
                Shortcut(id: $0.string(0), name: $0.string(1), key: $0.string(2), accountID: $0.string(3))
            }
        }
    }

    /// Why `key` can't be used by the shortcut `id`, or nil if it can.
    func keyProblem(_ key: String, for id: String) -> String? {
        let key = key.lowercased()
        if key.isEmpty { return "Press a key." }
        if ReservedKeys.all.contains(key) { return "“\(key.uppercased())” is used by the inbox." }
        if let other = shortcuts().first(where: { $0.key == key && $0.id != id }) {
            return "“\(key.uppercased())” is already \(other.name)."
        }
        return nil
    }

    func saveShortcut(_ shortcut: Shortcut, isNew: Bool) throws {
        let key = shortcut.key.lowercased()
        guard !shortcut.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw SQLiteError(message: "Give the shortcut a name.") }
        if let problem = keyProblem(key, for: shortcut.id) { throw SQLiteError(message: problem) }
        if isNew {
            try db.run("INSERT INTO shortcuts (id, name, key, account_id, created_at) VALUES (?, ?, ?, ?, ?)",
                       shortcut.id, shortcut.name, key, shortcut.accountID, Self.now)
        } else {
            try db.run("UPDATE shortcuts SET name = ?, key = ?, account_id = ? WHERE id = ?",
                       shortcut.name, key, shortcut.accountID, shortcut.id)
        }
        changed()
    }

    func deleteShortcut(_ id: String) throws {
        try db.run("DELETE FROM shortcuts WHERE id = ?", id)
        changed()
    }

    // MARK: Import

    struct ImportRow: Hashable {
        var date: String
        var description: String
        var amountCents: Int
    }

    /// Adds rows to `sourceAccountID`, skipping ones already there. Duplicates are counted, so two
    /// identical coffees on the same day both import, but re-importing an overlapping file doesn't.
    func importRows(_ rows: [ImportRow], into sourceAccountID: String) throws -> (imported: Int, skipped: Int) {
        var existing = Dictionary(
            try db.query("SELECT date, raw_description, amount_cents FROM transactions WHERE source_account_id = ? AND origin = 'import'",
                         sourceAccountID) { ImportRow(date: $0.string(0), description: $0.string(1), amountCents: $0.int(2)) }
                .map { ($0, 1) },
            uniquingKeysWith: +)
        var imported = 0
        try db.transaction {
            for row in rows {
                if let count = existing[row], count > 0 {
                    existing[row] = count - 1
                    continue
                }
                try db.run("""
                    INSERT INTO transactions (id, date, raw_description, amount_cents, source_account_id, origin, created_at)
                    VALUES (?, ?, ?, ?, ?, 'import', ?)
                    """, UUID().uuidString, row.date, row.description, row.amountCents, sourceAccountID, Self.now)
                imported += 1
            }
        }
        changed()
        return (imported, rows.count - imported)
    }

    /// Copies everything from the old Rails app's SQLite database (storage/*.sqlite3).
    func importLegacy(from url: URL) throws -> String {
        let old = try Database(path: url.path, readOnly: true)
        let typeMap = ["asset": "asset", "capital": "equity", "liabilities": "liability", "revenues": "revenue", "expenses": "expense"]
        var accountIDs: [Int: String] = [:]
        var counts = (accounts: 0, transactions: 0, shortcuts: 0)

        try db.transaction {
            let names = Set(try db.query("SELECT lower(name) FROM accounts") { $0.string(0) })
            for (oldID, name, type) in try old.query("SELECT id, name, account_type FROM accounts", map: { ($0.int(0), $0.string(1), $0.string(2)) }) {
                if names.contains(name.lowercased()) {
                    accountIDs[oldID] = try db.query("SELECT id FROM accounts WHERE name = ? COLLATE NOCASE", name) { $0.string(0) }.first
                    continue
                }
                let id = UUID().uuidString
                try db.run("INSERT INTO accounts (id, name, type, created_at) VALUES (?, ?, ?, ?)",
                           id, name.isEmpty ? "Account \(oldID)" : name, typeMap[type] ?? "expense", Self.now)
                accountIDs[oldID] = id
                counts.accounts += 1
            }

            let oldEntries = Dictionary(grouping: try old.query(
                "SELECT transaction_id, account_id, entry_type, amount FROM entries ORDER BY id") { row in
                    (row.int(0), row.isNull(1) ? nil : row.int(1), row.string(2), row.int(3))
                }, by: \.0)
            for (oldID, date, created, raw, user, amount) in try old.query(
                "SELECT id, transaction_date, created_at, raw_description, user_description, amount FROM transactions",
                map: { ($0.int(0), $0.optionalString(1), $0.string(2), $0.string(3), $0.optionalString(4), $0.int(5)) }) {
                let id = UUID().uuidString
                try db.run("""
                    INSERT INTO transactions (id, date, raw_description, description, amount_cents, created_at)
                    VALUES (?, ?, ?, ?, ?, ?)
                    """, id, date ?? String(created.prefix(10)), raw, user, amount, Self.now)
                for (position, entry) in (oldEntries[oldID] ?? []).enumerated() {
                    guard let accountID = entry.1.flatMap({ accountIDs[$0] }), entry.3 != 0 else { continue }
                    let side = Side(rawValue: entry.2) ?? .debit
                    try db.run("INSERT INTO entries (id, transaction_id, account_id, side, amount_cents, position) VALUES (?, ?, ?, ?, ?, ?)",
                               UUID().uuidString, id, accountID, (entry.3 < 0 ? side.opposite : side).rawValue, abs(entry.3), position)
                }
                counts.transactions += 1
            }

            // Old shortcuts had several lines; keep the category (the non-bank account).
            let oldTypes = Dictionary(uniqueKeysWithValues: try old.query("SELECT id, account_type FROM accounts") { ($0.int(0), $0.string(1)) })
            let oldLines = Dictionary(grouping: try old.query(
                "SELECT shortcut_key_id, account_id FROM shortcut_entries ORDER BY id") { ($0.int(0), $0.int(1)) }, by: \.0)
            let usedKeys = Set(try db.query("SELECT key FROM shortcuts") { $0.string(0) })
            for (oldID, name, combination) in try old.query("SELECT id, name, combination FROM shortcut_keys", map: { ($0.int(0), $0.string(1), $0.string(2)) }) {
                // "Ctrl+g" → "g"
                let key = (combination.split(separator: "+").last.map(String.init) ?? "").lowercased()
                guard key.count == 1, !usedKeys.contains(key), !ReservedKeys.all.contains(key) else { continue }
                let lines = (oldLines[oldID] ?? []).map(\.1)
                let category = lines.first { !["asset", "liabilities"].contains(oldTypes[$0] ?? "") } ?? lines.first
                guard let accountID = category.flatMap({ accountIDs[$0] }) else { continue }
                try db.run("INSERT INTO shortcuts (id, name, key, account_id, created_at) VALUES (?, ?, ?, ?, ?)",
                           UUID().uuidString, name, key, accountID, Self.now)
                counts.shortcuts += 1
            }
        }
        changed()
        return "Imported \(counts.accounts) accounts, \(counts.transactions) transactions and \(counts.shortcuts) shortcuts."
    }
}
