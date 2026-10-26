import SwiftUI

/// Bank accounts at Redbark, each matched to a ledger account, with a Sync Now that pulls new
/// posted transactions into the inbox.
struct BankFeedsView: View {
    @Environment(Ledger.self) private var ledger
    @Environment(BankSync.self) private var sync
    @Environment(AppState.self) private var app

    var body: some View {
        let feeds = ledger.bankFeeds()
        let accounts = ledger.accounts()
        // Worked out once for the screen, not per card: interest scans every transaction.
        let yearAgo = Day.string(Calendar.current.date(byAdding: .year, value: -1, to: Date())!)
        let earned = Dictionary(grouping: ledger.interestPaid(since: yearAgo), by: \.accountID)
            .mapValues { $0.reduce(0) { $0 + $1.cents } }
        let linkedAccounts = Set(feeds.compactMap(\.accountID))

        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                SyncHeader(feeds: feeds)

                if let error = sync.lastError {
                    Banner(symbol: "exclamationmark.triangle.fill", color: .orange, text: error) {
                        Button("Dismiss") { sync.dismissError() }
                    }
                } else if let result = sync.lastResult, !sync.isSyncing {
                    Banner(symbol: "checkmark.circle.fill", color: .green, text: summary(result)) {
                        if result.imported > 0 { Button("Go to Inbox") { app.screen = .inbox } }
                    }
                }

                if !sync.hasKey {
                    ContentUnavailableView {
                        Label("Connect Redbark", systemImage: "key")
                    } description: {
                        Text("Add your Redbark API key in Settings to bring in transactions from your banks.")
                    } actions: {
                        SettingsLink { Text("Open Settings…") }
                    }
                } else if feeds.isEmpty {
                    ContentUnavailableView {
                        Label(sync.lastResult == nil ? "Sync to find your banks" : "No banks connected yet",
                              systemImage: "building.columns")
                    } description: {
                        Text(sync.lastResult == nil
                             ? "Press Sync Now to load the bank accounts you've connected at Redbark."
                             : "Connect ING, Suncorp, ubank and the rest at Redbark, then press Sync Now.")
                    } actions: {
                        Link("Open Redbark", destination: Redbark.appURL)
                    }
                } else {
                    ForEach(Dictionary(grouping: feeds, by: \.institution).sorted { $0.key < $1.key }, id: \.key) { institution, feeds in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                InstitutionLogo(url: feeds.first?.institutionLogo, name: institution, size: 22)
                                Text(institution).font(.headline)
                            }
                            // Not lazy: a handful of cards of different heights, so the scroll height stays put.
                            Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                                ForEach(Array(stride(from: 0, to: feeds.count, by: 2)), id: \.self) { start in
                                    GridRow(alignment: .top) {
                                        ForEach(feeds[start..<min(start + 2, feeds.count)]) { feed in
                                            FeedCard(feed: feed, accounts: accounts,
                                                     taken: linkedAccounts.subtracting([feed.accountID].compactMap { $0 }),
                                                     earned: feed.accountID.flatMap { earned[$0] } ?? 0)
                                        }
                                        if start + 1 == feeds.count { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                                    }
                                }
                            }
                        }
                    }
                    Text("Only posted transactions come in; pending ones wait until they settle. Re-syncing never duplicates, and transactions you already imported by CSV are matched up by date and amount.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(24)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .toolbar {
            SyncButton()
        }
    }

    private func summary(_ result: BankSync.Result) -> String {
        var parts = [result.imported == 0 ? "Up to date, nothing new"
                     : "Imported \(result.imported) new transaction\(result.imported == 1 ? "" : "s")"]
        if result.transfers > 0 { parts.append("matched \(result.transfers) transfer\(result.transfers == 1 ? "" : "s") between your accounts") }
        if result.newAccounts > 0 { parts.append("found \(result.newAccounts) new account\(result.newAccounts == 1 ? "" : "s") to set up") }
        return parts.joined(separator: " · ")
    }
}

/// The ⌘R button, also used in the inbox toolbar.
struct SyncButton: View {
    @Environment(Ledger.self) private var ledger
    @Environment(BankSync.self) private var sync

