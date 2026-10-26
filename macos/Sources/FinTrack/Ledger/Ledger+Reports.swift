import Foundation

/// Read-only queries for the Reports screen. Amounts are on each account's normal side:
/// positive spending for expenses, positive money held for assets, positive owed for liabilities.
extension Ledger {
    struct MonthTotal: Identifiable {
        var month: String
        var type: AccountType
        var cents: Int
        var id: String { month + type.rawValue }
    }

    /// Income and expense per month.
    func monthlyTotals(since: String) -> [MonthTotal] {
        read {
            try db.query("""
                SELECT substr(t.date, 1, 7) AS month, a.type,
                       SUM(CASE WHEN e.side = at.normal_side THEN e.amount_cents ELSE -e.amount_cents END)
                FROM entries e
                JOIN transactions t ON t.id = e.transaction_id
                JOIN accounts a ON a.id = e.account_id
                JOIN account_types at ON at.code = a.type
                WHERE a.type IN ('revenue', 'expense') AND t.date >= ?
                GROUP BY month, a.type
                ORDER BY month
                """, since) { MonthTotal(month: $0.string(0), type: AccountType(rawValue: $0.string(1)) ?? .expense, cents: $0.int(2)) }
        }
    }

    struct NamedTotal: Identifiable {
        var name: String
        var cents: Int
        var id: String { name }
    }

    /// Totals for one account type, by group (so "Food" covers Groceries and Eating Out) or by account.
    func totals(of type: AccountType, since: String, grouped: Bool) -> [NamedTotal] {
        read {
            try db.query("""
                SELECT \(grouped ? "COALESCE(g.name, a.name)" : "a.name") AS label,
                       SUM(CASE WHEN e.side = at.normal_side THEN e.amount_cents ELSE -e.amount_cents END) AS total
                FROM entries e
                JOIN transactions t ON t.id = e.transaction_id
                JOIN accounts a ON a.id = e.account_id
                JOIN account_types at ON at.code = a.type
                LEFT JOIN account_groups g ON g.id = a.group_id
                WHERE a.type = ? AND t.date >= ?
                GROUP BY label
                HAVING total != 0
                ORDER BY total DESC
                """, type.rawValue, since) { NamedTotal(name: $0.string(0), cents: $0.int(1)) }
        }
    }

    struct Flow: Identifiable {
        var from: String
        var to: String
        var cents: Int
        var id: String { from + "→" + to }
    }

    /// Where money moved, summed by overview name: "Spending → Groceries", "Salary → Spending",
    /// "Spending → Savings". Moves within one group (between two spending accounts) are left out.
    func flows(since: String) -> [Flow] {
        let lines = read {
            try db.query("""
                SELECT e.transaction_id, e.side, COALESCE(g.name, a.name), e.amount_cents
                FROM entries e
                JOIN transactions t ON t.id = e.transaction_id
                JOIN accounts a ON a.id = e.account_id
                LEFT JOIN account_groups g ON g.id = a.group_id
                WHERE t.date >= ?
                ORDER BY e.transaction_id, e.position
                """, since) { (transaction: $0.string(0), side: Side(rawValue: $0.string(1)) ?? .debit, name: $0.string(2), cents: $0.int(3)) }
        }
        var totals: [String: Flow] = [:]
        for (_, entries) in Dictionary(grouping: lines, by: \.transaction) {
            let credits = entries.filter { $0.side == .credit }
            let debits = entries.filter { $0.side == .debit }
            // Pair the single side with each line of the other (a split), else skip the odd shape.
            let pairs: [(String, String, Int)] =
                credits.count == 1 ? debits.map { (credits[0].name, $0.name, $0.cents) }
                : debits.count == 1 ? credits.map { ($0.name, debits[0].name, $0.cents) }
                : []
            for (from, to, cents) in pairs where from != to {
                totals[from + "→" + to, default: Flow(from: from, to: to, cents: 0)].cents += cents
            }
        }
        return totals.values.sorted { $0.cents > $1.cents }
    }

