import Foundation

/// Transfers between your own accounts: pairing the money-out and money-in bank lines so the move is
/// recorded once (see the `transfers` table).
extension Ledger {
    /// SQL: transaction `t` is the money-in half of a transfer whose money-out half still records it
    /// (balanced, debiting `t`'s account). Used by the transaction filters.
    static let isRecordedTransferIn = """
        EXISTS (SELECT 1 FROM transfers tr
                JOIN transaction_totals ot ON ot.transaction_id = tr.out_id
                JOIN transactions o ON o.id = tr.out_id
                WHERE tr.in_id = t.id AND ot.entry_count = 2 AND ot.debit_cents = ot.credit_cents
                  AND ot.debit_cents = abs(o.amount_cents)
                  AND EXISTS (SELECT 1 FROM entries e WHERE e.transaction_id = tr.out_id
                              AND e.account_id = t.source_account_id AND e.side = 'debit'))
        """

    private struct Line {
        var id: String
        var date: String
        var description: String
        var cents: Int
        var accountID: String
        var entryCount: Int
        /// For a line already categorised to one account: that account.
        var claimedAccountID: String?
    }

    /// Pairs transfers that the evidence supports and records each once. Also drops pairs whose
    /// money-out line no longer records the transfer (you re-categorised or undid it). Returns how
    /// many new pairs were made.
    @discardableResult
    func matchTransfers() throws -> Int {
        let sources = Set(accounts().filter(\.type.canBeSource).map(\.id))
        let lastFour = Dictionary(bankFeeds().compactMap { feed in
            feed.accountID.flatMap { id in feed.accountNumber.map { (id, String($0.suffix(4))) } }
        }, uniquingKeysWith: { first, _ in first })
        var matched = 0

        try db.transaction {
            try db.run("""
                DELETE FROM transfers WHERE NOT EXISTS (
                    SELECT 1 FROM transactions o JOIN transactions i ON i.id = transfers.in_id
                    JOIN transaction_totals ot ON ot.transaction_id = o.id
                    WHERE o.id = transfers.out_id AND ot.entry_count = 2
                      AND EXISTS (SELECT 1 FROM entries e WHERE e.transaction_id = o.id
                                  AND e.account_id = i.source_account_id AND e.side = 'debit'))
                """)

            let unpaired = "t.id NOT IN (SELECT out_id FROM transfers) AND t.id NOT IN (SELECT in_id FROM transfers)"
            let query = """
                SELECT t.id, t.date, t.raw_description, t.amount_cents, t.source_account_id, tt.entry_count,
                       (SELECT e.account_id FROM entries e WHERE e.transaction_id = t.id AND e.account_id <> t.source_account_id)
                FROM transactions t JOIN transaction_totals tt ON tt.transaction_id = t.id
                WHERE t.source_account_id IS NOT NULL AND \(unpaired) AND t.amount_cents
                """
            let map: (Row) -> Line = {
                Line(id: $0.string(0), date: $0.string(1), description: $0.string(2), cents: $0.int(3),
                     accountID: $0.string(4), entryCount: $0.int(5), claimedAccountID: $0.optionalString(6))
            }
            // Uncategorised, or categorised to one of your own accounts (from either side).
            let open = { (line: Line) in
                line.entryCount == 0 || (line.entryCount == 2 && line.claimedAccountID.map(sources.contains) == true)
            }
            let rejected = Set(try db.query("SELECT out_id || ' ' || in_id FROM transfer_rejections") { $0.string(0) })
            // Repeat until nothing new pairs: a match can leave another line with only one candidate.
            while true {
                var paired = 0
                let outs = try db.query(query + " < 0 ORDER BY t.date", map: map).filter(open)
                var ins = Dictionary(grouping: try db.query(query + " > 0", map: map).filter(open), by: \.cents)

                for out in outs {
                    let candidates = (ins[-out.cents] ?? []).filter { line in
                        line.accountID != out.accountID
                            && (out.claimedAccountID == nil || out.claimedAccountID == line.accountID)
                            && (line.claimedAccountID == nil || line.claimedAccountID == out.accountID)
                            && Self.daysApart(out.date, line.date).map { $0 <= 4 } == true
                            && !rejected.contains("\(out.id) \(line.id)")
                    }
                    let scored = candidates.map { line in (line, Self.evidence(out, line, lastFour: lastFour)) }
                    guard let best = scored.max(by: { ($0.1, -(Self.daysApart(out.date, $0.0.date) ?? 9)) < ($1.1, -(Self.daysApart(out.date, $1.0.date) ?? 9)) }),
                          best.1 >= 3 || (best.1 >= 1 && candidates.count == 1)
                    else { continue }

                    let partner = best.0
                    // The money-out line records it; the other half keeps no entries of its own.
                    if partner.entryCount > 0 { try writeEntries([], for: partner.id) }
                    try writeEntries([Entry(accountID: partner.accountID, side: .debit, amountCents: -out.cents),
                                      Entry(accountID: out.accountID, side: .credit, amountCents: -out.cents)], for: out.id)
                    try db.run("INSERT INTO transfers (out_id, in_id, matched_at) VALUES (?, ?, ?)", out.id, partner.id, Self.now)
                    ins[partner.cents]?.removeAll { $0.id == partner.id }
                    matched += 1
                    paired += 1
                }
                if paired == 0 { break }
            }
        }
        changed()
        return matched
    }

    /// How sure we are two lines are one transfer: shared reference number (4), the other account's
    /// last four digits named (3), either side already categorised to the other's account (5),
    /// transfer wording on both (1).
    private static func evidence(_ out: Line, _ into: Line, lastFour: [String: String]) -> Int {
        var score = 0
        let numbers = { (text: String) in Set(text.matches(of: #/\d{6,}/#).map { String($0.output) }) }
        if !numbers(out.description).isDisjoint(with: numbers(into.description)) { score += 4 }
        if let digits = lastFour[into.accountID], out.description.contains(digits) { score += 3 }
        else if let digits = lastFour[out.accountID], into.description.contains(digits) { score += 3 }
        if out.claimedAccountID == into.accountID || into.claimedAccountID == out.accountID { score += 5 }
        let wording = #/(?i)transfer|tfr|osko|payid|internal|linked/#
        if out.description.contains(wording), into.description.contains(wording) { score += 1 }
        return score
    }

    private static func daysApart(_ a: String, _ b: String) -> Int? {
        guard let first = Day.date(a), let second = Day.date(b) else { return nil }
        return abs(Calendar.current.dateComponents([.day], from: first, to: second).day ?? 99)
    }

    /// Splits a pair back into two inbox lines and remembers not to pair them again.
    func unmatchTransfer(_ transactionID: String) throws {
        guard let pair = try db.query("SELECT out_id, in_id FROM transfers WHERE out_id = ?1 OR in_id = ?1", transactionID,
                                      map: { ($0.string(0), $0.string(1)) }).first else { return }
        try db.transaction {
            try db.run("DELETE FROM transfers WHERE out_id = ?", pair.0)
            try db.run("INSERT OR IGNORE INTO transfer_rejections (out_id, in_id) VALUES (?, ?)", pair.0, pair.1)
            try writeEntries([], for: pair.0)
        }
        changed()
    }
}
