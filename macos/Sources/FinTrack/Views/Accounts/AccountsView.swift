import SwiftUI

struct AccountsView: View {
    @Environment(Ledger.self) private var ledger

    @State private var selection: String?
    @State private var editing: AccountTarget?
    @State private var deleting: Account?

    enum AccountTarget: Identifiable {
        case new
        case existing(Account)
        var id: String { if case .existing(let account) = self { account.id } else { "new" } }
    }

    var body: some View {
        let accounts = ledger.accounts()
        let balances = ledger.balances()

        Table(accounts, selection: $selection) {
            TableColumn("Name") { account in
                Label(account.name, systemImage: account.type.symbol)
            }
            TableColumn("Group") { Text($0.groupName ?? "—").foregroundStyle($0.groupName == nil ? .tertiary : .primary) }
                .width(min: 80, ideal: 110, max: 150)
            TableColumn("Type") { Text($0.type.name) }
                .width(min: 70, ideal: 90, max: 110)
            TableColumn("Balance") { account in
                Text(Money.format(balances[account.id] ?? 0)).monospacedDigit()
            }
            .width(min: 100, ideal: 120, max: 150)
            .alignment(.trailing)
            TableColumn("Interest") { account in
                let current = ledger.interestTerms(for: account.id).first { $0.startsOn <= Day.today && Day.today <= $0.endsOn }
                if let current {
                    Text("\(current.rateText) until \(Day.display(current.endsOn))").font(.caption)
                }
            }
            .width(min: 80, ideal: 150)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let account = accounts.first(where: { $0.id == ids.first }) {
                Button("Edit…") { editing = .existing(account) }
                Button("Delete", role: .destructive) { deleting = account }
            }
        } primaryAction: { ids in
            if let account = accounts.first(where: { $0.id == ids.first }) { editing = .existing(account) }
        }
        .onDeleteCommand { deleting = accounts.first { $0.id == selection } }
        .overlay {
            if accounts.isEmpty {
                ContentUnavailableView {
                    Label("No accounts", systemImage: "building.columns")
                } description: {
                    Text("Start with your bank accounts (Asset) and a few spending categories (Expense).")
                } actions: {
                    Button("New Account") { editing = .new }
                }
            }
        }
        .toolbar {
            Button("New Account", systemImage: "plus") { editing = .new }
                .keyboardShortcut("n", modifiers: .command)
        }
        .sheet(item: $editing) { target in
            switch target {
            case .new: AccountEditor(account: nil)
            case .existing(let account): AccountEditor(account: account)
            }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
            Button("Delete", role: .destructive) {
                if let deleting { ledger.perform { try ledger.deleteAccount(deleting.id); try ledger.pruneGroups() } }
            }
        }
    }
}

struct AccountEditor: View {
    let account: Account?

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var type: AccountType = .expense
    @State private var groupName = ""
    @State private var openingText = ""
    @State private var openingDate = Date()
    @State private var terms: [TermRow] = []

    struct TermRow: Identifiable {
        var id = UUID()
        var rateText = ""
        var starts = Date()
        var ends = Calendar.current.date(byAdding: .month, value: 4, to: Date())!

        var term: InterestTerm? {
            Rate.millipercent(from: rateText).map {
                InterestTerm(rateMillipercent: $0, startsOn: Day.string(starts), endsOn: Day.string(ends))
            }
        }
    }

