import SwiftUI

/// A signed bank amount: red for money out, green for money in.
struct AmountText: View {
    let cents: Int

    var body: some View {
        Text(Money.format(cents))
            .monospacedDigit()
            .foregroundStyle(cents < 0 ? Color.red : Color.green)
    }
}

/// One transaction in a list: what, when, which account, how much.
struct TransactionRow: View {
    let transaction: Transaction
    var showsCategory = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(transaction.title).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                AmountText(cents: transaction.amountCents)
                if transaction.isCategorisedByAI {
                    Image(systemName: "sparkles").font(.caption2).foregroundStyle(.purple)
                }
            }
        }
    }

    private var subtitle: String {
        var parts = [Day.display(transaction.date)]
        if showsCategory {
            let other = transaction.isMoneyOut ? transaction.to : transaction.from
            parts.append(transaction.isBalanced ? (other ?? "") : "To categorise")
        } else if let account = transaction.sourceAccountName {
            parts.append(account)
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// `Everyday → Groceries`, with the side still to choose shown as a question.
struct FlowSummary: View {
    let transaction: Transaction

    var body: some View {
        HStack(spacing: 8) {
            side(transaction.from, prompt: "Where from?")
            Image(systemName: "arrow.right").foregroundStyle(.secondary)
            side(transaction.to, prompt: "Where to?")
        }
        .font(.subheadline)
    }

    private func side(_ name: String?, prompt: String) -> some View {
        Text(name ?? prompt)
            .italic(name == nil)
            .foregroundStyle(name == nil ? .secondary : .primary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(name == nil ? Color.orange.opacity(0.15) : Color.secondary.opacity(0.12), in: Capsule())
    }
}

/// The categories worth offering for a transaction: money out lists spending first, money in lists
/// income first, then your own bank and card accounts (transfers), then the other kind (refunds).
enum CategorySections {
    struct Section: Identifiable {
        var title: String
        var accounts: [Account]
        var id: String { title }
    }

    static func sections(for transaction: Transaction, accounts: [Account]) -> [Section] {
        let others = accounts.filter { $0.id != transaction.sourceAccountID && $0.type != .equity }
        let primary: AccountType = transaction.isMoneyOut ? .expense : .revenue
        let secondary: AccountType = transaction.isMoneyOut ? .revenue : .expense
        return [
            Section(title: transaction.isMoneyOut ? "Spending" : "Income", accounts: others.filter { $0.type == primary }),
            Section(title: transaction.isMoneyOut ? "Transfer to" : "Transfer from", accounts: others.filter(\.type.canBeSource)),
            Section(title: transaction.isMoneyOut ? "Income (refund given)" : "Refund of", accounts: others.filter { $0.type == secondary }),
        ].filter { !$0.accounts.isEmpty }
    }
}

/// Search-as-you-type account chooser; when nothing matches exactly, offers to create the account.
struct CategoryPicker: View {
    let title: String
    let accounts: [Account]
    let newAccountType: AccountType
    let onPick: (String) -> Void

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let matches = trimmed.isEmpty ? accounts : accounts.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
        let exists = accounts.contains { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }

        NavigationStack {
            List {
                if !trimmed.isEmpty, !exists {
                    Button {
                        var id: String?
                        ledger.perform { id = try ledger.saveAccount(id: nil, name: trimmed, type: newAccountType).id }
                        if let id { choose(id) }
                    } label: {
                        Label("Create “\(trimmed)” as \(newAccountType.name)", systemImage: "plus.circle.fill")
                    }
                }
                ForEach(AccountType.allCases) { type in
                    let ofType = matches.filter { $0.type == type }
                    if !ofType.isEmpty {
                        Section(type.name) {
                            ForEach(ofType) { account in
                                Button { choose(account.id) } label: {
                                    Label(account.name, systemImage: account.type.symbol)
                                }
                                .tint(.primary)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or create")
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func choose(_ id: String) {
        dismiss()
        onPick(id)
    }
}

/// Shows the sync icon in a toolbar only when something needs attention or is moving.
struct SyncToolbarBadge: View {
    @Environment(CloudSync.self) private var sync

    var body: some View {
        if sync.problem != nil || sync.status == .syncing {
            SyncStatusView().labelStyle(.iconOnly)
        }
    }
}
