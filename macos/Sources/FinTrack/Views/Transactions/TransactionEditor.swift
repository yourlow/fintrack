import SwiftUI

enum EditorTarget: Identifiable, Hashable {
    case new
    case existing(String)

    var id: String {
        switch self {
        case .new: "new"
        case .existing(let id): id
        }
    }
}

/// Edits one transaction. With a bank account, the bank side is locked and you only claim the other
/// side — one category, or a split across several. Without one (or under Advanced), lines are free-form.
/// ⌘L adds a line, ⌘Return saves, Esc cancels.
struct TransactionEditor: View {
    let target: EditorTarget

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss

    @State private var date = Date()
    @State private var rawDescription = ""
    @State private var description = ""
    @State private var amountText = ""
    @State private var sourceAccountID: String?
    @State private var isImported = false
    @State private var notes = ""
    @State private var deductionCode: String?
    @State private var ai: AICategorisation?
    @State private var transferIn: String?
    @State private var claims: [Line] = []
    @State private var lines: [Line] = []
    @State private var advanced = false
    @State private var loaded = false
    @FocusState private var focusedLine: Line.ID?

    struct Line: Identifiable {
        var id = UUID()
        var accountID: String?
        var side: Side = .debit
        var amountText = ""

        var cents: Int? { Money.cents(from: amountText) }
    }

    private var amountCents: Int? { Money.cents(from: amountText) }
    private var isMoneyOut: Bool { (amountCents ?? 0) < 0 }
    private var simple: Bool { sourceAccountID != nil && !advanced }

    var body: some View {
        let accounts = ledger.accounts()
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(target == .new ? "New Transaction" : "Edit Transaction").font(.title2.bold())

                bankFacts(accounts: accounts, byID: byID)

                TextField("Your description", text: $description, prompt: Text(rawDescription.isEmpty ? "Optional" : rawDescription))
                    .textFieldStyle(.roundedBorder)

                Divider()

                if let transferIn {
                    VStack(alignment: .leading, spacing: 2) {
                        Label("Transfer from \(transferIn), recorded on that side", systemImage: "arrow.left.arrow.right")
                            .foregroundStyle(.teal)
                        Text("Leave the categories empty here, or the transfer counts twice. Unmatch it from the Transactions list if it isn't a transfer.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if let ai {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(ai.summary, systemImage: "sparkles").foregroundStyle(.purple)
                        Text("Change the categories and they become yours.").font(.caption).foregroundStyle(.secondary)
                    }
                }

                if simple {
                    claimSection(accounts: accounts, byID: byID)
                } else {
                    linesSection(accounts: accounts, byID: byID)
                }

                if sourceAccountID != nil {
                    Toggle("Advanced: edit debit and credit lines directly", isOn: $advanced.animation())
                        .toggleStyle(.checkbox)
                        .font(.caption)
                        .onChange(of: advanced) { convert(toAdvanced: advanced) }
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    TextField("Notes", text: $notes, prompt: Text("What it was for, business use %…"), axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.roundedBorder)
                    Picker("Tax", selection: $deductionCode) {
                        Text("Not deductible").tag(String?.none)
                        Divider()
                        ForEach(ledger.deductionTypes()) { Text($0.label).tag(Optional($0.code)) }
                    }
                    .frame(maxWidth: 420)
                    if case .existing(let id) = target {
                        ReceiptsStrip(transactionID: id)
                    } else {
                        Text("Save first, then attach receipts.").font(.caption).foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Save") { save() }
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(24)
        }
        .frame(width: 720, height: 720)
        .onAppear(perform: load)
    }

    // MARK: Bank side

    @ViewBuilder
    private func bankFacts(accounts: [Account], byID: [String: Account]) -> some View {
        if isImported {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    AmountText(cents: amountCents ?? 0).font(.title.weight(.semibold))
                    Text(isMoneyOut ? "out of" : "into").foregroundStyle(.secondary)
                    Text(sourceAccountID.flatMap { byID[$0]?.name } ?? "?").font(.title3)
                    Spacer()
                    Text(Day.display(Day.string(date))).foregroundStyle(.secondary)
                }
                Label(rawDescription, systemImage: "lock.fill")
                    .font(.callout).foregroundStyle(.secondary)
                    .help("Imported from the bank — date, amount, description and account can't be changed")
            }
        } else {
            Form {
                DatePicker("Date", selection: $date, displayedComponents: .date)
                TextField("Bank description", text: $rawDescription)
                TextField("Amount", text: $amountText, prompt: Text("-45.20 for money out, 1200 for money in"))
                    .monospacedDigit()
                Picker("Bank account", selection: $sourceAccountID) {
                    Text("None").tag(String?.none)
                    ForEach(accounts.filter(\.type.canBeSource)) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            .formStyle(.columns)
        }
    }

    // MARK: Claiming

    private func claimSection(accounts: [Account], byID: [String: Account]) -> some View {
        let needed = abs(amountCents ?? 0)
        let claimed = claims.compactMap(\.cents).reduce(0, +)
        let bank = sourceAccountID.flatMap { byID[$0] }

        return VStack(alignment: .leading, spacing: 10) {
            Text(isMoneyOut ? "Where did it go?" : "Where did it come from?").font(.headline)

            HStack(spacing: 10) {
                Image(systemName: "lock.fill").foregroundStyle(.secondary)
                Text(bank?.name ?? "")
                Text(isMoneyOut ? "paid" : "received").foregroundStyle(.secondary)
                Text(Money.format(needed)).monospacedDigit()
                Spacer()
            }
            .padding(10)
            .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))

            ForEach($claims) { $claim in
                HStack(spacing: 10) {
                    Image(systemName: isMoneyOut ? "arrow.turn.down.right" : "arrow.turn.up.right")
                        .foregroundStyle(.secondary)
                    accountPicker($claim.accountID, accounts: accounts.filter { $0.id != sourceAccountID })
                        .frame(width: 280)
                    if claims.count > 1 {
                        TextField("0.00", text: $claim.amountText)
                            .monospacedDigit()
                            .frame(width: 110)
                            .focused($focusedLine, equals: claim.id)
                        Button("Remove", systemImage: "minus.circle") { claims.removeAll { $0.id == claim.id } }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                    }
                    Spacer()
                }
            }

            HStack {
                Button("Split", systemImage: "plus") { addClaim() }
                    .keyboardShortcut("l", modifiers: .command)
                Spacer()
                if claims.count > 1 {
                    let left = needed - claimed
                    Text(left == 0 ? "Fully split" : left > 0 ? "\(Money.format(left)) left to split" : "\(Money.format(-left)) too much")
                        .foregroundStyle(left == 0 ? .green : .orange)
                        .monospacedDigit()
                }
            }
        }
    }

