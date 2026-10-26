import Foundation
import Observation

/// Runs a bank sync on demand (⌘R, Bank Feeds, Inbox) and remembers how it went.
@MainActor
@Observable
final class BankSync {
    private(set) var isSyncing = false
    private(set) var status = ""
    private(set) var lastResult: Result?
    private(set) var lastError: String?

    struct Result {
        var imported: Int
        var feeds: Int
        var newAccounts: Int
        var transfers: Int
        var finishedAt: Date
    }

    /// Kept as state (the keychain isn't observable); Settings calls `keyChanged()` after saving.
    private(set) var hasKey = Redbark.apiKey != nil

    func keyChanged() { hasKey = Redbark.apiKey != nil }

    func sync(_ ledger: Ledger) {
        guard !isSyncing else { return }
        guard let apiKey = Redbark.apiKey else {
            lastError = "Add your Redbark API key in Settings (⌘,) first."
            return
        }
        isSyncing = true
        lastError = nil
        status = "Checking your banks…"
        Task {
            defer { isSyncing = false; status = "" }
            do {
                let before = Set(ledger.bankFeeds().map(\.remoteID))
                try ledger.rememberFeeds(try await Redbark.accounts(apiKey: apiKey))
                let feeds = ledger.bankFeeds()
                var imported = 0
                for (index, feed) in feeds.enumerated() where feed.isLinked {
                    status = "Syncing \(feed.institution) \(feed.name) (\(index + 1) of \(feeds.count))…"
                    let transactions = try await Redbark.transactions(account: feed.remoteID, from: ledger.readFrom(feed), apiKey: apiKey)
                    // A balance that won't load shouldn't stop the transactions arriving.
                    let balance = try? await Redbark.balance(account: feed.remoteID, apiKey: apiKey)
                    imported += try ledger.importFeed(feed, transactions: transactions, balance: balance)
                    if let details = try? await Redbark.details(account: feed.remoteID, apiKey: apiKey) {
                        try ledger.saveRates(details, for: feed.remoteID)
                    }
                    if let synced = ledger.bankFeeds().first(where: { $0.remoteID == feed.remoteID }) {
                        try ledger.alignOpeningBalance(for: synced)
                        // Fill in rate periods from the bank for accounts holding money, unless you've set your own.
                        if let accountID = synced.accountID, (synced.balanceCents ?? 0) > 0, ledger.interestTerms(for: accountID).isEmpty {
                            try ledger.useBankRates(for: synced)
                        }
                    }
                }
                let transfers = try ledger.matchTransfers()
                lastResult = Result(imported: imported, feeds: feeds.filter(\.isLinked).count,
                                    newAccounts: feeds.filter { !before.contains($0.remoteID) }.count,
                                    transfers: transfers, finishedAt: Date())
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func dismissError() { lastError = nil }
}
