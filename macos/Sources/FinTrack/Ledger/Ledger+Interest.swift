import Foundation

/// Interest rates on savings accounts, and projections of what they'll earn.
extension Ledger {
    func interestTerms(for accountID: String) -> [InterestTerm] {
        read {
            try db.query("SELECT id, rate_millipercent, starts_on, ends_on FROM interest_terms WHERE account_id = ? ORDER BY starts_on",
                         accountID) { InterestTerm(id: $0.string(0), rateMillipercent: $0.int(1), startsOn: $0.string(2), endsOn: $0.string(3)) }
        }
    }

    func setInterestTerms(_ terms: [InterestTerm], for accountID: String) throws {
        let sorted = terms.sorted { $0.startsOn < $1.startsOn }
        for term in sorted where term.endsOn < term.startsOn {
            throw SQLiteError(message: "A \(term.rateText) period ends before it starts.")
        }
        for (earlier, later) in zip(sorted, sorted.dropFirst()) where later.startsOn <= earlier.endsOn {
            throw SQLiteError(message: "The \(earlier.rateText) and \(later.rateText) periods overlap.")
        }
        try db.transaction {
            try db.run("DELETE FROM interest_terms WHERE account_id = ?", accountID)
            for term in sorted {
                try db.run("INSERT INTO interest_terms (id, account_id, rate_millipercent, starts_on, ends_on) VALUES (?, ?, ?, ?, ?)",
                           UUID().uuidString, accountID, term.rateMillipercent, term.startsOn, term.endsOn)
            }
        }
        changed()
    }

    /// What an account is expected to earn from tomorrow until its last rate period ends,
    /// assuming the balance only grows by its own interest. A fed account starts from the bank's
    /// balance, which counts transactions you haven't categorised yet.
    func interestProjection(for account: Account) -> InterestCalculator.Projection? {
        let terms = interestTerms(for: account.id)
        guard !terms.isEmpty else { return nil }
        let balance = bankFeeds().first { $0.accountID == account.id }?.balanceCents ?? balances()[account.id] ?? 0
        return InterestCalculator.project(balanceCents: balance, terms: terms, from: Day.today)
    }

    struct InterestPaid: Identifiable, Hashable {
        var accountID: String
        var accountName: String
        /// The month it was earned in: interest paid on the 1st–3rd is for the month before.
        var month: String
        var cents: Int
        var averageBalanceCents: Int
        /// What the payment works out to per year on the month's average balance.
        var effectiveRateMillipercent: Int?
        var id: String { accountID + month }
    }

    /// Interest credited to savings accounts, by account and month, from transactions that say
    /// "interest" or are categorised to an interest income account.
    func interestPaid(since: String) -> [InterestPaid] {
        let credits = read {
            try db.query("""
                SELECT t.source_account_id, a.name, t.date, t.amount_cents
                FROM transactions t JOIN accounts a ON a.id = t.source_account_id
                WHERE a.type = 'asset' AND t.amount_cents > 0 AND t.date >= ?
                  AND (t.raw_description LIKE '%interest%'
                       OR EXISTS (SELECT 1 FROM entries e JOIN accounts r ON r.id = e.account_id
                                  WHERE e.transaction_id = t.id AND r.type = 'revenue' AND r.name LIKE '%interest%'))
                """, since) { (accountID: $0.string(0), name: $0.string(1), date: $0.string(2), cents: $0.int(3)) }
        }
        let calendar = Calendar(identifier: .gregorian)
        func earnedMonth(_ date: String) -> String {
            guard let day = Day.date(date), calendar.component(.day, from: day) <= 3,
                  let before = calendar.date(byAdding: .month, value: -1, to: day) else { return String(date.prefix(7)) }
            return String(Day.string(before).prefix(7))
        }
        let grouped = Dictionary(grouping: credits) { "\($0.accountID) \(earnedMonth($0.date))" }

        var movementsByAccount: [String: [(date: String, cents: Int)]] = [:]
        return grouped.values.compactMap { group -> InterestPaid? in
            guard let first = group.first else { return nil }
            let month = earnedMonth(first.date)
            let movements = movementsByAccount[first.accountID] ?? read {
                try db.query("SELECT date, SUM(amount_cents) FROM transactions WHERE source_account_id = ? GROUP BY date ORDER BY date",
                             first.accountID) { (date: $0.string(0), cents: $0.int(1)) }
            }
            movementsByAccount[first.accountID] = movements
            let average = Self.averageDailyBalance(movements, month: month)
            let cents = group.reduce(0) { $0 + $1.cents }
            let days = Day.date(month + "-01").flatMap { calendar.range(of: .day, in: .month, for: $0)?.count } ?? 30
            // To two decimal places: an estimate, so 5.999% reads as 6.00%.
            let rate = average > 0 ? Int((Double(cents) * 10_000 * 365 / (Double(average) * Double(days))).rounded()) * 10 : nil
            return InterestPaid(accountID: first.accountID, accountName: first.name, month: month, cents: cents,
                                averageBalanceCents: average, effectiveRateMillipercent: rate)
        }
        .sorted { ($0.month, $0.accountName) > ($1.month, $1.accountName) }
    }