    var body: some View {
        let groups = ledger.groups()

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(account == nil ? "New Account" : "Edit Account").font(.title2.bold())
                TextField("Name", text: $name, prompt: Text(type.canBeSource ? "Suncorp Everyday" : "Groceries"))
                    .font(.title3)
                    .textFieldStyle(.roundedBorder)

                Picker("Type", selection: $type) {
                    ForEach(AccountType.allCases) { type in
                        VStack(alignment: .leading) {
                            Text(type.name)
                            Text(type.examples).font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(type)
                    }
                }
                .pickerStyle(.radioGroup)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        TextField("Group", text: $groupName, prompt: Text(type.canBeSource ? "Spending, Savings…" : "Food, Bills…"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 220)
                        if !groups.isEmpty {
                            Menu("Choose") {
                                ForEach(groups) { group in Button(group.name) { groupName = group.name } }
                                Divider()
                                Button("No group") { groupName = "" }
                            }
                            .fixedSize()
                        }
                    }
                    Text("The overview report adds up accounts in the same group — e.g. every bank's everyday account as “Spending”.")
                        .font(.caption).foregroundStyle(.secondary)
                }

                if type.canBeSource {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Opening balance").font(.headline)
                        HStack {
                            TextField("0.00", text: $openingText)
                                .textFieldStyle(.roundedBorder)
                                .monospacedDigit()
                                .frame(width: 140)
                            DatePicker("on", selection: $openingDate, displayedComponents: .date)
                                .fixedSize()
                        }
                        Text(type == .liability ? "What you owed on that date." : "What was in the account the day before your first imported transaction.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if type == .asset {
                    Divider()
                    interestSection
                }

                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Save", action: save)
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding(24)
        }
        .frame(width: 560, height: type == .asset ? 720 : 560)
        .onAppear(perform: load)
    }

    private var interestSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Interest").font(.headline)
            Text("Add each rate with the dates it applies — e.g. a 5.50% bonus rate until a date, then the base rate.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach($terms) { $row in
                HStack {
                    TextField("5.00", text: $row.rateText)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 70)
                    Text("% p.a. from")
                    DatePicker("", selection: $row.starts, displayedComponents: .date).labelsHidden().fixedSize()
                    Text("to")
                    DatePicker("", selection: $row.ends, displayedComponents: .date).labelsHidden().fixedSize()
                    Button("Remove", systemImage: "minus.circle") { terms.removeAll { $0.id == row.id } }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                }
            }
            Button("Add Rate Period", systemImage: "plus") {
                let start = terms.last.map { Calendar.current.date(byAdding: .day, value: 1, to: $0.ends)! } ?? Date()
                terms.append(TermRow(starts: start, ends: Calendar.current.date(byAdding: .month, value: 4, to: start)!))
            }
            .keyboardShortcut("l", modifiers: .command)

            let valid = terms.compactMap(\.term)
            if !valid.isEmpty {
                let balance = account.flatMap { ledger.balances()[$0.id] } ?? Money.cents(from: openingText) ?? 0
                let projection = InterestCalculator.project(balanceCents: balance, terms: valid, from: Day.today)
                Label("On \(Money.format(balance)), about \(Money.format(projection.totalCents)) by \(Day.display(projection.endDate)) — \(Money.format(projection.endBalance)) in total",
                      systemImage: "chart.line.uptrend.xyaxis")
                    .foregroundStyle(.green)
                    .padding(.top, 4)
            }
        }
    }

    private func load() {
        name = account?.name ?? ""
        type = account?.type ?? .expense
        groupName = account?.groupName ?? ""
        guard let account else { return }
        if let opening = ledger.openingBalance(for: account.id) {
            openingText = Money.plain(account.type == .liability ? abs(opening.cents) : opening.cents)
            openingDate = Day.date(opening.date) ?? Date()
        }
        terms = ledger.interestTerms(for: account.id).map {
            TermRow(rateText: Rate.format($0.rateMillipercent).replacingOccurrences(of: "%", with: ""),
                    starts: Day.date($0.startsOn) ?? Date(), ends: Day.date($0.endsOn) ?? Date())
        }
    }

    private func save() {
        if let bad = terms.first(where: { $0.term == nil }) {
            ledger.errorMessage = "“\(bad.rateText)” isn't a rate. Use a number like 5.25."
            return
        }
        let opening = openingText.trimmingCharacters(in: .whitespaces).isEmpty ? 0 : Money.cents(from: openingText)
        guard let opening else {
            ledger.errorMessage = "The opening balance “\(openingText)” isn't a number."
            return
        }
        ledger.perform {
            let groupID = groupName.trimmingCharacters(in: .whitespaces).isEmpty ? nil : try ledger.group(named: groupName)
            let saved = try ledger.saveAccount(id: account?.id, name: name, type: type, groupID: groupID)
            if type.canBeSource { try ledger.setOpeningBalance(for: saved, cents: opening, date: Day.string(openingDate)) }
            try ledger.setInterestTerms(type == .asset ? terms.compactMap(\.term) : [], for: saved.id)
            try ledger.pruneGroups()
            dismiss()
        }
    }
}
