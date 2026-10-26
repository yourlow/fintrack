import Charts
import SwiftUI

struct ReportsView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case overview = "Overview", detailed = "Detailed"
        var id: String { rawValue }
    }

    @State private var mode: Mode = .overview
    @State private var months = 12

    private var since: String {
        guard months > 0 else { return "0000-01-01" }
        let start = Calendar.current.date(byAdding: .month, value: -(months - 1), to: Date()) ?? Date()
        return String(Day.string(start).prefix(7)) + "-01"
    }

    var body: some View {
        Group {
            switch mode {
            case .overview: OverviewReport(since: since)
            case .detailed: DetailedReport(since: since)
            }
        }
        .toolbar {
            Picker("View", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            Picker("Period", selection: $months) {
                Text("3 months").tag(3)
                Text("6 months").tag(6)
                Text("12 months").tag(12)
                Text("All time").tag(0)
            }
            .pickerStyle(.menu)
        }
    }
}

// MARK: Overview

/// Accounts rolled up by group: "Spending → Groceries", not which bank's card paid.
private struct OverviewReport: View {
    let since: String
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let monthly = ledger.monthlyTotals(since: since)
        let spending = ledger.totals(of: .expense, since: since, grouped: true)
        let flows = ledger.flows(since: since)
        let income = monthly.filter { $0.type == .revenue }.reduce(0) { $0 + $1.cents }
        let expenses = monthly.filter { $0.type == .expense }.reduce(0) { $0 + $1.cents }
        let accounts = ledger.accounts()
        let balances = ledger.balances()

        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(spacing: 16) {
                    Tile(title: "Income", cents: income, color: .green)
                    Tile(title: "Spending", cents: expenses, color: .red)
                    Tile(title: "Saved", cents: income - expenses, color: income >= expenses ? .green : .red)
                }

                ReportSection("Income and spending by month") {
                    if monthly.isEmpty { EmptyReport() } else {
                        Chart(monthly) { total in
                            BarMark(x: .value("Month", Day.month(total.month)),
                                    y: .value("Amount", Double(total.cents) / 100))
                                .foregroundStyle(by: .value("Kind", total.type == .revenue ? "Income" : "Spending"))
                                .position(by: .value("Kind", total.type == .revenue ? "Income" : "Spending"))
                        }
                        .chartForegroundStyleScale(["Income": Color.green, "Spending": Color.red])
                        .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: .currency(code: Money.currencyCode).precision(.fractionLength(0))) } }
                        .frame(height: 240)
                    }
                }

                ReportSection("Where the money went") {
                    if spending.isEmpty { EmptyReport() } else { HorizontalBars(totals: spending, color: .red) }
                }

                ReportSection("Money flows") {
                    if flows.isEmpty { EmptyReport() } else {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                            ForEach(flows.prefix(20)) { flow in
                                GridRow {
                                    Text(flow.from)
                                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                                    Text(flow.to)
                                    Text(Money.format(flow.cents)).monospacedDigit().gridColumnAlignment(.trailing)
                                }
                            }
                        }
                    }
                }

                ReportSection("What you have and owe") {
                    let holdings = Holding.rollUp(accounts, balances: balances)
                    if holdings.isEmpty { EmptyReport() } else {
                        Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                            ForEach(holdings, id: \.name) { holding in
                                GridRow {
                                    Label(holding.name, systemImage: holding.type.symbol)
                                    Text(holding.count > 1 ? "\(holding.count) accounts" : holding.type.name).foregroundStyle(.secondary)
                                    Text(Money.format(holding.type == .asset ? holding.cents : -holding.cents)).monospacedDigit()
                                        .gridColumnAlignment(.trailing)
                                }
                            }
                            Divider().gridCellUnsizedAxes(.horizontal)
                            GridRow {
                                Text("Net worth").bold()
                                Text("")
                                Text(Money.format(holdings.reduce(0) { $0 + ($1.type == .asset ? $1.cents : -$1.cents) }))
                                    .bold().monospacedDigit()
                            }
                        }
                    }
                }

                InterestEarned(since: since)
                InterestPlan(accounts: accounts.filter { $0.type == .asset })
            }
            .padding(24)
        }
    }
}

/// Bank and card accounts added up by group, assets first. `cents` is on the normal side.
private struct Holding {
    var name: String
    var type: AccountType
    var cents: Int
    var count: Int