    /// The end-of-day balance averaged over each day of `month` (up to today), from dated movements.
    static func averageDailyBalance(_ movements: [(date: String, cents: Int)], month: String) -> Int {
        let calendar = Calendar(identifier: .gregorian)
        guard var day = Day.date(month + "-01") else { return 0 }
        var balance = 0
        var index = 0
        var total = 0
        var count = 0
        while String(Day.string(day).prefix(7)) == month, Day.string(day) <= Day.today {
            let date = Day.string(day)
            while index < movements.count, movements[index].date <= date {
                balance += movements[index].cents
                index += 1
            }
            total += balance
            count += 1
            day = calendar.date(byAdding: .day, value: 1, to: day)!
        }
        return count > 0 ? total / count : 0
    }
}

/// Australian savings accounts accrue daily (balance × rate ÷ 365) and pay monthly; paid interest
/// then earns interest itself. All arithmetic is `Decimal`; each payment rounds to the cent.
enum InterestCalculator {
    struct Payment: Identifiable, Hashable {
        var date: String
        var cents: Int
        var balanceAfter: Int
        var id: String { date }
    }

    struct Projection {
        var startBalance: Int
        var payments: [Payment]
        var endDate: String
        var totalCents: Int { payments.reduce(0) { $0 + $1.cents } }
        var endBalance: Int { payments.last?.balanceAfter ?? startBalance }
    }

    static func project(balanceCents: Int, terms: [InterestTerm], from today: String) -> Projection {
        let calendar = Calendar(identifier: .gregorian)
        guard let end = terms.map(\.endsOn).max(), let endDate = Day.date(end), var day = Day.date(today) else {
            return Projection(startBalance: balanceCents, payments: [], endDate: today)
        }
        var balance = balanceCents
        var accrued = Decimal(0)
        var payments: [Payment] = []

        while true {
            day = calendar.date(byAdding: .day, value: 1, to: day)!
            if day > endDate { break }
            let date = Day.string(day)
            if let term = terms.first(where: { $0.startsOn <= date && date <= $0.endsOn }), balance > 0 {
                accrued += Decimal(balance) * Decimal(term.rateMillipercent) / 100_000 / 365
            }
            let lastOfMonth = calendar.component(.month, from: calendar.date(byAdding: .day, value: 1, to: day)!)
                != calendar.component(.month, from: day)
            if lastOfMonth || day == endDate {
                var unrounded = accrued
                var rounded = Decimal()
                NSDecimalRound(&rounded, &unrounded, 0, .plain)
                let cents = NSDecimalNumber(decimal: rounded).intValue
                if cents > 0 {
                    balance += cents
                    payments.append(Payment(date: date, cents: cents, balanceAfter: balance))
                }
                accrued = 0
            }
        }
        return Projection(startBalance: balanceCents, payments: payments, endDate: end)
    }
}
