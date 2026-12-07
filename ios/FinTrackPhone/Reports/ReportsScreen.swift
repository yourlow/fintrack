import Charts
import SwiftUI

/// The Mac's reports, stacked for a phone: income and spending, where it went, money flows, what you
/// have and owe, interest earned, and each account's movement over the period.
struct ReportsScreen: View {
    enum Mode: String, CaseIterable, Identifiable {
        case overview = "Overview", accounts = "Accounts"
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
        NavigationStack {
            Group {
                switch mode {
                case .overview: OverviewReport(since: since)
                case .accounts: AccountsReport(since: since)
                }
            }
            .navigationTitle("Reports")
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Period", systemImage: "calendar") {
                        Picker("Period", selection: $months) {
                            Text("3 months").tag(3)
                            Text("6 months").tag(6)
                            Text("12 months").tag(12)
                            Text("All time").tag(0)
                        }
                    }
                }
            }
        }
    }
}

private struct OverviewReport: View {
    let since: String
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let monthly = ledger.monthlyTotals(since: since)
        let spending = ledger.totals(of: .expense, since: since, grouped: true)
        let flows = ledger.flows(since: since)
        let income = monthly.filter { $0.type == .revenue }.reduce(0) { $0 + $1.cents }
        let expenses = monthly.filter { $0.type == .expense }.reduce(0) { $0 + $1.cents }
        let holdings = Holding.rollUp(ledger.accounts(), balances: ledger.balances())
        let interest = ledger.interestPaid(since: since)

        List {
            Section {
                Grid(horizontalSpacing: 8) {
                    GridRow {
                        Tile(title: "Income", cents: income, color: .green)
                        Tile(title: "Spending", cents: expenses, color: .red)
                        Tile(title: "Saved", cents: income - expenses, color: income >= expenses ? .green : .red)
                    }
                }
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }

            Section("Income and spending by month") {
                if monthly.isEmpty { EmptyReport() } else {
                    Chart(monthly) { total in
                        BarMark(x: .value("Month", Day.month(total.month)), y: .value("Amount", Double(total.cents) / 100))
                            .foregroundStyle(by: .value("Kind", total.type == .revenue ? "Income" : "Spending"))
                            .position(by: .value("Kind", total.type == .revenue ? "Income" : "Spending"))
                    }
                    .chartForegroundStyleScale(["Income": Color.green, "Spending": Color.red])
                    .chartYAxis { AxisMarks { AxisGridLine(); AxisValueLabel(format: .currency(code: Money.currencyCode).precision(.fractionLength(0))) } }
                    .frame(height: 200)
                }
            }

            Section("Where the money went") {
                if spending.isEmpty { EmptyReport() }
                ForEach(spending.prefix(15)) { total in
                    Bar(name: total.name, cents: total.cents, largest: spending.first?.cents ?? 1, color: .red)
                }
            }

            Section("Money flows") {
                if flows.isEmpty { EmptyReport() }
                ForEach(flows.prefix(15)) { flow in
                    HStack {
                        Text("\(flow.from) → \(flow.to)").lineLimit(2)
                        Spacer()
                        Text(Money.format(flow.cents)).monospacedDigit().foregroundStyle(.secondary)
                    }
                }
            }

            Section("What you have and owe") {
                if holdings.isEmpty { EmptyReport() }
                ForEach(holdings, id: \.name) { holding in
                    LabeledContent {
                        Text(Money.format(holding.type == .asset ? holding.cents : -holding.cents)).monospacedDigit()
                    } label: {
                        Label(holding.name, systemImage: holding.type.symbol)
                    }
                }
                if !holdings.isEmpty {
                    LabeledContent("Net worth") {
                        Text(Money.format(holdings.reduce(0) { $0 + ($1.type == .asset ? $1.cents : -$1.cents) }))
                            .monospacedDigit().bold()
                    }
                    .bold()
                }
            }

            Section("Interest earned") {
                if interest.isEmpty {
                    Text("No interest payments in this period.").foregroundStyle(.secondary)
                } else {
                    LabeledContent("Total", value: Money.format(interest.reduce(0) { $0 + $1.cents }))
                    ForEach(interest) { payment in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(payment.accountName)
                                Text(Day.month(payment.month)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("+\(Money.format(payment.cents))").monospacedDigit().foregroundStyle(.green)
                                Text(payment.effectiveRateMillipercent.map { "\(Rate.format($0)) p.a." } ?? "—")
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Each account's opening balance for the period, what went up and down, and where it ended.
private struct AccountsReport: View {
    let since: String
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let summaries = ledger.accountSummaries(since: since).filter { $0.opening != 0 || $0.increases != 0 || $0.decreases != 0 }

        List {
            ForEach(AccountType.allCases) { type in
                let ofType = summaries.filter { $0.account.type == type }
                if !ofType.isEmpty {
                    Section(type.name) {
                        ForEach(ofType) { summary in
                            NavigationLink(value: summary.account) {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(summary.account.name)
                                        Spacer()
                                        Text(Money.format(summary.closing)).monospacedDigit().bold()
                                    }
                                    HStack(spacing: 12) {
                                        Text("Start \(Money.format(summary.opening))")
                                        Text("+\(Money.format(summary.increases))").foregroundStyle(.green)
                                        Text("−\(Money.format(summary.decreases))").foregroundStyle(.red)
                                    }
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .overlay { if summaries.isEmpty { ContentUnavailableView("Nothing in this period", systemImage: "chart.bar") } }
        .navigationDestination(for: Account.self) { AccountRegister(account: $0) }
        .navigationDestination(for: String.self) { TransactionDetail(transactionID: $0) }
    }
}

/// Bank and card accounts added up by group, assets first. `cents` is on the normal side.
private struct Holding {
    var name: String
    var type: AccountType
    var cents: Int

    static func rollUp(_ accounts: [Account], balances: [String: Int]) -> [Holding] {
        Dictionary(grouping: accounts.filter(\.type.canBeSource), by: \.overviewName)
            .map { name, members in
                Holding(name: name, type: members[0].type, cents: members.reduce(0) { $0 + (balances[$1.id] ?? 0) })
            }
            .sorted { lhs, rhs in lhs.type != rhs.type ? lhs.type == .asset : lhs.cents > rhs.cents }
    }
}

private struct Tile: View {
    let title: String
    let cents: Int
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Money.format(cents)).font(.headline).monospacedDigit().foregroundStyle(color)
                .minimumScaleFactor(0.6).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct Bar: View {
    let name: String
    let cents: Int
    let largest: Int
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name).lineLimit(1)
                Spacer()
                Text(Money.format(cents)).monospacedDigit().foregroundStyle(.secondary)
            }
            GeometryReader { proxy in
                Capsule().fill(color.gradient)
                    .frame(width: max(4, proxy.size.width * CGFloat(cents) / CGFloat(max(largest, 1))))
            }
            .frame(height: 6)
        }
    }
}

private struct EmptyReport: View {
    var body: some View {
        Text("Nothing here for this period yet.").foregroundStyle(.secondary)
    }
}