    static func rollUp(_ accounts: [Account], balances: [String: Int]) -> [Holding] {
        let groups = Dictionary(grouping: accounts.filter(\.type.canBeSource), by: \.overviewName)
        let holdings = groups.map { name, members -> Holding in
            let total = members.reduce(0) { $0 + (balances[$1.id] ?? 0) }
            return Holding(name: name, type: members[0].type, cents: total, count: members.count)
        }
        return holdings.sorted { lhs, rhs in
            if lhs.type != rhs.type { return lhs.type == .asset }
            return lhs.cents > rhs.cents
        }
    }
}

/// Interest actually paid, month by month, and the annual rate each payment works out to on that
/// month's average balance.
private struct InterestEarned: View {
    let since: String
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let paid = ledger.interestPaid(since: since)

        ReportSection("Interest earned") {
            if paid.isEmpty {
                Text("No interest payments in this period.").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 16) {
                    Tile(title: "Interest earned", cents: paid.reduce(0) { $0 + $1.cents }, color: .green)
                    Tile(title: "Best month", cents: Dictionary(grouping: paid, by: \.month).values.map { $0.reduce(0) { $0 + $1.cents } }.max() ?? 0,
                         color: .green)
                }
                Chart(paid) { payment in
                    BarMark(x: .value("Month", Day.month(payment.month)), y: .value("Interest", Double(payment.cents) / 100))
                        .foregroundStyle(by: .value("Account", payment.accountName))
                }
                .chartXScale(domain: Array(Set(paid.map(\.month))).sorted().map(Day.month))
                .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: .currency(code: Money.currencyCode)) } }
                .frame(height: 180)

                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                    GridRow {
                        Text("Month"); Text("Account"); Text("Paid"); Text("Average balance"); Text("Works out to")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(paid) { payment in
                        GridRow {
                            Text(Day.month(payment.month))
                            Text(payment.accountName)
                            Text("+\(Money.format(payment.cents))").monospacedDigit().foregroundStyle(.green)
                            Text(Money.format(payment.averageBalanceCents)).monospacedDigit().foregroundStyle(.secondary)
                            Text(payment.effectiveRateMillipercent.map { "\(Rate.format($0)) p.a." } ?? "—").monospacedDigit()
                        }
                    }
                }
            }
        }
    }
}

/// Expected interest for every account with rates set, until each one's last rate period ends.
private struct InterestPlan: View {
    let accounts: [Account]
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let plans = accounts.compactMap { account in ledger.interestProjection(for: account).map { (account, $0) } }

        ReportSection("Interest plan") {
            if plans.isEmpty {
                Text("Set rates on savings accounts (Accounts ▸ Edit ▸ Interest) to plan what they'll earn.")
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 6) {
                    GridRow {
                        Text("Account"); Text("Rate now"); Text("Until"); Text("Balance now"); Text("Interest"); Text("Balance then")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(plans, id: \.0.id) { account, projection in
                        let current = ledger.interestTerms(for: account.id).first { $0.startsOn <= Day.today && Day.today <= $0.endsOn }
                        GridRow {
                            Text(account.name)
                            Text(current?.rateText ?? "—")
                            Text(Day.display(projection.endDate))
                            Text(Money.format(projection.startBalance)).monospacedDigit()
                            Text("+\(Money.format(projection.totalCents))").monospacedDigit().foregroundStyle(.green)
                            Text(Money.format(projection.endBalance)).monospacedDigit()
                        }
                    }
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text("Total").bold(); Text(""); Text(""); Text("")
                        Text("+\(Money.format(plans.reduce(0) { $0 + $1.1.totalCents }))").bold().monospacedDigit().foregroundStyle(.green)
                        Text("")
                    }
                }

                let payments = plans.flatMap { account, projection in
                    projection.payments.map { (month: String($0.date.prefix(7)), name: account.name, cents: $0.cents) }
                }
                Chart(Array(payments.enumerated()), id: \.offset) { _, payment in
                    BarMark(x: .value("Month", Day.month(payment.month)), y: .value("Interest", Double(payment.cents) / 100))
                        .foregroundStyle(by: .value("Account", payment.name))
                }
                .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: .currency(code: Money.currencyCode)) } }
                .frame(height: 180)
            }
        }
    }
}

// MARK: Detailed

/// Every account on its own: balance at the start of the period, ups and downs, and where it ended.
/// Select one to see its statement.
private struct DetailedReport: View {
    let since: String
    @Environment(Ledger.self) private var ledger
    @State private var selection: String?

