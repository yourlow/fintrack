import SwiftUI

struct TransactionsView: View {
    @Environment(Ledger.self) private var ledger
    @Environment(\.undoManager) private var undoManager
    @Environment(AppState.self) private var app

    @State private var filter: Ledger.Filter = .all
    @State private var search = ""
    @State private var selection = Set<String>()
    @State private var editing: EditorTarget?
    @State private var confirmingDelete = false

    var body: some View {
        let transactions = ledger.transactions(filter, search: search)

        Table(transactions, selection: $selection) {
            TableColumn("Date") { Text(Day.display($0.date)).monospacedDigit() }
                .width(min: 90, ideal: 110, max: 130)
            TableColumn("Description") { transaction in
                VStack(alignment: .leading, spacing: 1) {
                    Text(transaction.title)
                    if transaction.description?.isEmpty == false {
                        Text(transaction.rawDescription).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            TableColumn("Amount") { AmountText(cents: $0.amountCents) }
                .width(min: 90, ideal: 110, max: 140)
                .alignment(.trailing)
            TableColumn("From") { transaction in
                Text(transaction.from ?? "?").foregroundStyle(transaction.from == nil ? .orange : .primary)
            }
            .width(min: 100, ideal: 150)
            TableColumn("To") { transaction in
                Text(transaction.to ?? "?").foregroundStyle(transaction.to == nil ? .orange : .primary)
            }
            .width(min: 100, ideal: 150)
            TableColumn("") { transaction in
                HStack(spacing: 4) {
                    if transaction.deductionCode != nil {
                        Text(transaction.deductionCode!).font(.caption2.weight(.semibold))
                            .padding(.horizontal, 4).background(.green.opacity(0.2), in: Capsule())
                            .help("Tax deductible")
                    }
                    if transaction.attachmentCount > 0 {
                        Image(systemName: "paperclip").help("\(transaction.attachmentCount) receipt\(transaction.attachmentCount == 1 ? "" : "s")")
                    } else if transaction.deductionCode != nil {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("No receipt yet")
                    }
                    if transaction.notes != nil { Image(systemName: "note.text").help(transaction.notes ?? "") }
                    if let partner = transaction.transferPartnerAccount {
                        Image(systemName: "arrow.left.arrow.right").foregroundStyle(.teal)
                            .help("Transfer \(transaction.isMoneyOut ? "to" : "from") \(partner), recorded once")
                    }
                    if let ai = transaction.ai {
                        Image(systemName: "sparkles").foregroundStyle(.purple).help(ai.summary)
                    }
                    Image(systemName: transaction.isBalanced ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(transaction.isBalanced ? .green : .secondary)
                        .help(transaction.isBalanced ? "Categorised" : "Not categorised yet")
                }
            }
            .width(min: 40, ideal: 90)
        }
        .contextMenu(forSelectionType: String.self) { ids in
            Button("Edit…") { if let id = ids.first { editing = .existing(id) } }
                .disabled(ids.count != 1)
            let forAI = ids.filter { id in transactions.contains { $0.id == id && !$0.isBalanced && $0.entryCount == 0 && $0.sourceAccountID != nil } }
            if !forAI.isEmpty {
                Button("Categorise \(forAI.count == 1 ? "" : "\(forAI.count) ")with AI…") { categoriseWithAI(forAI) }
            }
            if ids.count == 1, let transaction = transactions.first(where: { $0.id == ids.first }), transaction.isTransfer {
                Button("Unmatch Transfer") { ledger.perform { try ledger.unmatchTransfer(transaction.id) } }
            }
            Button("Delete", role: .destructive) {
                selection = ids
                confirmingDelete = true
            }
        } primaryAction: { ids in
            if let id = ids.first { editing = .existing(id) }
        }
        .onDeleteCommand { if !selection.isEmpty { confirmingDelete = true } }
        .searchable(text: $search, placement: .toolbar, prompt: "Search descriptions, notes or dates")
        .toolbar {
            Picker("Show", selection: $filter) {
                ForEach(Ledger.Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.menu)
            if selection.count > 1 {
                Button("Categorise with AI", systemImage: "sparkles") { categoriseWithAI(selection) }
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.purple)
                    .help("Send the selected transactions to Gemini")
            }
            Button("New Transaction", systemImage: "plus") { editing = .new }
                .keyboardShortcut("n", modifiers: .command)
        }
        .safeAreaInset(edge: .bottom) {
            let total = transactions.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.amountCents }
            HStack {
                Text("\(transactions.count) transactions")
                Spacer()
                if selection.count > 1 {
                    Text("\(selection.count) selected · ")
                    AmountText(cents: total)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
        }
        .sheet(item: $editing) { TransactionEditor(target: $0) }
        .confirmationDialog("Delete \(selection.count) transaction\(selection.count == 1 ? "" : "s")?",
                            isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                ledger.perform { try ledger.deleteTransactions(selection, undoManager: undoManager) }
                selection.removeAll()
            }
        } message: {
            Text("You can undo this with ⌘Z.")
        }
    }

    /// Opens the AI sheet with these ticked; ones already categorised are left out there.
    private func categoriseWithAI(_ ids: Set<String>) {
        app.aiPreselection = ids
        app.categorisingWithAI = true
    }
}
