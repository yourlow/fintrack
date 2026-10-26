import SwiftUI

/// Uncategorised transactions, oldest first unless you sort them otherwise, worked through from the
/// keyboard. Applying a shortcut balances the transaction, which drops it from the list and moves to the next.
struct InboxView: View {
    enum Sort: String, CaseIterable, Identifiable {
        case oldest = "Oldest first", newest = "Newest first"
        case largest = "Largest amount", smallest = "Smallest amount"
        case description = "Description A–Z"
        var id: String { rawValue }
    }

    enum Direction: String, CaseIterable, Identifiable {
        case all = "Money in and out", out = "Money out", into = "Money in"
        var id: String { rawValue }
    }

    @Environment(Ledger.self) private var ledger
    @Environment(AppState.self) private var app
    @Environment(\.undoManager) private var undoManager

    /// ⌘/⇧-click selects several; one selected shows its detail and takes the keyboard shortcuts.
    @State private var selection = Set<String>()
    @State private var search = ""
    @State private var pickingForSelection = false
    @State private var editing: EditorTarget?
    @State private var picking: Transaction?
    @State private var deleting: Transaction?
    @State private var renameText = ""
    @AppStorage("inboxSort") private var sort: Sort = .oldest
    @AppStorage("inboxDirection") private var direction: Direction = .all
    /// A bank account's id, or empty for all of them.
    @AppStorage("inboxAccount") private var accountFilter = ""
    @FocusState private var focus: Field?

    private enum Field { case list, rename }

    private var selectedID: String? {
        get { selection.count == 1 ? selection.first : nil }
        nonmutating set { selection = newValue.map { [$0] } ?? [] }
    }

