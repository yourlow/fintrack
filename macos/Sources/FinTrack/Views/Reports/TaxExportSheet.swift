import SwiftUI

struct TaxExportSheet: View {
    let onDone: (String) -> Void

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var year: Int?

    var body: some View {
        let years = TaxExport.years(in: ledger)

        VStack(alignment: .leading, spacing: 16) {
            Text("Export Tax Records").font(.title2.bold())
            if years.isEmpty {
                Text("Nothing is marked tax deductible yet. In the inbox or editor, choose a Tax label on a transaction.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Financial year", selection: $year) {
                    ForEach(years, id: \.self) { Text(TaxExport.label($0)).tag(Optional($0)) }
                }
                if let year {
                    let from = "\(year)-07-01", to = "\(year + 1)-06-30"
                    let items = ledger.transactions(.deductible).filter { $0.date >= from && $0.date <= to }
                    let missing = items.filter { $0.attachmentCount == 0 }.count
                    Text("\(items.count) deductible transactions, \(Money.format(items.reduce(0) { $0 + abs($1.amountCents) })) in total.")
                    if missing > 0 {
                        Label("\(missing) have no receipt attached — see Transactions ▸ Needs Receipt.", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                Text("Creates a folder with a spreadsheet of the deductions and every receipt, named by date and description.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Export…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(year == nil)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { year = years.first }
    }

    private func export() {
        guard let year else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.directoryURL = .documentsDirectory
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        ledger.perform {
            let destination = try TaxExport.export(year: year, from: ledger, to: folder)
            NSWorkspace.shared.activateFileViewerSelecting([destination])
            dismiss()
            onDone("Exported \(TaxExport.label(year)) tax records to “\(destination.lastPathComponent)”.")
        }
    }
}
