import SwiftUI

/// Transactions still to categorise. Tap one to work through the inbox a card at a time, swipe right
/// for your quick categories, swipe left to delete, or select several and categorise them together.
struct InboxScreen: View {
    @Environment(Ledger.self) private var ledger
    @Environment(CloudSync.self) private var sync
    @Environment(\.undoManager) private var undoManager

    @State private var path: [String] = []
    @State private var search = ""
    @State private var selection = Set<String>()
    @State private var editMode: EditMode = .inactive
    @State private var picking: PickTarget?
    @State private var deleting: Transaction?
    @State private var aiTargets: [Transaction]?
    @AppStorage("phoneInboxNewestFirst") private var newestFirst = false
    @AppStorage("phoneInboxAccount") private var accountFilter = ""

    private enum PickTarget: Identifiable {
        case one(Transaction)
        case several([Transaction])
        var id: String {
            switch self {
            case .one(let transaction): transaction.id
            case .several(let transactions): transactions.map(\.id).joined()
            }
        }
    }

    var body: some View {
        let all = ledger.transactions(.pending, ascending: true)
        let shown = arranged(all)

        NavigationStack(path: $path) {
            Group {
                if all.isEmpty {
                    ContentUnavailableView("All caught up", systemImage: "checkmark.circle",
                                           description: Text("New bank transactions arrive from your Mac through iCloud."))
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    list(shown)
                }
            }
            .navigationTitle("Inbox")
            .navigationDestination(for: String.self) { id in
                CategoriseScreen(transactionID: id, queue: shown.map(\.id))
            }
            .searchable(text: $search, prompt: "Description, account, amount")
            .refreshable { await sync.syncNow() }
            .toolbar { toolbar(all: all, shown: shown) }
            .environment(\.editMode, $editMode)
            .sheet(item: $picking) { target in picker(for: target) }
            .sheet(item: Binding { aiTargets.map { AIBatch(transactions: $0) } } set: { aiTargets = $0?.transactions }) { batch in
                AICategoriseScreen(transactions: batch.transactions)
            }
            .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } },
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    if let deleting { ledger.perform { try ledger.deleteTransactions([deleting.id], undoManager: undoManager) } }
                }
            }
        }
    }

    private func list(_ shown: [Transaction]) -> some View {
        let shortcuts = ledger.shortcuts()
        let names = Dictionary(uniqueKeysWithValues: ledger.accounts().map { ($0.id, $0.name) })

        return List(selection: $selection) {
            Section {
                ForEach(shown) { transaction in
                    NavigationLink(value: transaction.id) {
                        TransactionRow(transaction: transaction)
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: false) {
                        // Your quick categories (the Mac's shortcut keys), up to three.
                        ForEach(shortcuts.filter { $0.accountID != transaction.sourceAccountID }.prefix(3)) { shortcut in
                            Button(names[shortcut.accountID] ?? shortcut.name) { apply(shortcut, to: transaction) }
                                .tint(.accentColor)
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = transaction }
                        Button("Categorise", systemImage: "tag") { picking = .one(transaction) }
                            .tint(.orange)
                    }
                    .contextMenu { menu(for: transaction) }
                }
            } footer: {
                Text("\(shown.count) to categorise")
            }
        }
        .listStyle(.plain)
    }

    @ToolbarContentBuilder
    private func toolbar(all: [Transaction], shown: [Transaction]) -> some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) { SyncToolbarBadge() }
        if editMode.isEditing {
            let chosen = shown.filter { selection.contains($0.id) }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Done") { editMode = .inactive; selection.removeAll() }
            }
            ToolbarItemGroup(placement: .bottomBar) {
                Button(selection.count == shown.count ? "Select None" : "Select All") {
                    selection = selection.count == shown.count ? [] : Set(shown.map(\.id))
                }
                Spacer()
                Button("AI", systemImage: "sparkles") { aiTargets = chosen.filter(isAIEligible) }
                    .disabled(!chosen.contains(where: isAIEligible))
                Button("Categorise \(chosen.count)") { picking = .several(chosen) }
                    .disabled(chosen.isEmpty)
            }
        } else {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Sort & Filter", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle") {
                    Picker("Order", selection: $newestFirst) {
                        Text("Oldest first").tag(false)
                        Text("Newest first").tag(true)
                    }
                    let withPending = Set(all.compactMap(\.sourceAccountID))
                    Picker("Account", selection: $accountFilter) {
                        Text("All accounts").tag("")
                        ForEach(ledger.accounts().filter { withPending.contains($0.id) }) { Text($0.name).tag($0.id) }
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Select", systemImage: "checkmark.circle") { editMode = .active }
                    Button("Categorise with AI", systemImage: "sparkles") { aiTargets = shown.filter(isAIEligible) }
                        .disabled(!shown.contains(where: isAIEligible))
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for transaction: Transaction) -> some View {
        let sections = CategorySections.sections(for: transaction, accounts: ledger.accounts())
        Menu(transaction.isMoneyOut ? "Went to" : "Came from") {
            ForEach(sections) { section in
                Section(section.title) {
                    ForEach(section.accounts) { account in
                        Button(account.name) { claim(transaction, as: account.id) }
                    }
                }
            }
        }
        Button("Search Categories…", systemImage: "magnifyingglass") { picking = .one(transaction) }
        Button("Delete…", systemImage: "trash", role: .destructive) { deleting = transaction }
    }

    @ViewBuilder
    private func picker(for target: PickTarget) -> some View {
        let accounts = ledger.accounts()
        switch target {
        case .one(let transaction):
            CategoryPicker(title: transaction.isMoneyOut ? "Where did it go?" : "Where did it come from?",
                           accounts: accounts.filter { $0.id != transaction.sourceAccountID },
                           newAccountType: transaction.isMoneyOut ? .expense : .revenue) { claim(transaction, as: $0) }
        case .several(let transactions):
            CategoryPicker(title: "Categorise \(transactions.count)", accounts: accounts,
                           newAccountType: transactions.allSatisfy(\.isMoneyOut) ? .expense : .revenue) { id in
                ledger.perform {
                    for transaction in transactions where transaction.sourceAccountID != id {
                        try ledger.categorise(transaction, as: id, undoManager: undoManager)
                    }
                    undoManager?.setActionName("Categorise \(transactions.count)")
                }
                selection.removeAll()
                editMode = .inactive
            }
        }
    }

    // MARK: Actions

    private func claim(_ transaction: Transaction, as accountID: String) {
        ledger.perform { try ledger.categorise(transaction, as: accountID, undoManager: undoManager) }
    }

    private func apply(_ shortcut: Shortcut, to transaction: Transaction) {
        ledger.perform { try ledger.apply(shortcut, to: transaction, undoManager: undoManager) }
    }

    private func isAIEligible(_ transaction: Transaction) -> Bool {
        transaction.sourceAccountID != nil && transaction.entryCount == 0
    }

    // MARK: Sort and filter

    private var isFiltered: Bool { !accountFilter.isEmpty }

    private func arranged(_ all: [Transaction]) -> [Transaction] {
        let ordered = newestFirst ? all.reversed() : all
        let needle = Ledger.searchNeedle(search)
        let keys = needle.isEmpty ? [:] : ledger.pendingSearchKeys()
        guard !needle.isEmpty || isFiltered else { return ordered }
        return ordered.filter { transaction in
            (accountFilter.isEmpty || transaction.sourceAccountID == accountFilter)
                && (needle.isEmpty || keys[transaction.id].map { Ledger.key($0, contains: needle) } == true)
        }
    }
}

/// A set of transactions handed to the AI sheet.
struct AIBatch: Identifiable {
    var transactions: [Transaction]
    var id: String { transactions.map(\.id).joined(separator: ",") }
}