    private func addClaim() {
        let needed = abs(amountCents ?? 0)
        if claims.count == 1 { claims[0].amountText = Money.plain(needed) }
        let left = needed - claims.compactMap(\.cents).reduce(0, +)
        let claim = Line(amountText: left > 0 ? Money.plain(left) : "")
        claims.append(claim)
        focusedLine = claim.id
    }

    // MARK: Free-form lines

    private func linesSection(accounts: [Account], byID: [String: Account]) -> some View {
        let debits = lines.filter { $0.side == .debit }.compactMap(\.cents).reduce(0, +)
        let credits = lines.filter { $0.side == .credit }.compactMap(\.cents).reduce(0, +)
        let needed = abs(amountCents ?? 0)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Lines").font(.headline)
                Text("Credit = where it came from · Debit = where it went")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach($lines) { $line in
                HStack(spacing: 10) {
                    accountPicker($line.accountID, accounts: accounts).frame(width: 220)
                    Picker("Side", selection: $line.side) {
                        ForEach(Side.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 150)
                    TextField("0.00", text: $line.amountText)
                        .monospacedDigit()
                        .frame(width: 100)
                        .focused($focusedLine, equals: line.id)
                    if let account = line.accountID.flatMap({ byID[$0] }) {
                        Text("\(account.name) \(account.effect(of: line.side))")
                            .font(.caption).foregroundStyle(line.side.color)
                    }
                    Spacer()
                    Button("Remove", systemImage: "minus.circle") { lines.removeAll { $0.id == line.id } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            HStack(spacing: 16) {
                Button("Add Line", systemImage: "plus") { addLine(debits: debits, credits: credits) }
                    .keyboardShortcut("l", modifiers: .command)
                Spacer()
                Text("Debits \(Money.format(debits))").foregroundStyle(Side.debit.color)
                Text("Credits \(Money.format(credits))").foregroundStyle(Side.credit.color)
                if !lines.isEmpty, debits == credits, debits == needed {
                    Label("Balanced", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
            }
            .monospacedDigit()
            .font(.callout)
        }
    }

    /// A new line pre-filled with whatever is left to balance.
    private func addLine(debits: Int, credits: Int) {
        let needed = max(abs(amountCents ?? 0), debits, credits)
        let side: Side = debits <= credits ? .debit : .credit // top up the lighter side
        let remaining = needed - (side == .debit ? debits : credits)
        let line = Line(side: side, amountText: remaining > 0 ? Money.plain(remaining) : "")
        lines.append(line)
        focusedLine = line.id
    }

    private func accountPicker(_ selection: Binding<String?>, accounts: [Account]) -> some View {
        Picker("Account", selection: selection) {
            Text("Choose…").tag(String?.none)
            ForEach(AccountType.allCases) { type in
                let ofType = accounts.filter { $0.type == type }
                if !ofType.isEmpty {
                    Section(type.name) {
                        ForEach(ofType) { Text($0.name).tag(Optional($0.id)) }
                    }
                }
            }
        }
        .labelsHidden()
    }

    // MARK: Load and save

    private func load() {
        guard !loaded else { return }
        loaded = true
        guard case .existing(let id) = target, let transaction = ledger.transaction(id) else {
            sourceAccountID = ledger.accounts().first(where: \.type.canBeSource)?.id
            claims = [Line()]
            return
        }
        date = Day.date(transaction.date) ?? Date()
        rawDescription = transaction.rawDescription
        description = transaction.description ?? ""
        amountText = Money.plain(transaction.amountCents)
        sourceAccountID = transaction.sourceAccountID
        isImported = transaction.isImported
        notes = transaction.notes ?? ""
        deductionCode = transaction.deductionCode
        ai = transaction.ai
        transferIn = transaction.isRecordedTransferIn ? transaction.transferPartnerAccount : nil

        let entries = ledger.entries(for: id)
        lines = entries.map { Line(accountID: $0.accountID, side: $0.side, amountText: Money.plain($0.amountCents)) }

        // Simple shape: one bank line on its fixed side, everything else claimed on the other.
        let claimedSide: Side = transaction.isMoneyOut ? .debit : .credit
        let bankLines = entries.filter { $0.accountID == transaction.sourceAccountID && $0.side == claimedSide.opposite }
        let others = entries.filter { !($0.accountID == transaction.sourceAccountID && $0.side == claimedSide.opposite) }
        if entries.isEmpty {
            claims = [Line()]
        } else if bankLines.count == 1, bankLines[0].amountCents == abs(transaction.amountCents),
                  others.allSatisfy({ $0.side == claimedSide }) {
            claims = others.map { Line(accountID: $0.accountID, amountText: Money.plain($0.amountCents)) }
        } else {
            claims = [Line()]
            advanced = transaction.sourceAccountID != nil
        }
    }

    private func claimedEntries() -> [Entry]? {
        guard let source = sourceAccountID, let amount = amountCents else { return nil }
        let claimedSide: Side = amount < 0 ? .debit : .credit
        let filled = claims.filter { $0.accountID != nil }
        guard !filled.isEmpty else { return [] }
        let single = filled.count == 1
        var entries = filled.map {
            Entry(accountID: $0.accountID!, side: claimedSide, amountCents: single ? abs(amount) : ($0.cents ?? 0))
        }
        entries.append(Entry(accountID: source, side: claimedSide.opposite, amountCents: abs(amount)))
        return entries
    }

    private func convert(toAdvanced: Bool) {
        if toAdvanced, let entries = claimedEntries(), !entries.isEmpty {
            lines = entries.map { Line(accountID: $0.accountID, side: $0.side, amountText: Money.plain($0.amountCents)) }
        }
    }

    private func save() {
        guard let amount = amountCents else {
            ledger.errorMessage = "The amount “\(amountText)” isn't a number."
            return
        }
        var entries: [Entry] = []
        if simple {
            if claims.count > 1, let bad = claims.firstIndex(where: { $0.accountID != nil && $0.cents == nil }) {
                ledger.errorMessage = "Split \(bad + 1)'s amount isn't a number."
                return
            }
            entries = claimedEntries() ?? []
        } else {
            for (index, line) in lines.enumerated() {
                if line.accountID == nil, line.amountText.isEmpty { continue }
                guard let accountID = line.accountID else {
                    ledger.errorMessage = "Line \(index + 1) needs an account."
                    return
                }
                guard let cents = line.cents else {
                    ledger.errorMessage = "Line \(index + 1)'s amount isn't a number."
                    return
                }
                entries.append(Entry(accountID: accountID, side: line.side, amountCents: cents))
            }
        }
        let fields = Ledger.TransactionFields(date: Day.string(date),
                                              rawDescription: rawDescription.isEmpty ? description : rawDescription,
                                              description: description, amountCents: amount, sourceAccountID: sourceAccountID,
                                              notes: notes, deductionCode: deductionCode, isImported: isImported)
        ledger.perform {
            switch target {
            case .new: try ledger.saveTransaction(id: nil, fields: fields, entries: entries)
            case .existing(let id): try ledger.saveTransaction(id: id, fields: fields, entries: entries)
            }
            dismiss()
        }
    }
}
