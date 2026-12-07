import PhotosUI
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// A transaction's facts and what you can change on the phone: description, category, notes, tax
/// type and receipts. Splits show here but are edited on the Mac.
struct TransactionDetail: View {
    let transactionID: String

    @Environment(Ledger.self) private var ledger
    @Environment(\.undoManager) private var undoManager
    @Environment(\.dismiss) private var dismiss
    @State private var description = ""
    @State private var notes = ""
    @State private var picking = false
    @State private var confirmingDelete = false
    @State private var photo: PhotosPickerItem?
    @State private var importingFile = false
    @State private var preview: URL?

    var body: some View {
        if let transaction = ledger.transaction(transactionID) {
            form(transaction)
        } else {
            ContentUnavailableView("Transaction removed", systemImage: "questionmark.folder")
        }
    }

    private func form(_ transaction: Transaction) -> some View {
        let accounts = ledger.accounts()
        let byID = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0) })
        let entries = ledger.entries(for: transaction.id)
        let attachments = ledger.attachments(for: transaction.id)

        return Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    AmountText(cents: transaction.amountCents).font(.largeTitle.weight(.semibold))
                    FlowSummary(transaction: transaction)
                    Text([Day.display(transaction.date), transaction.sourceAccountName].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("Description") {
                TextField(transaction.rawDescription, text: $description)
                    .onSubmit { ledger.perform { try ledger.setDescription(description, for: transaction.id) } }
                    .submitLabel(.done)
                LabeledContent("From the bank", value: transaction.rawDescription)
                    .font(.footnote)
            }

            Section {
                if entries.count > 2 {
                    ForEach(entries) { entry in
                        HStack {
                            Text(entry.side.short).font(.caption.bold()).foregroundStyle(entry.side.color)
                            Text(byID[entry.accountID]?.name ?? "Unknown")
                            Spacer()
                            Text(Money.format(entry.amountCents)).monospacedDigit()
                        }
                    }
                } else if transaction.sourceAccountID != nil, !transaction.isRecordedTransferIn {
                    Button { picking = true } label: {
                        LabeledContent(transaction.isMoneyOut ? "Went to" : "Came from",
                                       value: (transaction.isMoneyOut ? transaction.to : transaction.from) ?? "Choose…")
                    }
                    .tint(.primary)
                }
                if let ai = transaction.ai {
                    Label(ai.summary, systemImage: "sparkles").font(.footnote).foregroundStyle(.purple)
                }
                if transaction.isTransfer {
                    Button("Unmatch Transfer", systemImage: "link.badge.plus") {
                        ledger.perform { try ledger.unmatchTransfer(transaction.id) }
                    }
                }
            } header: {
                Text("Category")
            } footer: {
                if entries.count > 2 { Text("Edit splits on your Mac.") }
            }

            Section("Notes") {
                TextField("Notes", text: $notes, axis: .vertical)
                    .lineLimit(2...6)
                Picker("Tax deduction", selection: Binding(get: { transaction.deductionCode },
                                                           set: { code in ledger.perform { try ledger.setDeduction(code, for: transaction.id) } })) {
                    Text("Not deductible").tag(String?.none)
                    ForEach(ledger.deductionTypes()) { Text($0.label).tag(Optional($0.code)) }
                }
            }

            Section("Receipts") {
                ForEach(attachments) { attachment in
                    Button {
                        preview = attachment.url
                    } label: {
                        Label(attachment.filename, systemImage: "doc.richtext")
                    }
                    .disabled(!FileManager.default.fileExists(atPath: attachment.url.path))
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            ledger.perform { try ledger.removeAttachment(attachment.id, undoManager: undoManager) }
                        }
                    }
                }
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Add Photo", systemImage: "camera")
                }
                Button("Add File", systemImage: "paperclip") { importingFile = true }
            }

            Section {
                Button("Delete Transaction", role: .destructive) { confirmingDelete = true }
            }
        }
        .navigationTitle(transaction.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            description = transaction.description ?? ""
            notes = transaction.notes ?? ""
        }
        .onDisappear {
            // Typing isn't saved key by key (each save is a sync); leaving the screen saves it.
            if description != (transaction.description ?? "") {
                ledger.perform { try ledger.setDescription(description, for: transaction.id) }
            }
            if notes != (transaction.notes ?? "") {
                ledger.perform { try ledger.setNotes(notes, for: transaction.id) }
            }
        }
        .sheet(isPresented: $picking) {
            CategoryPicker(title: transaction.isMoneyOut ? "Where did it go?" : "Where did it come from?",
                           accounts: accounts.filter { $0.id != transaction.sourceAccountID },
                           newAccountType: transaction.isMoneyOut ? .expense : .revenue) { id in
                ledger.perform { try ledger.categorise(transaction, as: id, undoManager: undoManager) }
            }
        }
        .confirmationDialog("Delete this transaction?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                ledger.perform { try ledger.deleteTransactions([transaction.id], undoManager: undoManager) }
                dismiss()
            }
        }
        .onChange(of: photo) {
            guard let photo else { return }
            Task {
                let ext = photo.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
                if let data = try? await photo.loadTransferable(type: Data.self) {
                    ledger.perform { try ledger.attach(data: data, filename: "Receipt \(Day.today).\(ext)", to: transaction.id) }
                }
                self.photo = nil
            }
        }
        .fileImporter(isPresented: $importingFile, allowedContentTypes: [.pdf, .image]) { result in
            if case .success(let url) = result { ledger.perform { try ledger.attach(fileAt: url, to: transaction.id) } }
        }
        .quickLookPreview($preview)
    }
}
