import SwiftUI

struct CSVImportSheet: View {
    let url: URL
    let onDone: (String) -> Void

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var order: CSVImport.DateOrder = .auto
    @State private var accountID: String?
    @State private var newAccountName = ""

    var body: some View {
        let result = CSVImport.read(text, order: order)
        let sources = ledger.accounts().filter(\.type.canBeSource)

        VStack(alignment: .leading, spacing: 16) {
            Text("Import \(url.lastPathComponent)").font(.title2.bold())

            Form {
                Picker("Into account", selection: $accountID) {
                    Text("Choose…").tag(String?.none)
                    ForEach(sources) { Text($0.name).tag(Optional($0.id)) }
                }
                if sources.isEmpty || accountID == nil {
                    HStack {
                        TextField("Or create", text: $newAccountName, prompt: Text("Everyday Account"))
                        Button("Create Bank Account") {
                            ledger.perform {
                                accountID = try ledger.saveAccount(id: nil, name: newAccountName, type: .asset).id
                            }
                        }
                        .disabled(newAccountName.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Picker("Dates are", selection: $order) {
                    ForEach(CSVImport.DateOrder.allCases) { Text($0.rawValue).tag($0) }
                }
                if order == .auto {
                    LabeledContent("Detected", value: result.detectedOrder.rawValue)
                }
            }
            .formStyle(.columns)

            Table(result.rows.prefix(200).enumerated().map { PreviewRow(index: $0.offset, row: $0.element) }) {
                TableColumn("Date") { Text(Day.display($0.row.date)).monospacedDigit() }.width(110)
                TableColumn("Description") { Text($0.row.description) }
                TableColumn("Amount") { AmountText(cents: $0.row.amountCents) }.width(110).alignment(.trailing)
            }
            .frame(height: 260)

            if !result.problems.isEmpty {
                DisclosureGroup("\(result.problems.count) line\(result.problems.count == 1 ? "" : "s") couldn't be read") {
                    ScrollView {
                        Text(result.problems.joined(separator: "\n")).font(.caption.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 80)
                }
                .foregroundStyle(.orange)
            }

            HStack {
                Text("\(result.rows.count) transactions · rows already in this account are skipped")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Import") {
                    guard let accountID else { return }
                    ledger.perform {
                        let (imported, skipped) = try ledger.importRows(result.rows, into: accountID)
                        dismiss()
                        onDone("Imported \(imported) transaction\(imported == 1 ? "" : "s")"
                               + (skipped > 0 ? ", skipped \(skipped) already there." : "."))
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(accountID == nil || result.rows.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 720)
        .onAppear {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            text = (try? String(contentsOf: url, encoding: .utf8)) ?? (try? String(contentsOf: url, encoding: .isoLatin1)) ?? ""
            accountID = ledger.accounts().first(where: \.type.canBeSource)?.id
        }
    }

    private struct PreviewRow: Identifiable {
        let index: Int
        let row: Ledger.ImportRow
        var id: Int { index }
    }
}
