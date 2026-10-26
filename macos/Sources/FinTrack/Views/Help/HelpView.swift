import SwiftUI

struct HelpView: View {
    @Environment(\.dismiss) private var dismiss

    private let sections: [(String, [(String, String)])] = [
        ("Anywhere", [
            ("⌘1 – ⌘6", "Inbox, Transactions, Accounts, Shortcuts, Reports, Bank Feeds"),
            ("⌘N", "New item on the current screen"),
            ("⌘R", "Sync bank feeds"),
            ("⌘I", "Import a bank CSV"),
            ("⇧⌘A", "Categorise the inbox with AI"),
            ("⌘,", "Settings (Redbark and Gemini keys)"),
            ("⇧⌘E", "Export tax records for a financial year"),
            ("⌘Z / ⇧⌘Z", "Undo / redo"),
            ("⌘/", "This list"),
        ]),
        ("Inbox", [
            ("↓ ↑  or  J K", "Next / previous transaction"),
            ("Your shortcut keys", "Apply that shortcut and move on"),
            ("/  or  Space", "Say where it went (or came from) by typing"),
            ("E  or  Return", "Open the editor — split across categories"),
            ("⌘V", "Paste a receipt onto the transaction"),
            ("⌘Y", "Quick Look the receipts"),
            ("R", "Rename (give it your own description)"),
            ("U", "Undo the last change"),
            ("X  or  Delete", "Delete the transaction"),
        ]),
        ("Editors", [
            ("Tab", "Next field"),
            ("⌘L", "Add a line (pre-filled with what's left to balance)"),
            ("⌘Return", "Save"),
            ("Esc", "Cancel"),
        ]),
        ("Debit or credit?", [
            ("Credit (Cr)", "Where the money came from"),
            ("Debit (Dr)", "Where the money went"),
            ("Money out", "The bank is known — you claim where it went"),
            ("Money in", "The bank is known — you claim where it came from"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Keyboard Shortcuts").font(.title2.bold())
            ForEach(sections, id: \.0) { title, rows in
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 4) {
                        ForEach(rows, id: \.0) { key, meaning in
                            GridRow {
                                Text(key).font(.body.monospaced()).foregroundStyle(.secondary)
                                Text(meaning)
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560)
    }
}
