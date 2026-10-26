import Foundation

/// The interest rates each bank publishes for a feed, and turning them into rate periods
/// (`interest_terms`) so projections use what the bank actually pays.
extension Ledger {
    struct BankRate: Identifiable, Hashable {
        var id: String
        /// VARIABLE, FIXED, BONUS, INTRODUCTORY, …
        var kind: String
        var rateMillipercent: Int
        var minBalanceCents: Int?
        var maxBalanceCents: Int?
        var lastsMonths: Int?
        var conditions: String?

        var name: String {
            switch kind {
            case "BONUS": "Bonus"
            case "INTRODUCTORY": "Welcome"
            case "FIXED": "Fixed"
            default: "Base"
            }
        }

        var isIntroductory: Bool { kind == "INTRODUCTORY" }

        func covers(_ balance: Int) -> Bool {
            (minBalanceCents ?? 0) <= balance && balance <= (maxBalanceCents ?? .max)
        }
    }

    func saveRates(_ details: Redbark.Details, for remoteID: String) throws {
        try db.transaction {
            try db.run("UPDATE bank_feeds SET product_name = ? WHERE remote_id = ?", details.product_name, remoteID)
            try db.run("DELETE FROM bank_feed_rates WHERE remote_id = ?", remoteID)
            var position = 0
            for rate in details.deposit_rates ?? [] {
                guard let fraction = Decimal(string: rate.rate, locale: Locale(identifier: "en_US_POSIX")) else { continue }
                var scaled = fraction * 100_000
                var rounded = Decimal()
                NSDecimalRound(&rounded, &scaled, 0, .plain)
                let millipercent = NSDecimalNumber(decimal: rounded).intValue
                guard (0...100_000).contains(millipercent) else { continue }
                let conditions = rate.rate_type == "BONUS" ? (rate.additional_value ?? rate.additional_info) : rate.additional_info
                let tiers = rate.tiers?.isEmpty == false ? rate.tiers! : [.init(minimum_value: nil, maximum_value: nil)]
                for tier in tiers {
                    // Tier bounds are dollars of balance.
                    try db.run("""
                        INSERT INTO bank_feed_rates (id, remote_id, kind, rate_millipercent, min_balance_cents, max_balance_cents,
                                                     lasts_months, conditions, position)
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """, UUID().uuidString, remoteID, rate.rate_type, millipercent,
                        tier.minimum_value.map { Int(($0 * 100).rounded()) }, tier.maximum_value.map { Int(($0 * 100).rounded()) },
                        rate.rate_type == "INTRODUCTORY" ? Self.introductoryMonths(rate) : nil, conditions, position)
                    position += 1
                }
            }
        }
        changed()
    }

    /// Banks put the length in prose ("for a period of 4 months") or as a duration ("P4M"); prose wins,
    /// as ING's duration field says something else.
    static func introductoryMonths(_ rate: Redbark.Details.DepositRate) -> Int? {
        if let info = rate.additional_info,
           let match = info.firstMatch(of: #/(\d+)\s*months?/#), let months = Int(match.1) { return months }
        guard let value = rate.additional_value, let match = value.firstMatch(of: #/^P(\d+)([DMY])$/#),
              let count = Int(match.1) else { return nil }
        return switch match.2 { case "Y": count * 12; case "D": max(1, count / 30); default: count }
    }

    func bankRates(for remoteID: String) -> [BankRate] {
        read {
            try db.query("""
                SELECT id, kind, rate_millipercent, min_balance_cents, max_balance_cents, lasts_months, conditions
                FROM bank_feed_rates WHERE remote_id = ? ORDER BY position
                """, remoteID) { row in
                BankRate(id: row.string(0), kind: row.string(1), rateMillipercent: row.int(2),
                         minBalanceCents: row.isNull(3) ? nil : row.int(3), maxBalanceCents: row.isNull(4) ? nil : row.int(4),
                         lastsMonths: row.isNull(5) ? nil : row.int(5), conditions: row.optionalString(6))
            }
        }
    }

    /// The rates paid on `balance`: one per kind, from the tier the balance falls in. They add up.
    /// Bonus rates assume you meet their condition, as you usually do on purpose.
    func applicableRates(_ rates: [BankRate], balance: Int) -> [BankRate] {
        var kinds = Set<String>()
        return rates.filter { $0.covers(balance) && kinds.insert($0.kind).inserted && $0.rateMillipercent > 0 }
    }

    /// When the account started, by its first bank transaction: introductory rates count from here.
    func firstImportDate(of accountID: String) -> String? {
        read {
            try db.query("SELECT MIN(date) FROM transactions WHERE source_account_id = ? AND origin = 'import'", accountID) {
                $0.optionalString(0)
            }.compactMap { $0 }
        }.first
    }

    /// Rate periods from the bank's rates: the welcome period (from opening, while it lasts) with
    /// everything stacked, then the ongoing rate for the next 12 months.
    func bankRateTerms(for feed: BankFeed) -> [InterestTerm] {
        guard let accountID = feed.accountID else { return [] }
        let applicable = applicableRates(bankRates(for: feed.remoteID), balance: feed.balanceCents ?? 0)
        let ongoing = applicable.filter { !$0.isIntroductory }.reduce(0) { $0 + $1.rateMillipercent }
        let calendar = Calendar.current
        let horizon = Day.string(calendar.date(byAdding: .month, value: 12, to: Date())!)
        var terms: [InterestTerm] = []
        var ongoingFrom = Day.today

        if let intro = applicable.first(where: \.isIntroductory), let months = intro.lastsMonths,
           let opened = firstImportDate(of: accountID).flatMap(Day.date),
           let ends = calendar.date(byAdding: .day, value: -1, to: calendar.date(byAdding: .month, value: months, to: opened)!),
           Day.string(ends) >= Day.today {
            terms.append(InterestTerm(rateMillipercent: ongoing + intro.rateMillipercent, startsOn: Day.string(opened), endsOn: Day.string(ends)))
            ongoingFrom = Day.string(calendar.date(byAdding: .day, value: 1, to: ends)!)
        }
        if ongoing > 0, ongoingFrom <= horizon {
            terms.append(InterestTerm(rateMillipercent: ongoing, startsOn: ongoingFrom, endsOn: horizon))
        }
        return terms
    }

    /// Replaces the account's rate periods with the bank's.
    func useBankRates(for feed: BankFeed) throws {
        guard let accountID = feed.accountID else { return }
        try setInterestTerms(bankRateTerms(for: feed), for: accountID)
    }
}