    var body: some View {
        Button { sync.sync(ledger) } label: {
            Label(sync.isSyncing ? "Syncing…" : "Sync Now", systemImage: "arrow.triangle.2.circlepath")
                .symbolEffect(.rotate, isActive: sync.isSyncing)
        }
        .labelStyle(.titleAndIcon)
        .disabled(sync.isSyncing || !sync.hasKey)
        .help("Fetch new transactions from your banks (⌘R)")
    }
}

private struct SyncHeader: View {
    let feeds: [Ledger.BankFeed]
    @Environment(Ledger.self) private var ledger
    @Environment(BankSync.self) private var sync

    var body: some View {
        let linked = feeds.filter(\.isLinked)
        let last = feeds.compactMap(\.lastSyncedAt).max().flatMap { ISO8601DateFormatter().date(from: $0) }

        HStack(alignment: .center, spacing: 16) {
            Image(systemName: "building.columns.fill")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(LinearGradient(colors: [.teal, .blue], startPoint: .topLeading, endPoint: .bottomTrailing),
                            in: RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 3) {
                Text("Bank Feeds").font(.largeTitle.bold())
                Group {
                    if sync.isSyncing {
                        Text(sync.status)
                    } else if let last {
                        Text("\(linked.count) of \(feeds.count) account\(feeds.count == 1 ? "" : "s") importing · synced \(last, format: .relative(presentation: .named))")
                    } else {
                        Text("Open banking through Redbark")
                    }
                }
                .foregroundStyle(.secondary)
            }
            Spacer()
            Button { sync.sync(ledger) } label: {
                HStack(spacing: 8) {
                    if sync.isSyncing { ProgressView().controlSize(.small) }
                    else { Image(systemName: "arrow.triangle.2.circlepath") }
                    Text(sync.isSyncing ? "Syncing…" : "Sync Now")
                }
                .padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(sync.isSyncing || !sync.hasKey)
        }
    }
}

private struct FeedCard: View {
    let feed: Ledger.BankFeed
    let accounts: [Account]
    /// Ledger accounts other feeds already import into.
    let taken: Set<String>
    let earned: Int
    @Environment(Ledger.self) private var ledger
    @State private var confirmingNew = false

    var body: some View {
        let sources = accounts.filter(\.type.canBeSource)
        let linked = feed.accountID.flatMap { id in accounts.first { $0.id == id } }

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    // Your name for it first: the bank only says "EVERYDAY ESSENTIALS", not whose it is.
                    Text(linked?.name ?? feed.name).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(([linked == nil ? nil : feed.name] + [feed.accountNumber.map { "•••• \($0.suffix(4))" }])
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .help("Rename it in Accounts (⌘3); syncing keeps your name")
                }
                Spacer()
                if let balance = feed.balanceCents {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Money.format(balance)).font(.title3.weight(.semibold)).monospacedDigit()
                        Text("at the bank").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Picker("Into", selection: Binding {
                feed.accountID
            } set: { id in
                ledger.perform { try ledger.link(feed, to: id) }
            }) {
                Text("Don't import").tag(String?.none)
                Divider()
                ForEach(sources) { account in
                    Label(account.name, systemImage: account.type.symbol)
                        .tag(Optional(account.id))
                        .disabled(taken.contains(account.id))
                }
            }

            if linked == nil {
                Button("Create “\(feed.name)” and import into it") { confirmingNew = true }
                    .buttonStyle(.link)
                    .font(.callout)
            } else {
                DatePicker("From", selection: Binding {
                    Day.date(feed.syncFrom) ?? Date()
                } set: { date in
                    ledger.perform { try ledger.setSyncFrom(Day.string(date), for: feed) }
                }, in: ...Date(), displayedComponents: .date)
                .help("Transactions before this date aren't imported")
            }

            if let linked, let bank = feed.balanceCents {
                Reconciliation(bank: bank, ours: ledger.bankStyleBalance(of: linked.id), isLiability: linked.type == .liability)
            }

            if let linked, linked.type == .asset {
                FeedInterest(feed: feed, accountID: linked.id, earned: earned)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(16)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(feed.isLinked ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.2)))
        .opacity(feed.isLinked ? 1 : 0.85)
        .confirmationDialog("Create a new account for \(feed.institution) \(feed.name)?", isPresented: $confirmingNew) {
            Button("Bank account (Asset)") { create(.asset) }
            Button("Credit card or loan (Liability)") { create(.liability) }
        }
    }

