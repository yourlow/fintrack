import SwiftUI

/// You choose which inbox transactions to send, Gemini answers in batches, and you review its
/// suggestions before anything is saved. Kept suggestions are marked as the AI's; ones you change in
/// the list are saved as your own.
struct AICategoriseSheet: View {
    /// Ticked to start with (e.g. rows selected in Transactions).
    var preselected: Set<String> = []
    let onDone: (String) -> Void

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @Environment(\.undoManager) private var undoManager

    @State private var phase: Phase = .starting
    @State private var rows: [Row] = []
    @State private var total = 0
    @State private var work: Task<Void, Never>?
    @State private var candidates: [Transaction] = []
    @State private var chosen = Set<String>()
    @State private var search = ""
    /// Starts on when the inbox handed over a selection, so you see just those.
    @State private var tickedOnly = false

    private static let batchSize = 40
    private static let maxPerRun = 500

    private enum Phase: Equatable {
        case starting, noKey, nothingToDo, choosing, asking, review, failed(String)
    }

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
        let accounts = ledger.accounts()

        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(24)
            Divider()
            content(accounts: accounts)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
        .frame(width: 820, height: 640)
        .onAppear(perform: prepare)
        .onDisappear { work?.cancel() }
    }

    // MARK: Header and footer

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "sparkles")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(LinearGradient(colors: [.purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 48, height: 48)
                .background(.purple.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 2) {
                Text("Categorise with AI").font(.title2.bold())
                Text(subtitle).foregroundStyle(.secondary)
            }
            Spacer()
            Text(Gemini.model)
                .font(.caption.monospaced())
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
                .help("Change the model in Settings (⌘,)")
        }
    }

    private var subtitle: String {
        switch phase {
        case .choosing: "Tick the transactions to send. Only these leave your Mac."
        case .asking: "Asking Gemini about \(rows.count) of \(total) transactions…"
        case .review: "\(rows.count) suggestion\(rows.count == 1 ? "" : "s"). Tick the ones to keep; change any that are wrong."
        default: "Gemini suggests a category for each transaction in your inbox."
        }
    }

    private var footer: some View {
        let kept = rows.filter { $0.keep && $0.accountID != nil }
        return HStack(spacing: 12) {
            if phase == .choosing {
                Text(chosen.count > Self.maxPerRun ? "Up to \(Self.maxPerRun) at a time; untick \(chosen.count - Self.maxPerRun)"
                     : "Their descriptions, dates and amounts are sent to Google, with your account names")
                    .font(.caption).foregroundStyle(chosen.count > Self.maxPerRun ? .orange : .secondary)
            } else if phase == .review || phase == .asking {
                Text("Descriptions, amounts and account names are sent to Google · Undo with ⌘Z")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            if phase == .choosing {
                Button("Send \(chosen.count) to Gemini") { start() }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(chosen.isEmpty || chosen.count > Self.maxPerRun)
            } else {
                Button("Apply \(kept.count)") { apply(kept) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .tint(.purple)
                    .disabled(phase != .review || kept.isEmpty)
            }
        }
    }

    // MARK: Content

    @ViewBuilder
    private func content(accounts: [Account]) -> some View {
        switch phase {
        case .starting:
            ProgressView()
        case .noKey:
            ContentUnavailableView {
                Label("Add a Gemini API key", systemImage: "key")
            } description: {
                Text("Paste a key from Google AI Studio into Settings, then come back here.")
            } actions: {
                SettingsLink { Text("Open Settings…") }
                Link("Get a key", destination: URL(string: "https://aistudio.google.com/apikey")!)
            }
        case .nothingToDo:
            ContentUnavailableView("Nothing to categorise", systemImage: "checkmark.circle",
                                   description: Text("Every inbox transaction already has categories, or none come from a bank account."))
        case .failed(let message):
            ContentUnavailableView {
                Label("Gemini didn't answer", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again", action: start)
                Button("Change Selection") { phase = .choosing }
                SettingsLink { Text("Open Settings…") }
            }
        case .choosing:
            chooser
        case .asking, .review:
            VStack(spacing: 0) {
                if phase == .asking {
                    ProgressView(value: Double(rows.count), total: Double(max(total, 1)))
                        .tint(.purple)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 10)
                } else {
                    selectionBar
                }
                List($rows) { $row in
                    SuggestionRow(row: $row, accounts: accounts.filter { $0.id != row.transaction.sourceAccountID })
                        .listRowSeparator(.visible)
                }
                .listStyle(.inset)
                .overlay {
                    if rows.isEmpty { ProgressView() }
                }
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            ForEach(Gemini.Confidence.allCases, id: \.self) { level in
                let count = rows.filter { $0.confidence == level }.count
                if count > 0 { ConfidencePill(confidence: level, count: count) }
            }
            let unsure = rows.filter { $0.suggestedAccountID == nil }.count
            if unsure > 0 { ConfidencePill(confidence: nil, count: unsure) }
            Spacer()
            Text("Select").foregroundStyle(.secondary)
            Button("All") { select { $0.accountID != nil } }
            Button("High confidence") { select { $0.accountID != nil && ($0.confidence == .high || $0.edited) } }
            Button("None") { select { _ in false } }
        }
        .buttonStyle(.link)
        .font(.callout)
        .padding(.horizontal, 24)
        .padding(.vertical, 10)
    }

    // MARK: Choosing

    private var shown: [Transaction] {
        let query = search.trimmingCharacters(in: .whitespaces)
        let base = tickedOnly ? candidates.filter { chosen.contains($0.id) } : candidates
        return query.isEmpty ? base : base.filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.rawDescription.localizedCaseInsensitiveContains(query)
                || ($0.sourceAccountName ?? "").localizedCaseInsensitiveContains(query) || $0.date.contains(query)
        }
    }

    private var chooser: some View {
        let shown = shown
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search descriptions, accounts or dates", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
                Toggle("Ticked only", isOn: $tickedOnly)
                    .toggleStyle(.checkbox)
                Spacer()
                Text("\(chosen.count) of \(candidates.count) ticked").foregroundStyle(.secondary).monospacedDigit()
                Group {
                    Button("Newest \(Self.batchSize)") { chosen = Set(shown.prefix(Self.batchSize).map(\.id)) }
                    Button(search.isEmpty ? "All shown" : "All matching") {
                        chosen.formUnion(shown.prefix(Self.maxPerRun).map(\.id))
                    }
                    Button("None") { chosen.removeAll() }
                }
                .buttonStyle(.link)
            }
            .font(.callout)
            .padding(.horizontal, 24)
            .padding(.vertical, 10)

            List(shown) { transaction in
                HStack(spacing: 12) {
                    Toggle("Send", isOn: Binding {
                        chosen.contains(transaction.id)
                    } set: { on in
                        if on { chosen.insert(transaction.id) } else { chosen.remove(transaction.id) }
                    })
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(transaction.title).lineLimit(1)
                        Text([Day.display(transaction.date), transaction.sourceAccountName].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    AmountText(cents: transaction.amountCents)
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .onTapGesture {
                    if chosen.contains(transaction.id) { chosen.remove(transaction.id) } else { chosen.insert(transaction.id) }
                }
            }
            .listStyle(.inset)
            .overlay {
                if shown.isEmpty { ContentUnavailableView.search(text: search) }
            }
        }
    }

    private func select(_ keep: (Row) -> Bool) {
        for index in rows.indices { rows[index].keep = keep(rows[index]) }
    }

    // MARK: Work

    /// Loads what can be sent, newest first, ticking `preselected` ones.
    private func prepare() {
        guard Gemini.apiKey != nil else { phase = .noKey; return }
        candidates = ledger.aiCandidates().reversed()
        guard !candidates.isEmpty else { phase = .nothingToDo; return }
        chosen = preselected.intersection(candidates.map(\.id))
        tickedOnly = !chosen.isEmpty
        phase = .choosing
    }

    private func start() {
        guard let apiKey = Gemini.apiKey else { phase = .noKey; return }
        // Oldest first, like the inbox.
        let candidates = self.candidates.filter { chosen.contains($0.id) }.reversed().prefix(Self.maxPerRun).map { $0 }
        guard !candidates.isEmpty else { phase = .choosing; return }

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
        total = candidates.count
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
                    try ledger.categoriseByAI(row.transaction, as: accountID, model: model, reason: row.reason,
                                              undoManager: undoManager)
                }
            }
            undoManager?.setActionName("Categorise with AI")
            dismiss()
            let byAI = kept.filter { !$0.edited }.count
            onDone("Categorised \(kept.count) transaction\(kept.count == 1 ? "" : "s")"
                   + (byAI < kept.count ? " (\(kept.count - byAI) you changed are marked as yours)." : " with AI."))
        }
    }
}

