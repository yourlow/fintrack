import Foundation

/// What the AI categoriser reads. Writing goes through `categoriseByAI`, which marks the result.
extension Ledger {
    /// Inbox transactions the AI can take: from a bank account and with no lines yet, so applying a
    /// suggestion never overwrites a split you've started.
    func aiCandidates() -> [Transaction] {
        transactions(.pending, ascending: true).filter { $0.sourceAccountID != nil && $0.entryCount == 0 }
    }

    /// Your own recent single-category choices, newest first and one per bank description. AI-made
    /// ones are left out so the model learns from you, not from itself.
    func categorisationExamples(limit: Int = 150) -> [(description: String, accountID: String)] {
        let rows = read {
            try db.query("""
                SELECT t.raw_description, e.account_id
                FROM transactions t
                JOIN entries e ON e.transaction_id = t.id AND e.account_id <> t.source_account_id
                JOIN accounts a ON a.id = e.account_id
                WHERE t.source_account_id IS NOT NULL
                  AND a.name <> ? COLLATE NOCASE
                  AND (SELECT COUNT(*) FROM entries x WHERE x.transaction_id = t.id) = 2
                  AND NOT EXISTS (SELECT 1 FROM ai_categorisations c WHERE c.transaction_id = t.id)
                ORDER BY t.date DESC, t.created_at DESC
                LIMIT ?
                """, Self.openingBalancesName, limit * 4) { (description: $0.string(0), accountID: $0.string(1)) }
        }
        var seen = Set<String>()
        return Array(rows.filter { seen.insert($0.description.lowercased()).inserted }.prefix(limit))
    }
}