    var body: some View {
        let summaries = ledger.accountSummaries(since: since)
        let selected = summaries.first { $0.id == selection }?.account

        HSplitView {
            Table(summaries, selection: $selection) {
                TableColumn("Account") { Label($0.account.name, systemImage: $0.account.type.symbol) }
                TableColumn("Group") { Text($0.account.groupName ?? "—").foregroundStyle(.secondary) }
                    .width(min: 60, ideal: 90)
                TableColumn("Start") { Text(Money.format($0.opening)).monospacedDigit() }
                    .width(min: 80, ideal: 100).alignment(.trailing)
                TableColumn("Up") { Text(Money.format($0.increases)).monospacedDigit().foregroundStyle(.green) }
                    .width(min: 80, ideal: 100).alignment(.trailing)
                TableColumn("Down") { Text(Money.format($0.decreases)).monospacedDigit().foregroundStyle(.red) }
                    .width(min: 80, ideal: 100).alignment(.trailing)
                TableColumn("End") { Text(Money.format($0.closing)).monospacedDigit().bold() }
                    .width(min: 80, ideal: 100).alignment(.trailing)
            }
            .frame(minWidth: 520)

            Group {
                if let selected {
                    AccountStatement(account: selected, since: since)
                } else {
                    Text("Select an account to see its statement").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(minWidth: 360)
        }
    }
}

private struct AccountStatement: View {
    let account: Account
    let since: String
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let monthEnds = ledger.monthEndBalances(for: account, since: since)
        let register = ledger.register(for: account).filter { $0.date >= since }
        let projection = account.type == .asset ? ledger.interestProjection(for: account) : nil

        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.name).font(.title2.bold())
                    Text([account.type.name, account.groupName].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                    Text(Money.format(ledger.balances()[account.id] ?? 0)).font(.title.weight(.semibold)).monospacedDigit()
                }

                if !monthEnds.isEmpty {
                    Chart(monthEnds) { month in
                        LineMark(x: .value("Month", Day.month(month.month)), y: .value("Balance", Double(month.cents) / 100))
                        PointMark(x: .value("Month", Day.month(month.month)), y: .value("Balance", Double(month.cents) / 100))
                    }
                    .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: .currency(code: Money.currencyCode).precision(.fractionLength(0))) } }
                    .frame(height: 160)
                }

                if let projection {
                    GroupBox("Interest plan") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(ledger.interestTerms(for: account.id)) { term in
                                Text("\(term.rateText) p.a. · \(Day.display(term.startsOn)) – \(Day.display(term.endsOn))").font(.callout)
                            }
                            Text("Expected +\(Money.format(projection.totalCents)) by \(Day.display(projection.endDate)), ending at \(Money.format(projection.endBalance))")
                                .foregroundStyle(.green)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(4)
                    }
                }

                VStack(alignment: .leading, spacing: 0) {
                    Text("Statement").font(.headline).padding(.bottom, 8)
                    if register.isEmpty { EmptyReport() }
                    ForEach(register) { line in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(line.description).lineLimit(1)
                                Text("\(Day.display(line.date)) · \(line.cents >= 0 ? "from" : "to") \(line.counterpart)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 1) {
                                Text((line.cents >= 0 ? "+" : "") + Money.format(line.cents)).monospacedDigit()
                                    .foregroundStyle(line.cents >= 0 ? .green : .red)
                                Text(Money.format(line.balance)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 5)
                        Divider()
                    }
                }
            }
            .padding(20)
        }
    }
}

// MARK: Pieces

private struct Tile: View {
    let title: String
    let cents: Int
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(Money.format(cents)).font(.title.weight(.semibold)).monospacedDigit().foregroundStyle(color)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct HorizontalBars: View {
    let totals: [Ledger.NamedTotal]
    let color: Color

    var body: some View {
        Chart(totals.prefix(15)) { total in
            BarMark(x: .value("Amount", Double(total.cents) / 100), y: .value("Category", total.name))
                .foregroundStyle(color.gradient)
                .annotation(position: .trailing) {
                    Text(Money.format(total.cents)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
        }
        .chartXAxis(.hidden)
        .frame(height: CGFloat(min(totals.count, 15)) * 30 + 20)
    }
}

private struct ReportSection<Content: View>: View {
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content
        }
    }
}

private struct EmptyReport: View {
    var body: some View {
        Text("Nothing here for this period yet.").foregroundStyle(.secondary)
    }
}