private struct SuggestionRow: View {
    @Binding var row: AICategoriseSheet.Row
    let accounts: [Account]

    var body: some View {
        let transaction = row.transaction
        HStack(alignment: .top, spacing: 12) {
            Toggle("Keep", isOn: $row.keep)
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(row.accountID == nil)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(transaction.title).fontWeight(.medium).lineLimit(1)
                    Text(Day.display(transaction.date)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    AmountText(cents: transaction.amountCents).fontWeight(.medium)
                }
                HStack(spacing: 8) {
                    Image(systemName: transaction.isMoneyOut ? "arrow.right" : "arrow.left")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .help(transaction.isMoneyOut ? "Went to" : "Came from")
                    Picker("Category", selection: $row.accountID) {
                        Text("Unsure — leave in inbox").tag(String?.none)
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
                    .fixedSize()
                    .onChange(of: row.accountID) { row.keep = row.accountID != nil }
                    if row.edited {
                        Label("Yours", systemImage: "person.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .help("Changed by you, so it won't be marked as categorised by AI")
                    } else {
                        ConfidencePill(confidence: row.confidence)
                    }
                    Spacer()
                }
                Text(row.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 6)
        .opacity(row.keep ? 1 : 0.6)
    }
}

/// How sure the model was: green high, yellow medium, grey low or unsure.
private struct ConfidencePill: View {
    let confidence: Gemini.Confidence?
    var count: Int?

    var body: some View {
        let (label, color): (String, Color) = switch confidence {
        case .high: ("High", .green)
        case .medium: ("Medium", .yellow)
        case .low: ("Low", .gray)
        case nil: ("Unsure", .secondary)
        }
        Text(count.map { "\(label) · \($0)" } ?? label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color == .yellow ? Color.orange : color)
    }
}
