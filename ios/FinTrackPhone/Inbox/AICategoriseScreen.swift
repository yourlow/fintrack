import SwiftUI

/// Gemini suggests a category for each chosen inbox transaction; you tick the ones to keep and fix
/// any that are wrong. Kept suggestions are marked as the AI's; ones you change are saved as yours.
/// Uses this phone's own Gemini key (Settings).
struct AICategoriseScreen: View {
    let transactions: [Transaction]

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager
    @State private var phase: Phase = .ready
    @State private var rows: [Row] = []
    @State private var work: Task<Void, Never>?
    @State private var changing: Row?

    private static let batchSize = 40
    private static let maxPerRun = 200

    private enum Phase: Equatable { case ready, asking, review, failed(String) }

    struct Row: Identifiable {
        let transaction: Transaction
        let suggestedAccountID: String?
        var accountID: String?
        let confidence: Gemini.Confidence?
        let reason: String
        var keep: Bool
        var id: String { transaction.id }
        var edited: Bool { accountID != suggestedAccountID }
    }

    var body: some View {
        let names = Dictionary(uniqueKeysWithValues: ledger.accounts().map { ($0.id, $0.name) })
        let sending = Array(transactions.prefix(Self.maxPerRun))

        NavigationStack {
            Group {
                if Gemini.apiKey == nil {
                    ContentUnavailableView("Add a Gemini API key", systemImage: "key",
                                           description: Text("Add it in Settings on this phone. Keys don't sync between devices."))
                } else {
                    switch phase {
                    case .ready:
                        ContentUnavailableView {
                            Label("Categorise \(sending.count) with AI", systemImage: "sparkles")
                        } description: {
                            Text("Their descriptions, dates and amounts go to Google with your account names. Nothing is saved until you review it.")
                        } actions: {
                            Button("Send to Gemini") { start(sending) }
                                .buttonStyle(.borderedProminent)
                                .tint(.purple)
                        }
                    case .asking:
                        ProgressView("Asking Gemini about \(rows.count) of \(sending.count)…")
                    case .failed(let message):
                        ContentUnavailableView("Gemini didn't answer", systemImage: "exclamationmark.triangle", description: Text(message))
                    case .review:
                        review(names: names)
                    }
                }
            }
            .navigationTitle("Categorise with AI")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if phase == .review {
                    let kept = rows.filter { $0.keep && $0.accountID != nil }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply \(kept.count)") { apply(kept) }.disabled(kept.isEmpty)
                    }
                }
            }
            .sheet(item: $changing) { row in
                CategoryPicker(title: row.transaction.title,
                               accounts: ledger.accounts().filter { $0.id != row.transaction.sourceAccountID },
                               newAccountType: row.transaction.isMoneyOut ? .expense : .revenue) { id in
                    guard let index = rows.firstIndex(where: { $0.id == row.id }) else { return }
                    rows[index].accountID = id
                    rows[index].keep = true
                }
            }
        }
        .onDisappear { work?.cancel() }
    }

    private func review(names: [String: String]) -> some View {
        List($rows) { $row in
            HStack(alignment: .top, spacing: 12) {
                Button { row.keep.toggle() } label: {
                    Image(systemName: row.keep ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(row.keep ? Color.purple : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(row.accountID == nil)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(row.transaction.title).lineLimit(1)
                        Spacer()
                        AmountText(cents: row.transaction.amountCents).font(.callout)
                    }
                    Button { changing = row } label: {
                        Label(row.accountID.flatMap { names[$0] } ?? "No suggestion, tap to choose",
                              systemImage: row.edited ? "pencil" : "sparkles")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.borderless)
                    .tint(row.edited ? .accentColor : .purple)
                    HStack(spacing: 6) {
                        if let confidence = row.confidence, !row.edited {
                            Text(confidence.rawValue.capitalized)
                                .font(.caption2.bold())
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(color(confidence).opacity(0.18), in: Capsule())
                                .foregroundStyle(color(confidence))
                        }
                        Text(row.reason).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    private func color(_ confidence: Gemini.Confidence) -> Color {
        switch confidence {
        case .high: .green
        case .medium: .orange
        case .low: .red
        }
    }

    // MARK: Work

    private func start(_ candidates: [Transaction]) {
        guard let apiKey = Gemini.apiKey, !candidates.isEmpty else { return }
        let accounts = ledger.accounts().filter { $0.name.caseInsensitiveCompare(Ledger.openingBalancesName) != .orderedSame }
        let accountByKey = Dictionary(uniqueKeysWithValues: accounts.enumerated().map { ("A\($0.offset + 1)", $0.element) })
        let keyByAccountID = Dictionary(uniqueKeysWithValues: accountByKey.map { ($0.value.id, $0.key) })
        let modelAccounts = accountByKey.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { Gemini.Account(key: $0.key, name: $0.value.name, type: $0.value.type.name) }
        let names = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let examples = ledger.categorisationExamples().compactMap { example in
            names[example.accountID].map { Gemini.Example(description: example.description, account: $0) }
        }
        let model = Gemini.model

        rows = []
        phase = .asking
        work = Task {
            do {
                for start in stride(from: 0, to: candidates.count, by: Self.batchSize) {
                    let batch = Array(candidates[start..<min(start + Self.batchSize, candidates.count)])
                    let items = batch.enumerated().map { offset, transaction in
                        Gemini.Item(key: "T\(offset + 1)", date: transaction.date,
                                    amount: (transaction.isMoneyOut ? "out " : "in ") + Money.plain(abs(transaction.amountCents)),
                                    bank: transaction.sourceAccountID.flatMap { keyByAccountID[$0] } ?? "?",
                                    description: transaction.description.map { "\(transaction.rawDescription) (you call it “\($0)”)" }
                                        ?? transaction.rawDescription)
                    }
                    let suggestions = try await Gemini.categorise(items, accounts: modelAccounts, examples: examples,
                                                                  model: model, apiKey: apiKey)
                    let byKey = Dictionary(suggestions.map { ($0.transaction, $0) }, uniquingKeysWith: { first, _ in first })
                    rows += batch.enumerated().map { offset, transaction in
                        let suggestion = byKey["T\(offset + 1)"]
                        let account = suggestion.flatMap { accountByKey[$0.account] }
                            .flatMap { $0.id == transaction.sourceAccountID ? nil : $0.id }
                        return Row(transaction: transaction, suggestedAccountID: account, accountID: account,
                                   confidence: account == nil ? nil : suggestion?.confidence,
                                   reason: suggestion?.reason ?? "No answer for this one.",
                                   keep: account != nil && suggestion?.confidence != .low)
                    }
                }
                phase = .review
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    private func apply(_ kept: [Row]) {
        let model = Gemini.model
        ledger.perform {
            for row in kept {
                guard let accountID = row.accountID else { continue }
                if row.edited {
                    try ledger.categorise(row.transaction, as: accountID, undoManager: undoManager)
                } else {
                    try ledger.categoriseByAI(row.transaction, as: accountID, model: model, reason: row.reason, undoManager: undoManager)
                }
            }
            undoManager?.setActionName("Categorise with AI")
            dismiss()
        }
    }
}
