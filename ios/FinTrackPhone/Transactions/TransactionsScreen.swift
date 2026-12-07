import SwiftUI

/// Every transaction, newest first, filtered like the Mac's Transactions screen.
struct TransactionsScreen: View {
    @Environment(Ledger.self) private var ledger
    @Environment(CloudSync.self) private var sync
    @Environment(\.undoManager) private var undoManager
    @State private var filter: Ledger.Filter = .all
    @State private var search = ""
    @State private var query = ""
    @State private var adding = false

    var body: some View {
        let transactions = ledger.transactions(filter, search: query)

        NavigationStack {
            List {
                Section {
                    ForEach(transactions) { transaction in
                        NavigationLink(value: transaction.id) {
                            TransactionRow(transaction: transaction, showsCategory: true)
                        }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) {
                                ledger.perform { try ledger.deleteTransactions([transaction.id], undoManager: undoManager) }
                            }
                        }
                    }
                } footer: {
                    Text("\(transactions.count) transaction\(transactions.count == 1 ? "" : "s")")
                }
            }
            .listStyle(.plain)
            .overlay {
                if transactions.isEmpty {
                    ContentUnavailableView(query.isEmpty ? "No transactions" : "No matches", systemImage: "list.bullet.rectangle")
                }
            }
            .navigationTitle(filter == .all ? "Transactions" : filter.rawValue)
            .navigationDestination(for: String.self) { TransactionDetail(transactionID: $0) }
            .searchable(text: $search, prompt: "Search")
            .task(id: search) {
                try? await Task.sleep(for: .milliseconds(200))
                if !Task.isCancelled { query = search }
            }
            .refreshable { await sync.syncNow() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SyncToolbarBadge() }
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("Filter", systemImage: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") {
                        Picker("Show", selection: $filter) {
                            ForEach(Ledger.Filter.allCases) { Text($0.rawValue).tag($0) }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Transaction", systemImage: "plus") { adding = true }
                }
            }
            .sheet(isPresented: $adding) { NewTransactionSheet() }
        }
    }
}

/// Adds a cash or manual transaction: money in or out of one of your accounts, to one category.
struct NewTransactionSheet: View {
    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var date = Date()
    @State private var description = ""
    @State private var amount = ""
    @State private var moneyOut = true
    @State private var sourceID: String?
    @State private var categoryID: String?
    @State private var pickingCategory = false

    var body: some View {
        let accounts = ledger.accounts()
        let sources = accounts.filter(\.type.canBeSource)
        let cents = Money.cents(from: amount).map(abs)

        NavigationStack {
            Form {
                Section {
                    TextField("Description", text: $description)
                    TextField("Amount", text: $amount).keyboardType(.decimalPad)
                    Picker("Direction", selection: $moneyOut) {
                        Text("Money out").tag(true)
                        Text("Money in").tag(false)
                    }
                    .pickerStyle(.segmented)
                    DatePicker("Date", selection: $date, displayedComponents: .date)
                }
                Section {
                    Picker(moneyOut ? "Paid from" : "Paid into", selection: $sourceID) {
                        Text("Choose…").tag(String?.none)
                        ForEach(sources) { Text($0.name).tag(Optional($0.id)) }
                    }
                    Button { pickingCategory = true } label: {
                        LabeledContent(moneyOut ? "Went to" : "Came from",
                                       value: accounts.first { $0.id == categoryID }?.name ?? "Choose…")
                    }
                    .tint(.primary)
                }
            }
            .navigationTitle("New Transaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(cents: cents ?? 0) }
                        .disabled(description.trimmingCharacters(in: .whitespaces).isEmpty || (cents ?? 0) == 0 || sourceID == nil)
                }
            }
            .sheet(isPresented: $pickingCategory) {
                CategoryPicker(title: moneyOut ? "Where did it go?" : "Where did it come from?",
                               accounts: accounts.filter { $0.id != sourceID },
                               newAccountType: moneyOut ? .expense : .revenue) { categoryID = $0 }
            }
        }
    }

    private func save(cents: Int) {
        ledger.perform {
            let id = try ledger.saveTransaction(id: nil, fields: .init(
                date: Day.string(date), rawDescription: description.trimmingCharacters(in: .whitespaces),
                amountCents: moneyOut ? -cents : cents, sourceAccountID: sourceID), entries: [])
            if let categoryID, let transaction = ledger.transaction(id) {
                try ledger.categorise(transaction, as: categoryID, undoManager: nil)
            }
            dismiss()
        }
    }
}
