import SwiftUI

/// iCloud sync status, this phone's Gemini key, and your quick categories.
struct SettingsScreen: View {
    @Environment(Ledger.self) private var ledger
    @Environment(CloudSync.self) private var sync
    @State private var geminiKey = ""
    @State private var hasKey = Gemini.apiKey != nil
    @State private var keyMessage: String?
    @AppStorage(Gemini.modelDefaultsKey) private var model = ""

    var body: some View {
        let accounts = Dictionary(uniqueKeysWithValues: ledger.accounts().map { ($0.id, $0.name) })

        NavigationStack {
            Form {
                Section {
                    SyncStatusView()
                    if case .off(let reason) = sync.status { Text(reason).foregroundStyle(.secondary) }
                    if let problem = sync.problem { Text(problem).foregroundStyle(.orange) }
                    if sync.waiting > 0 { LabeledContent("Waiting to upload", value: "\(sync.waiting)") }
                    if sync.parked > 0 { LabeledContent("Waiting for related records", value: "\(sync.parked)") }
                    Button("Sync Now") { Task { await sync.syncNow() } }
                        .disabled(sync.status != .idle)
                } header: {
                    Text("iCloud")
                } footer: {
                    Text("Your accounts and transactions sync with FinTrack on your Mac through your private iCloud database. API keys stay on each device.")
                }

                Section {
                    if hasKey {
                        LabeledContent("API key", value: "Saved in the keychain")
                        Button("Remove Key", role: .destructive) {
                            try? Keychain.set(nil, for: Gemini.keychainAccount)
                            hasKey = false
                        }
                    } else {
                        SecureField("Gemini API key", text: $geminiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("Save Key") {
                            do {
                                try Keychain.set(geminiKey, for: Gemini.keychainAccount)
                                geminiKey = ""
                                hasKey = Gemini.apiKey != nil
                                keyMessage = nil
                            } catch {
                                keyMessage = error.localizedDescription
                            }
                        }
                        .disabled(geminiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    TextField("Model (default \(Gemini.defaultModel))", text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let keyMessage { Text(keyMessage).foregroundStyle(.red) }
                } header: {
                    Text("Categorise with AI")
                } footer: {
                    Text("Optional. On Gemini's free tier, Google may use what's sent to improve its products.")
                }

                Section {
                    let shortcuts = ledger.shortcuts()
                    if shortcuts.isEmpty {
                        Text("None yet").foregroundStyle(.secondary)
                    }
                    ForEach(shortcuts) { shortcut in
                        LabeledContent(shortcut.name, value: accounts[shortcut.accountID] ?? "")
                    }
                } header: {
                    Text("Quick categories")
                } footer: {
                    Text("Your Mac's shortcut keys. They show first when categorising, and on a right swipe in the inbox. Set them up on the Mac.")
                }

                Section("Bank feeds") {
                    Text("Bank feeds sync on your Mac. New bank transactions reach this phone through iCloud.")
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Settings")
        }
    }
}