    private func create(_ type: AccountType) {
        ledger.perform {
            let taken = Set(ledger.accounts().map { $0.name.lowercased() })
            let name = taken.contains(feed.name.lowercased()) ? "\(feed.institution) \(feed.name)" : feed.name
            let account = try ledger.saveAccount(id: nil, name: name, type: type)
            try ledger.link(feed, to: account.id)
        }
    }
}

/// The bank's published rates for this balance, what they add up to now, interest earned this past
/// year, and whether projections use them.
private struct FeedInterest: View {
    let feed: Ledger.BankFeed
    let accountID: String
    let earned: Int
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let rates = ledger.applicableRates(ledger.bankRates(for: feed.remoteID), balance: feed.balanceCents ?? 0)
        let terms = ledger.bankRateTerms(for: feed)
        let inUse = ledger.interestTerms(for: accountID)
        let current = terms.first { $0.startsOn <= Day.today && Day.today <= $0.endsOn }
        let introEnds = terms.count == 2 ? terms[0].endsOn : nil
        let sameAsInUse = terms.map { [$0.rateMillipercent.description, $0.startsOn, $0.endsOn] }
            == inUse.map { [$0.rateMillipercent.description, $0.startsOn, $0.endsOn] }

        if !rates.isEmpty || earned > 0 {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Interest", systemImage: "percent").font(.callout.weight(.semibold))
                    Spacer()
                    if let current {
                        Text("\(current.rateText) p.a.").font(.callout.weight(.semibold)).monospacedDigit().foregroundStyle(.green)
                    }
                }
                if !rates.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(rates) { rate in
                            Text("\(rate.name) \(Rate.format(rate.rateMillipercent))"
                                 + (rate.isIntroductory ? introEnds.map { " until \(Day.display($0))" } ?? "" : ""))
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.green.opacity(0.12), in: Capsule())
                                .help(rate.conditions ?? "")
                        }
                    }
                }
                if let bonus = rates.first(where: { $0.kind == "BONUS" }), let conditions = bonus.conditions {
                    Text("Bonus if: \(conditions)").font(.caption).foregroundStyle(.secondary).lineLimit(2).help(conditions)
                }
                HStack {
                    if earned > 0 {
                        Text("Earned \(Money.format(earned)) in the last 12 months").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !terms.isEmpty {
                        if sameAsInUse {
                            Label("Used for projections", systemImage: "checkmark").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Button("Use for projections") { ledger.perform { try ledger.useBankRates(for: feed) } }
                                .buttonStyle(.link)
                                .font(.caption)
                                .help("Replace this account's rate periods with the bank's")
                        }
                    }
                }
            }
        }
    }
}

/// Bank's balance against the ledger's: a tick when they agree, the gap when they don't.
private struct Reconciliation: View {
    let bank: Int
    let ours: Int
    let isLiability: Bool

    var body: some View {
        // Cards may report what's owed as positive or negative; either way it's the same debt.
        let matches = bank == ours || (isLiability && abs(bank) == abs(ours))
        HStack(spacing: 6) {
            Image(systemName: matches ? "checkmark.seal.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(matches ? .green : .orange)
            if matches {
                Text("FinTrack matches the bank")
            } else {
                Text("FinTrack says \(Money.format(ours)), off by \(Money.format(abs(abs(bank) - abs(ours))))")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .help(matches ? "" : "Usually an opening balance to set, or transactions from before the import date")
    }
}

private struct Banner<Actions: View>: View {
    let symbol: String
    let color: Color
    let text: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color)
            Text(text)
            Spacer()
            actions
        }
        .padding(12)
        .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
    }
}

private struct InstitutionLogo: View {
    let url: String?
    let name: String
    let size: CGFloat

    var body: some View {
        AsyncImage(url: url.flatMap(URL.init(string:))) { image in
            image.resizable().scaledToFit()
        } placeholder: {
            Text(name.prefix(1))
                .font(.system(size: size * 0.55, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(.blue.gradient)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.25))
    }
}
