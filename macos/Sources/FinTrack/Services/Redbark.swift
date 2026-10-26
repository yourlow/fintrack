import Foundation

/// Redbark's REST API (v2): Australian bank accounts and transactions via open banking (CDR).
/// Read-only here; the caller writes what comes back into the ledger.
enum Redbark {
    static let keychainAccount = "redbark-api-key"
    static let apiVersion = "2026-10-01.wattle"
    static let appURL = URL(string: "https://app.redbark.com")!

    static var apiKey: String? { Keychain.string(for: keychainAccount) }

    struct Account: Decodable, Sendable {
        struct Institution: Decodable, Sendable { var id: String; var name: String; var logo: String? }
        var id: String
        var name: String
        var type: String
        var category: String
        var institution: Institution
        var account_number: String?
        var currency: String
        var status: String
    }

    struct Money: Decodable, Sendable { var amount: Int; var currency: String }

    struct Transaction: Decodable, Sendable {
        var id: String
        var status: String
        var date: String
        var description: String
        var amount: Money?
        var direction: String
        var merchant_name: String?

        /// Banks pad descriptions to fixed widths ("Bakers Delight           Burl"); collapse the runs.
        var tidyDescription: String {
            // ubank sends line breaks as literal backslashes then "n" ("Transfer\\nxxxx9047").
            description.replacing(#/\\+n/#, with: " ")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        }

        /// Negative for money out. Redbark signs amounts already; `direction` settles it if a provider doesn't.
        var cents: Int? {
            guard let amount = amount?.amount else { return nil }
            switch direction.lowercased() {
            case "debit": return -abs(amount)
            case "credit": return abs(amount)
            default: return amount
            }
        }
    }

    struct Balance: Decodable, Sendable {
        var current: Money?
        var observed_at: String?
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Banking accounts only; brokerage holdings don't belong in the ledger.
    static func accounts(apiKey: String) async throws -> [Account] {
        try await list("accounts?limit=100", apiKey: apiKey).filter { $0.category == "banking" }
    }

    /// The earliest date Redbark will read: about 7 years back (exactly 7 is refused), kept a week inside.
    static var historyFloor: Date {
        let calendar = Calendar(identifier: .gregorian)
        return calendar.date(byAdding: .day, value: 7, to: calendar.date(byAdding: .year, value: -7, to: Date())!)!
    }

    /// Posted transactions on or after `from` (YYYY-MM-DD), oldest first. Pending ones are left out:
    /// they change or vanish when they settle, and would come in twice. Read a year at a time, as
    /// one request stops at 5,000 rows.
    static func transactions(account: String, from: String, apiKey: String) async throws -> [Transaction] {
        let calendar = Calendar(identifier: .gregorian)
        let floor = historyFloor
        var start = max(Day.date(from) ?? floor, floor)
        var items: [Transaction] = []
        while start <= Date() {
            let end = calendar.date(byAdding: .day, value: 364, to: start)!
            let window: [Transaction] = try await list(
                "transactions?account=\(account)&from=\(Day.string(start))&to=\(Day.string(min(end, Date())))&limit=100",
                apiKey: apiKey)
            items += window.reversed()
            start = calendar.date(byAdding: .day, value: 1, to: end)!
        }
        return items.filter { $0.status != "pending" }
    }

    /// The account's product as the bank publishes it under CDR, including its deposit rates.
    struct Details: Decodable, Sendable {
        struct DepositRate: Decodable, Sendable {
            struct Tier: Decodable, Sendable { var minimum_value: Double?; var maximum_value: Double? }
            /// VARIABLE, FIXED, BONUS, INTRODUCTORY, …
            var rate_type: String
            /// A fraction: "0.0250" is 2.50% p.a.
            var rate: String
            /// For introductory rates usually how long it lasts ("P4M"); for bonuses, the condition.
            var additional_value: String?
            var additional_info: String?
            var tiers: [Tier]?
        }
        var product_name: String?
        var deposit_rates: [DepositRate]?
    }

    static func details(account: String, apiKey: String) async throws -> Details {
        try JSONDecoder().decode(Details.self, from: await get("accounts/\(account)/details", apiKey: apiKey))
    }

    static func balance(account: String, apiKey: String) async throws -> Balance {
        try JSONDecoder().decode(Balance.self, from: await get("accounts/\(account)/balance", apiKey: apiKey))
    }

    private struct Page<Item: Decodable>: Decodable {
        var data: [Item]
        var next_page_url: String?
    }

    /// Follows `next_page_url` to the end.
    private static func list<Item: Decodable>(_ path: String, apiKey: String) async throws -> [Item] {
        var items: [Item] = []
        var next: String? = path
        while let current = next {
            let page = try JSONDecoder().decode(Page<Item>.self, from: await get(current, apiKey: apiKey))
            items += page.data
            // Absolute or root-relative; either way, keep the part after /v2/.
            next = page.next_page_url.map { url in url.range(of: "/v2/").map { String(url[$0.upperBound...]) } ?? url }
        }
        return items
    }

    private static func get(_ path: String, apiKey: String) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://api.redbark.com/v2/\(path)")!)
        request.timeoutInterval = 60
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(apiVersion, forHTTPHeaderField: "Redbark-Version")
        var (data, response) = try await URLSession.shared.data(for: request)
        // A long first sync outruns the rate limit (30 transaction reads a minute); wait as told and carry on.
        for _ in 0..<12 {
            guard let http = response as? HTTPURLResponse, http.statusCode == 429 || http.statusCode == 503 else { break }
            let wait = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 10
            try await Task.sleep(for: .seconds(min(max(wait, 1), 60)))
            (data, response) = try await URLSession.shared.data(for: request)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error.message
            let explanation = switch status {
            case 401: "Redbark didn't accept the API key. Check it in Settings (⌘,)."
            case 403: "Redbark refused: \(message ?? "the key or plan doesn't allow this")."
            case 429: "Redbark's rate limit was hit. Wait a minute and sync again."
            case 424, 503: "The bank isn't answering Redbark right now. Try again shortly."
            default: "Redbark returned an error (\(status))\(message.map { ": \($0)" } ?? ".")"
            }
            throw Failure(message: explanation)
        }
        return data
    }

    private struct ErrorBody: Decodable {
        struct Detail: Decodable { var message: String }
        var error: Detail
    }
}