    struct AccountSummary: Identifiable {
        var account: Account
        var opening: Int
        var increases: Int
        var decreases: Int
        var closing: Int { opening + increases - decreases }
        var id: String { account.id }
    }

    /// Every account's balance at the start of the period, what went up and down in it, and where it ended.
    func accountSummaries(since: String) -> [AccountSummary] {
        let opening = balances(asOf: Day.string(Calendar.current.date(byAdding: .day, value: -1, to: Day.date(since) ?? Date())!))
        let movement = Dictionary(uniqueKeysWithValues: read {
            try db.query("""
                SELECT a.id,
                       COALESCE(SUM(CASE WHEN e.side = at.normal_side THEN e.amount_cents END), 0),
                       COALESCE(SUM(CASE WHEN e.side != at.normal_side THEN e.amount_cents END), 0)
                FROM accounts a
                JOIN account_types at ON at.code = a.type
                JOIN entries e ON e.account_id = a.id
                JOIN transactions t ON t.id = e.transaction_id
                WHERE t.date >= ?
                GROUP BY a.id
                """, since) { ($0.string(0), ($0.int(1), $0.int(2))) }
        })
        return accounts().map { account in
            AccountSummary(account: account, opening: opening[account.id] ?? 0,
                           increases: movement[account.id]?.0 ?? 0, decreases: movement[account.id]?.1 ?? 0)
        }
    }

    struct RegisterLine: Identifiable {
        var transactionID: String
        var date: String
        var description: String
        /// The other side: where it came from or went to.
        var counterpart: String
        /// Positive when this account went up.
        var cents: Int
        var balance: Int
        var id: String { transactionID }
    }

    /// An account's own statement, newest first, with a running balance.
    func register(for account: Account) -> [RegisterLine] {
        let rows = read {
            try db.query("""
                SELECT t.id, t.date, COALESCE(t.description, t.raw_description),
                       SUM(CASE WHEN e.side = ?2 THEN e.amount_cents ELSE -e.amount_cents END),
                       (SELECT group_concat(a.name, ', ') FROM entries o JOIN accounts a ON a.id = o.account_id
                         WHERE o.transaction_id = t.id AND o.account_id != ?1)
                FROM entries e
                JOIN transactions t ON t.id = e.transaction_id
                WHERE e.account_id = ?1
                GROUP BY t.id
                ORDER BY t.date, t.created_at, t.id
                """, account.id, account.type.normalSide.rawValue) {
                ($0.string(0), $0.string(1), $0.string(2), $0.int(3), $0.string(4))
            }
        }
        var balance = 0
        return rows.map { id, date, description, cents, counterpart in
            balance += cents
            return RegisterLine(transactionID: id, date: date, description: description,
                                counterpart: counterpart, cents: cents, balance: balance)
        }
        .reversed()
    }

    struct MonthBalance: Identifiable {
        var month: String
        var cents: Int
        var id: String { month }
    }

    /// The account's balance at the end of each month since `since`.
    func monthEndBalances(for account: Account, since: String) -> [MonthBalance] {
        let register = register(for: account).reversed()
        var byMonth: [String: Int] = [:]
        var opening = 0
        for line in register {
            if line.date < since { opening = line.balance } else { byMonth[String(line.date.prefix(7))] = line.balance }
        }
        // Carry the balance through months with no activity.
        var months: [MonthBalance] = []
        var month = Day.date(String(since.prefix(7)) + "-01") ?? Date()
        var last = opening
        while Day.string(month) <= Day.today {
            let key = String(Day.string(month).prefix(7))
            last = byMonth[key] ?? last
            months.append(MonthBalance(month: key, cents: last))
            month = Calendar.current.date(byAdding: .month, value: 1, to: month)!
        }
        return months
    }
}
