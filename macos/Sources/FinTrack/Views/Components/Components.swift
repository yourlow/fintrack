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

/// "Dr" / "Cr" in its colour, so the sides are never confused.
struct SideBadge: View {
    let side: Side
    var long = false

    var body: some View {
        Text(long ? side.name : side.short)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(side.color.opacity(0.18), in: Capsule())
            .foregroundStyle(side.color)
    }
}

struct KeyCap: View {
    let key: String

    var body: some View {
        Text(key.uppercased())
            .font(.caption.monospaced().weight(.semibold))
            .frame(minWidth: 18)
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(.tertiary))
    }
}

/// One entry line with what it does in plain words: "Groceries ↑ increases".
struct EntryLine: View {
    let entry: Entry
    let account: Account?

    var body: some View {
        HStack(spacing: 8) {
            SideBadge(side: entry.side)
            Text(account?.name ?? "Unknown account")
            Spacer()
            Text(Money.format(entry.amountCents)).monospacedDigit()
            if let account {
                let increases = account.effect(of: entry.side) == "increases"
                Label(account.effect(of: entry.side), systemImage: increases ? "arrow.up" : "arrow.down")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(width: 90, alignment: .leading)
            }
        }
    }
}

/// Type-to-filter account chooser. ↑↓ move, Return picks, Esc cancels.
/// When nothing matches exactly, the last row offers to create the account.
struct AccountPicker: View {
    let title: String
    let accounts: [Account]
    let newAccountType: AccountType
    let onPick: (String) -> Void
    let onCreate: (String) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private enum Choice: Hashable {
        case account(Account)
        case create(String)
    }

    private var choices: [Choice] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let matches = trimmed.isEmpty ? accounts : accounts
            .filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
            .sorted { lhs, rhs in
                let l = lhs.name.lowercased().hasPrefix(trimmed.lowercased())
                let r = rhs.name.lowercased().hasPrefix(trimmed.lowercased())
                return l != r ? l : lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        var choices = matches.map(Choice.account)
        if !trimmed.isEmpty, !accounts.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            choices.append(.create(trimmed))
        }
        return choices
    }

    var body: some View {
        let choices = choices
        VStack(spacing: 0) {
            TextField(title, text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(14)
                .focused($focused)
                .onChange(of: query) { highlighted = 0 }
                .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(choices.count - 1, 0)); return .handled }
                .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
                .onSubmit { choose(choices[safe: highlighted]) }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(choices.enumerated()), id: \.element) { index, choice in
                            row(choice)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(index == highlighted ? Color.accentColor.opacity(0.25) : .clear,
                                            in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                                .onTapGesture { choose(choice) }
                                .id(index)
                        }
                        if choices.isEmpty {
                            Text("No accounts yet — type a name to create one.")
                                .foregroundStyle(.secondary)
                                .padding()
                        }
                    }
                    .padding(6)
                }
                .onChange(of: highlighted) { proxy.scrollTo(highlighted) }
            }
        }
        .frame(width: 460, height: 380)
        .onAppear { focused = true }
        .onExitCommand { dismiss() }
    }

    @ViewBuilder
    private func row(_ choice: Choice) -> some View {
        switch choice {
        case .account(let account):
            HStack {
                Image(systemName: account.type.symbol).frame(width: 20).foregroundStyle(.secondary)
                Text(account.name)
                Spacer()
                Text(account.type.name).font(.caption).foregroundStyle(.secondary)
            }
        case .create(let name):
            Label("Create “\(name)” as \(newAccountType.name)", systemImage: "plus.circle")
        }
    }

    private func choose(_ choice: Choice?) {
        switch choice {
        case .account(let account)?:
            dismiss()
            onPick(account.id)
        case .create(let name)?:
            if let id = onCreate(name) {
                dismiss()
                onPick(id)
            }
        case nil:
            break
        }
    }
}
