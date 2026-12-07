import SwiftUI

/// One inbox transaction as a card: tap a category and the next one in the queue slides in, so the
/// inbox can be worked through with a thumb.
struct CategoriseScreen: View {
    let transactionID: String
    /// The inbox order when this was opened; categorising moves to the next one still waiting.
    let queue: [String]

    @Environment(Ledger.self) private var ledger
    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismiss) private var dismiss
    @State private var currentID: String?
    @State private var picking = false
    @State private var editing = false

    var body: some View {
        let id = currentID ?? transactionID
        let pending = Set(ledger.transactions(.pending, ascending: true).map(\.id))

        Group {
            if let transaction = ledger.transaction(id) {
                card(transaction, remaining: queue.filter(pending.contains).count)
                    .id(transaction.id)
                    .transition(.asymmetric(insertion: .move(edge: .trailing), removal: .move(edge: .leading)))
            } else {
                ContentUnavailableView("Transaction removed", systemImage: "questionmark.folder")
            }
        }
        .animation(.snappy, value: id)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func card(_ transaction: Transaction, remaining: Int) -> some View {
        let accounts = ledger.accounts()
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let entries = ledger.entries(for: transaction.id)
        let claimed = Set((transaction.isMoneyOut ? transaction.debitAccounts : transaction.creditAccounts).components(separatedBy: ", "))
        let quick = ledger.shortcuts().compactMap { byID[$0.accountID] }.filter { $0.id != transaction.sourceAccountID }

        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Day.display(transaction.date)).font(.subheadline).foregroundStyle(.secondary)
                    DescriptionField(transaction: transaction).id(transaction.id)
                    Text(transaction.rawDescription).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 10) {
                    AmountText(cents: transaction.amountCents).font(.system(size: 38, weight: .semibold))
                    FlowSummary(transaction: transaction)
                }

                if transaction.sourceAccountID == nil {
                    Label("No bank account set. Edit the transaction to choose one.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                } else {
                    if entries.count > 2 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Split").font(.headline)
                            ForEach(entries) { entry in
                                HStack {
                                    Text(entry.side.short).font(.caption.bold()).foregroundStyle(entry.side.color)
                                    Text(byID[entry.accountID]?.name ?? "Unknown")
                                    Spacer()
                                    Text(Money.format(entry.amountCents)).monospacedDigit()
                                }
                            }
                        }
                    }
                    if !quick.isEmpty {
                        categoryGroup("Quick categories", accounts: quick, claimed: claimed, prominent: true, transaction: transaction)
                    }
                    ForEach(CategorySections.sections(for: transaction, accounts: accounts)) { section in
                        categoryGroup(section.title, accounts: section.accounts, claimed: claimed, prominent: false, transaction: transaction)
                    }
                    Button { picking = true } label: {
                        Label("Search or create a category", systemImage: "magnifyingglass")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .padding()
        }
        .navigationTitle(remaining > 0 ? "\(remaining) to go" : "Inbox")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Skip", systemImage: "forward") { advance(from: transaction.id) }
                    .disabled(next(after: transaction.id) == nil)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Details", systemImage: "info.circle") { editing = true }
            }
        }
        .sheet(isPresented: $picking) {
            CategoryPicker(title: transaction.isMoneyOut ? "Where did it go?" : "Where did it come from?",
                           accounts: accounts.filter { $0.id != transaction.sourceAccountID },
                           newAccountType: transaction.isMoneyOut ? .expense : .revenue) { claim(transaction, as: $0) }
        }
        .sheet(isPresented: $editing) {
            NavigationStack { TransactionDetail(transactionID: transaction.id) }
        }
    }

    private func categoryGroup(_ title: String, accounts: [Account], claimed: Set<String>, prominent: Bool,
                               transaction: Transaction) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 8)], spacing: 8) {
                ForEach(accounts) { account in
                    Button { claim(transaction, as: account.id) } label: {
                        Text(account.name)
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(.bordered)
                    .tint(claimed.contains(account.name) ? .accentColor : prominent ? .purple : nil)
                }
            }
        }
    }

    private func claim(_ transaction: Transaction, as accountID: String) {
        var done = false
        ledger.perform {
            try ledger.categorise(transaction, as: accountID, undoManager: undoManager)
            done = true
        }
        if done { advance(from: transaction.id) }
    }

    /// The next transaction in the queue that still needs categorising.
    private func next(after id: String) -> String? {
        let pending = Set(ledger.transactions(.pending, ascending: true).map(\.id))
        let start = (queue.firstIndex(of: id) ?? -1) + 1
        return queue[start...].first { pending.contains($0) && $0 != id }
            ?? queue[..<min(start, queue.count)].first { pending.contains($0) && $0 != id }
    }

    private func advance(from id: String) {
        if let next = next(after: id) { currentID = next } else { dismiss() }
    }
}

/// Your own name for a transaction, saved when you press Return or leave the field.
private struct DescriptionField: View {
    let transaction: Transaction
    @Environment(Ledger.self) private var ledger
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(transaction.rawDescription, text: $text)
            .font(.title2.weight(.semibold))
            .focused($focused)
            .submitLabel(.done)
            .onAppear { text = transaction.description ?? "" }
            .onSubmit(save)
            .onChange(of: focused) { if !focused { save() } }
    }

    private func save() {
        guard text != (transaction.description ?? "") else { return }
        ledger.perform { try ledger.setDescription(text, for: transaction.id) }
    }
}
