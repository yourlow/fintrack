import Foundation

/// Text search over the inbox: one lowercased key per transaction, built once per data change, then a
/// byte search per keystroke instead of several Unicode-aware comparisons per row.
extension Ledger {
    /// Your description, the bank's, the account, the date and the amount ("45.20"), per inbox transaction.
    func pendingSearchKeys() -> [String: [UInt8]] {
        memoised("pendingSearchKeys") {
            Dictionary(uniqueKeysWithValues: transactions(.pending, ascending: true).map { ($0.id, Self.searchKey($0)) })
        }
    }

    static func searchKey(_ transaction: Transaction) -> [UInt8] {
        let fields = [transaction.title, transaction.rawDescription, transaction.sourceAccountName ?? "",
                      transaction.date, Money.plain(abs(transaction.amountCents))]
        // A separator no one types, so a query can't match across two fields.
        return Array(fields.joined(separator: "\u{1F}").lowercased().utf8)
    }

    /// The query as `searchKey` stores text.
    static func searchNeedle(_ query: String) -> [UInt8] {
        Array(query.trimmingCharacters(in: .whitespaces).lowercased().utf8)
    }

    static func key(_ key: [UInt8], contains needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        guard key.count >= needle.count else { return false }
        return key.withUnsafeBytes { haystack in
            needle.withUnsafeBytes { memmem(haystack.baseAddress, haystack.count, $0.baseAddress, $0.count) != nil }
        }
    }
}