    var body: some View {
        let all = ledger.transactions(.pending, ascending: true)
        let pending = arranged(all)
        let accounts = ledger.accounts()
        let shortcuts = ledger.shortcuts()
        let selected = pending.first { $0.id == selectedID }
        let several = selection.count > 1 ? pending.filter { selection.contains($0.id) } : []

        Group {
            if pending.isEmpty, !all.isEmpty {
                ContentUnavailableView {
                    Label("Nothing matches", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text("\(all.count) transaction\(all.count == 1 ? "" : "s") to categorise are hidden by the search or filter.")
                } actions: {
                    Button("Show All", action: showAll)
                }
            } else if pending.isEmpty {
                ContentUnavailableView {
                    Label("All caught up", systemImage: "checkmark.circle")
                } description: {
                    Text("Every transaction is categorised. Sync your banks (⌘R) or import a CSV to bring in more.")
                } actions: {
                    Button("Import Bank CSV…") { app.importingCSV = true }
                }
            } else {
                HSplitView {
                    list(pending, of: all.count)
                        .frame(minWidth: 320, idealWidth: 400)
                    if !several.isEmpty {
                        selectionPanel(several, pending: pending)
                            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    } else if let selected {
                        detail(selected, accounts: accounts, shortcuts: shortcuts)
                            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        Text("Select a transaction").foregroundStyle(.secondary)
                            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .toolbar {
            sortAndFilter(accounts: accounts.filter { account in all.contains { $0.sourceAccountID == account.id } })
            SyncButton()
            Button("Categorise with AI", systemImage: "sparkles") { categoriseWithAI(pending) }
                .labelStyle(.titleAndIcon)
                .foregroundStyle(.purple)
                .help("Categorise the selected rows, or everything the search shows, with AI (⇧⌘A)")
                .disabled(pending.isEmpty)
            Button("New Transaction", systemImage: "plus") { editing = .new }
                .keyboardShortcut("n", modifiers: .command)
        }
        .onAppear {
            if selectedID == nil { selectedID = pending.first?.id }
            focus = .list
        }
        .searchable(text: $search, placement: .toolbar, prompt: "Search the inbox")
        .onChange(of: app.inboxAIRequest) { categoriseWithAI(pending) }
        .onSubmit(of: .search) { focus = .list }
        .onChange(of: pending.map(\.id)) { old, new in
            // Drop rows that left the list; if none are left, keep the cursor at the same position.
            let still = selection.intersection(new)
            guard still.count != selection.count || selection.isEmpty else { return }
            if !still.isEmpty { selection = still; return }
            let index = selection.compactMap { old.firstIndex(of: $0) }.min() ?? 0
            selectedID = new[safe: min(index, new.count - 1)]
        }
        .onChange(of: selectedID) {
            renameText = ledger.transactions(.pending, ascending: true).first { $0.id == selectedID }?.description ?? ""
        }
        .sheet(item: $editing, onDismiss: { focus = .list }) { target in
            TransactionEditor(target: target)
        }
        .sheet(item: $picking, onDismiss: { focus = .list }) { transaction in
            AccountPicker(title: transaction.isMoneyOut ? "Where did “\(transaction.title)” go?" : "Where did “\(transaction.title)” come from?",
                          accounts: accounts.filter { $0.id != transaction.sourceAccountID },
                          newAccountType: transaction.amountCents < 0 ? .expense : .revenue,
                          onPick: { id in
                              ledger.perform { try ledger.categorise(transaction, as: id, undoManager: undoManager) }
                              focus = .list
                          },
                          onCreate: { name in
                              var id: String?
                              ledger.perform {
                                  id = try ledger.saveAccount(id: nil, name: name,
                                                              type: transaction.amountCents < 0 ? .expense : .revenue).id
                              }
                              return id
                          })
        }
        .sheet(isPresented: $pickingForSelection, onDismiss: { focus = .list }) {
            AccountPicker(title: "Where did these \(several.count) go or come from?",
                          accounts: accounts,
                          newAccountType: several.allSatisfy(\.isMoneyOut) ? .expense : .revenue,
                          onPick: { id in categoriseSelection(several, as: id) },
                          onCreate: { name in
                              var id: String?
                              ledger.perform {
                                  id = try ledger.saveAccount(id: nil, name: name,
                                                              type: several.allSatisfy(\.isMoneyOut) ? .expense : .revenue).id
                              }
                              return id
                          })
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
            Button("Delete", role: .destructive) {
                if let deleting {
                    ledger.perform { try ledger.deleteTransactions([deleting.id], undoManager: undoManager) }
                }
                focus = .list
            }
        } message: {
            Text("You can undo this with ⌘Z.")
        }
    }

    // MARK: Sort and filter

    private var isFiltered: Bool { direction != .all || !accountFilter.isEmpty }
    private var isNarrowed: Bool { isFiltered || !search.trimmingCharacters(in: .whitespaces).isEmpty }

    private func showAll() {
        direction = .all
        accountFilter = ""
        search = ""
    }

    private func arranged(_ all: [Transaction]) -> [Transaction] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let filtered = all.filter { transaction in
            (accountFilter.isEmpty || transaction.sourceAccountID == accountFilter)
                && (direction == .all || transaction.isMoneyOut == (direction == .out))
                && (query.isEmpty || Self.matches(transaction, query))
        }
        // `all` is oldest first; the others keep date order among equals.
        return switch sort {
        case .oldest: filtered
        case .newest: filtered.reversed()
        case .largest: filtered.sorted { abs($0.amountCents) > abs($1.amountCents) }
        case .smallest: filtered.sorted { abs($0.amountCents) < abs($1.amountCents) }
        case .description: filtered.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }
    }

    /// Description (yours or the bank's), account, date, or amount ("45.20").
    private static func matches(_ transaction: Transaction, _ query: String) -> Bool {
        transaction.title.localizedCaseInsensitiveContains(query)
            || transaction.rawDescription.localizedCaseInsensitiveContains(query)
            || (transaction.sourceAccountName ?? "").localizedCaseInsensitiveContains(query)
            || transaction.date.contains(query)
            || Money.plain(abs(transaction.amountCents)).contains(query)
    }

    private func sortAndFilter(accounts: [Account]) -> some View {
        Menu {
            Picker("Sort", selection: $sort) {
                ForEach(Sort.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Show", selection: $direction) {
                ForEach(Direction.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.inline)
            Picker("Account", selection: $accountFilter) {
                Text("All accounts").tag("")
                ForEach(accounts) { Text($0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            if isFiltered {
                Divider()
                Button("Show All", action: showAll)
            }
        } label: {
            Label("Sort & Filter", systemImage: isFiltered ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help("\(sort.rawValue)\(isFiltered ? " · filtered" : "")")
    }

    // MARK: List

    private func list(_ pending: [Transaction], of total: Int) -> some View {
        List(pending, selection: $selection) { transaction in
            InboxRow(transaction: transaction)
                .equatable()
                .contextMenu { rowMenu(transaction) }
        }
        .focused($focus, equals: .list)
        .onKeyPress(phases: .down) { press in handleKey(press, pending: pending) }
        .onPasteCommand(of: ReceiptLoader.types) { providers in
            if let selectedID { ReceiptLoader.load(providers, into: selectedID, ledger: ledger) }
        }
        .safeAreaInset(edge: .bottom) {
            let forAI = aiTargets(pending)
            HStack {
                Text(pending.count == total ? "\(total) to categorise" : "\(pending.count) of \(total) to categorise")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if !forAI.isEmpty {
                    Button { categoriseWithAI(pending) } label: {
                        Label("Categorise \(forAI.count) with AI", systemImage: "sparkles")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .controlSize(.small)
                    .help("⇧⌘A")
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)
        }
    }

    // MARK: Several selected

    /// What the AI gets: the selected rows if several, otherwise everything the search and filters show.
    /// Only ones it can take (from a bank account, no lines yet).
    private func aiTargets(_ pending: [Transaction]) -> [Transaction] {
        let eligible = { (transaction: Transaction) in transaction.sourceAccountID != nil && transaction.entryCount == 0 }
        if selection.count > 1 { return pending.filter { selection.contains($0.id) && eligible($0) } }
        return pending.filter(eligible)
    }

    private func categoriseWithAI(_ pending: [Transaction]) {
        // Unnarrowed and nothing chosen: open the sheet empty and pick there, rather than ticking 6,000.
        app.aiPreselection = selection.count > 1 || isNarrowed ? Set(aiTargets(pending).map(\.id)) : []
        app.categorisingWithAI = true
    }

    private func categoriseSelection(_ transactions: [Transaction], as accountID: String) {
        ledger.perform {
            for transaction in transactions where transaction.sourceAccountID != accountID {
                try ledger.categorise(transaction, as: accountID, undoManager: undoManager)
            }
            undoManager?.setActionName("Categorise \(transactions.count)")
        }
        focus = .list
    }

    private func selectionPanel(_ several: [Transaction], pending: [Transaction]) -> some View {
        let forAI = aiTargets(pending)
        let total = several.reduce(0) { $0 + $1.amountCents }
        return VStack(spacing: 18) {
            Image(systemName: "checklist").font(.system(size: 40)).foregroundStyle(.secondary)
            VStack(spacing: 4) {
                Text("\(several.count) selected").font(.title2.bold())
                HStack(spacing: 4) {
                    Text("Total")
                    AmountText(cents: total)
                }
                .foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                Button { categoriseWithAI(pending) } label: {
                    Label("Categorise \(forAI.count) with AI", systemImage: "sparkles").frame(minWidth: 220)
                }
                .buttonStyle(.borderedProminent)
                .tint(.purple)
                .controlSize(.large)
                .disabled(forAI.isEmpty)
                Button { pickingForSelection = true } label: {
                    Label("Categorise all as…", systemImage: "tag").frame(minWidth: 220)
                }
                .controlSize(.large)
                Button("Clear Selection") { selection.removeAll() }
                    .buttonStyle(.link)
            }
            Text("⌘-click or ⇧-click to select more · ⌘A selects everything shown")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(24)
    }

    private func handleKey(_ press: KeyPress, pending: [Transaction]) -> KeyPress.Result {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
        guard let current = pending.first(where: { $0.id == selectedID }) else { return .ignored }
        let index = pending.firstIndex(of: current) ?? 0

        switch press.key {
        case .return:
            editing = .existing(current.id)
            return .handled
        case .delete, .deleteForward:
            deleting = current
            return .handled
        default:
            break
        }

        switch press.characters.lowercased() {
        case "j": selectedID = pending[safe: index + 1]?.id ?? current.id
        case "k": selectedID = pending[safe: index - 1]?.id ?? current.id
        case "e": editing = .existing(current.id)
        case "/", " ": picking = current
        case "r": focus = .rename
        case "x": deleting = current
        case "u": undoManager?.undo()
        case "?": app.showingHelp = true
        case let key:
            guard let shortcut = ledger.shortcuts().first(where: { $0.key == key }) else { return .ignored }
            ledger.perform { try ledger.apply(shortcut, to: current, undoManager: undoManager) }
        }
        return .handled
    }

    @ViewBuilder
    private func rowMenu(_ transaction: Transaction) -> some View {
        let sections = CategoryButtons.sections(for: transaction, accounts: ledger.accounts())
        Menu(transaction.isMoneyOut ? "Went to" : "Came from") {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.accounts) { account in
                        Button(account.name) { claim(transaction, as: account.id) }
                    }
                }
            }
            Divider()
            Button("Search…") { picking = transaction }
        }
        Button("Edit…") { editing = .existing(transaction.id) }
        Divider()
        Button("Delete…", role: .destructive) { deleting = transaction }
    }

    private func claim(_ transaction: Transaction, as accountID: String) {
        ledger.perform { try ledger.categorise(transaction, as: accountID, undoManager: undoManager) }
        focus = .list
    }

    // MARK: Detail

    private func detail(_ transaction: Transaction, accounts: [Account], shortcuts: [Shortcut]) -> some View {
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let entries = ledger.entries(for: transaction.id)
        let source = transaction.sourceAccountID.flatMap { byID[$0] }

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(Day.display(transaction.date)).foregroundStyle(.secondary)
                    TextField("Your description (R)", text: $renameText)
                        .textFieldStyle(.plain)
                        .font(.title2.weight(.semibold))
                        .focused($focus, equals: .rename)
                        .onSubmit {
                            ledger.perform { try ledger.setDescription(renameText, for: transaction.id) }
                            focus = .list
                        }
                        .onExitCommand {
                            renameText = transaction.description ?? ""
                            focus = .list
                        }
                    Text(transaction.rawDescription).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }

                VStack(alignment: .leading, spacing: 10) {
                    AmountText(cents: transaction.amountCents).font(.system(size: 34, weight: .semibold))
                    FlowView(transaction: transaction) { picking = transaction }
                    if source == nil {
                        Label("No bank account set — press E to choose one", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }

                if entries.count > 2 {
                    GroupBox("Split") {
                        VStack(spacing: 6) {
                            ForEach(entries) { EntryLine(entry: $0, account: byID[$0.accountID]) }
                        }
                        .padding(4)
                    }
                }

                CategoryButtons(transaction: transaction, accounts: accounts, shortcuts: shortcuts,
                                onChoose: { claim(transaction, as: $0) }, onMore: { picking = transaction })

                NotesAndTax(transaction: transaction) { focus = .list }
                    .id(transaction.id)
                ReceiptsStrip(transactionID: transaction.id)

                GroupBox {
                    VStack(alignment: .leading, spacing: 8) {
                        if shortcuts.isEmpty {
                            Text("No shortcuts yet. Make some in Shortcuts (⌘4) — e.g. G for Groceries — then categorise with one key.")
                                .foregroundStyle(.secondary)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 8) {
                            ForEach(shortcuts) { shortcut in
                                Button {
                                    claim(transaction, as: shortcut.accountID)
                                } label: {
                                    HStack(spacing: 8) {
                                        KeyCap(key: shortcut.key)
                                        Text(shortcut.name).lineLimit(1)
                                    }
                                }
                                .buttonStyle(.plain)
                                .help("Click or press \(shortcut.key.uppercased())")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(4)
                } label: {
                    Text("Shortcuts")
                }

                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                    hint("/", "say where it went (or came from) by typing")
                    hint("E", "open the editor — split across categories")
                    hint("R", "rename")
                    hint("J K", "next / previous")
                    hint("U", "undo")
                    hint("X", "delete")
                    hint("⌘V", "paste a receipt")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .padding(24)
        }
    }

    private func hint(_ key: String, _ text: String) -> some View {
        GridRow {
            HStack(spacing: 3) { ForEach(key.split(separator: " ").map(String.init), id: \.self) { KeyCap(key: $0) } }
            Text(text)
        }
    }
}

/// One inbox line. Equatable so a redraw (moving the selection) skips rows that haven't changed.
private struct InboxRow: View, Equatable {
    let transaction: Transaction

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.title).lineLimit(1)
                Text([Day.display(transaction.date), transaction.sourceAccountName].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            AmountText(cents: transaction.amountCents)
        }
        .padding(.vertical, 2)
    }
}
