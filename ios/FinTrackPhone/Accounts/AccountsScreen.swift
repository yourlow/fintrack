import Charts
import SwiftUI

/// Accounts by type with their balances; each opens its own statement.
struct AccountsScreen: View {
    @Environment(Ledger.self) private var ledger
    @Environment(CloudSync.self) private var sync
    @State private var editing: AccountEditTarget?

    var body: some View {
        let accounts = ledger.accounts()
        let balances = ledger.balances()

        NavigationStack {
            List {
                ForEach(AccountType.allCases) { type in
                    let ofType = accounts.filter { $0.type == type }
                    if !ofType.isEmpty {
                        Section {
                            ForEach(ofType) { account in
                                NavigationLink(value: account) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(account.name)
                                            if let group = account.groupName {
                                                Text(group).font(.caption).foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer()
                                        Text(Money.format(balances[account.id] ?? 0)).monospacedDigit().foregroundStyle(.secondary)
                                    }
                                }
                                .swipeActions {
                                    Button("Delete", systemImage: "trash", role: .destructive) {
                                        ledger.perform {
                                            try ledger.deleteAccount(account.id)
                                            try ledger.pruneGroups()
                                        }
                                    }
                                    Button("Edit", systemImage: "pencil") { editing = .existing(account) }
                                }
                            }
                        } header: {
                            Label(type.name, systemImage: type.symbol)
                        }
                    }
                }
            }
            .overlay {
                if accounts.isEmpty {
                    ContentUnavailableView("No accounts yet", systemImage: "building.columns",
                                           description: Text("They arrive from your Mac through iCloud, or add one here."))
                }
            }
            .navigationTitle("Accounts")
            .navigationDestination(for: Account.self) { AccountRegister(account: $0) }
            .navigationDestination(for: String.self) { TransactionDetail(transactionID: $0) }
            .refreshable { await sync.syncNow() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SyncToolbarBadge() }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New Account", systemImage: "plus") { editing = .new }
                }
            }
            .sheet(item: $editing) { AccountEditSheet(target: $0) }
        }
    }
}

enum AccountEditTarget: Identifiable {
    case new
    case existing(Account)
    var id: String {
        if case .existing(let account) = self { account.id } else { "new" }
    }
}

struct AccountEditSheet: View {
    let target: AccountEditTarget
    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var type: AccountType = .expense
    @State private var group = ""

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $name)
                Picker("Type", selection: $type) {
                    ForEach(AccountType.allCases) { Text($0.name).tag($0) }
                }
                Section {
                    TextField("Group (optional)", text: $group)
                } footer: {
                    Text(type.examples)
                }
            }
            .navigationTitle({ if case .new = target { "New Account" } else { "Edit Account" } }())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                if case .existing(let account) = target {
                    name = account.name
                    type = account.type
                    group = account.groupName ?? ""
                }
            }
        }
    }

    private func save() {
        ledger.perform {
            let trimmed = group.trimmingCharacters(in: .whitespaces)
            let groupID = trimmed.isEmpty ? nil : try ledger.group(named: trimmed)
            var id: String?
            if case .existing(let account) = target { id = account.id }
            try ledger.saveAccount(id: id, name: name, type: type, groupID: groupID)
            try ledger.pruneGroups()
            dismiss()
        }
    }
}

/// One account's statement, newest first, with a running balance and its last year by month.
struct AccountRegister: View {
    let account: Account
    @Environment(Ledger.self) private var ledger

    var body: some View {
        let lines = ledger.register(for: account)
        let since = Day.string(Calendar.current.date(byAdding: .month, value: -11, to: Date()) ?? Date())

        List {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(Money.format(ledger.balances()[account.id] ?? 0))
                        .font(.largeTitle.weight(.semibold)).monospacedDigit()
                    if account.type.canBeSource {
                        let months = ledger.monthEndBalances(for: account, since: String(since.prefix(7)) + "-01")
                        Chart(months) { month in
                            LineMark(x: .value("Month", Day.month(month.month)), y: .value("Balance", Double(month.cents) / 100))
                            AreaMark(x: .value("Month", Day.month(month.month)), y: .value("Balance", Double(month.cents) / 100))
                                .foregroundStyle(.tint.opacity(0.15))
                        }
                        .chartXAxis { AxisMarks(values: .stride(by: 3)) }
                        .frame(height: 140)
                    }
                }
                .padding(.vertical, 4)
            }
            Section {
                ForEach(lines) { line in
                    NavigationLink(value: line.transactionID) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(line.description).lineLimit(1)
                                Text([Day.display(line.date), line.counterpart].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(Money.format(line.cents)).monospacedDigit()
                                    .foregroundStyle(line.cents < 0 ? Color.red : Color.green)
                                Text(Money.format(line.balance)).font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(account.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}
