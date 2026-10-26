import SwiftUI

/// One key per category. Pressed in the inbox, the shortcut claims the side the bank doesn't know:
/// where money went, or where it came from.
struct ShortcutsView: View {
    @Environment(Ledger.self) private var ledger

    @State private var selection: String?
    @State private var editing: Shortcut?
    @State private var isNew = false
    @State private var deleting: Shortcut?

    var body: some View {
        let shortcuts = ledger.shortcuts()
        let accounts = Dictionary(uniqueKeysWithValues: ledger.accounts().map { ($0.id, $0) })

        Table(shortcuts, selection: $selection) {
            TableColumn("Key") { KeyCap(key: $0.key) }
                .width(40)
            TableColumn("Name") { Text($0.name) }
            TableColumn("Category") { shortcut in
                if let account = accounts[shortcut.accountID] {
                    Label(account.name, systemImage: account.type.symbol)
                }
            }
        }
        .contextMenu(forSelectionType: String.self) { ids in
            if let shortcut = shortcuts.first(where: { $0.id == ids.first }) {
                Button("Edit…") { edit(shortcut) }
                Button("Delete", role: .destructive) { deleting = shortcut }
            }
        } primaryAction: { ids in
            if let shortcut = shortcuts.first(where: { $0.id == ids.first }) { edit(shortcut) }
        }
        .onDeleteCommand { deleting = shortcuts.first { $0.id == selection } }
        .overlay {
            if shortcuts.isEmpty {
                ContentUnavailableView {
                    Label("No shortcuts", systemImage: "keyboard")
                } description: {
                    Text("A shortcut files an inbox transaction under a category with one key — e.g. G for Groceries.")
                } actions: {
                    Button("New Shortcut") { create() }
                }
            }
        }
        .toolbar {
            Button("New Shortcut", systemImage: "plus") { create() }
                .keyboardShortcut("n", modifiers: .command)
        }
        .sheet(item: $editing) { ShortcutEditor(shortcut: $0, isNew: isNew) }
        .confirmationDialog("Delete the “\(deleting?.name ?? "")” shortcut?", isPresented: Binding { deleting != nil } set: { if !$0 { deleting = nil } }) {
            Button("Delete", role: .destructive) {
                if let deleting { ledger.perform { try ledger.deleteShortcut(deleting.id) } }
            }
        }
    }

    private func create() {
        guard let first = ledger.accounts().first(where: { !$0.type.canBeSource }) else {
            ledger.errorMessage = "Make some categories first in Accounts (⌘3)."
            return
        }
        isNew = true
        editing = Shortcut(id: UUID().uuidString, name: "", key: "", accountID: first.id)
    }

    private func edit(_ shortcut: Shortcut) {
        isNew = false
        editing = shortcut
    }
}

struct ShortcutEditor: View {
    @State var shortcut: Shortcut
    let isNew: Bool

    @Environment(Ledger.self) private var ledger
    @Environment(\.dismiss) private var dismiss
    @State private var nameEdited = false

    var body: some View {
        let accounts = ledger.accounts()
        let problem = ledger.keyProblem(shortcut.key, for: shortcut.id)

        VStack(alignment: .leading, spacing: 16) {
            Text(isNew ? "New Shortcut" : "Edit Shortcut").font(.title2.bold())
            Form {
                Picker("Category", selection: $shortcut.accountID) {
                    ForEach(AccountType.allCases) { type in
                        let ofType = accounts.filter { $0.type == type }
                        if !ofType.isEmpty {
                            Section(type.name) {
                                ForEach(ofType) { Text($0.name).tag($0.id) }
                            }
                        }
                    }
                }
                .onChange(of: shortcut.accountID) {
                    if !nameEdited { shortcut.name = accounts.first { $0.id == shortcut.accountID }?.name ?? "" }
                }
                TextField("Key", text: Binding {
                    shortcut.key.uppercased()
                } set: {
                    shortcut.key = $0.lowercased().last.map(String.init) ?? ""
                }, prompt: Text("G"))
                .frame(width: 80)
                LabeledContent("") {
                    Text(problem ?? "Free")
                        .font(.caption)
                        .foregroundStyle(problem == nil ? .green : .orange)
                }
                TextField("Name", text: Binding {
                    shortcut.name
                } set: {
                    shortcut.name = $0
                    nameEdited = true
                })
            }
            .formStyle(.columns)

            Text("The bank account is always the transaction's own, so a shortcut only needs the category. Money out goes to it; money in comes from it.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    ledger.perform {
                        try ledger.saveShortcut(shortcut, isNew: isNew)
                        dismiss()
                    }
                }
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(problem != nil)
            }
        }
        .padding(24)
        .frame(width: 440)
        .onAppear {
            nameEdited = !shortcut.name.isEmpty
            if shortcut.name.isEmpty { shortcut.name = accounts.first { $0.id == shortcut.accountID }?.name ?? "" }
        }
    }
}
