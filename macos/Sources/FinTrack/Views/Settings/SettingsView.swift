import SwiftUI

/// ⌘, — API keys (kept in the keychain) for Redbark bank feeds and Gemini categorising.
struct SettingsView: View {
    @Environment(BankSync.self) private var bankSync
    @AppStorage(Gemini.modelDefaultsKey) private var model = Gemini.defaultModel

    var body: some View {
        Form {
            Section {
                APIKeyField(keychainAccount: Redbark.keychainAccount, placeholder: "rbk_live_…",
                            getKey: ("Get a key from Redbark", URL(string: "https://app.redbark.com/settings/api-keys")!),
                            onChange: bankSync.keyChanged) { key in
                    let accounts = try await Redbark.accounts(apiKey: key)
                    return "Connected · \(accounts.count) bank account\(accounts.count == 1 ? "" : "s")"
                }
            } header: {
                Label("Redbark bank feeds", systemImage: "building.columns")
            } footer: {
                Text("Read-only. FinTrack fetches posted transactions only when you press Sync Now (⌘R).")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                APIKeyField(keychainAccount: Gemini.keychainAccount, placeholder: "Paste your Gemini API key",
                            getKey: ("Get a key from Google AI Studio", URL(string: "https://aistudio.google.com/apikey")!)) { key in
                    try await Gemini.check(model: Gemini.model, apiKey: key)
                    return "Connected to \(Gemini.model)"
                }
                TextField("Model", text: $model, prompt: Text(Gemini.defaultModel))
                    .font(.body.monospaced())
            } header: {
                Label("Gemini", systemImage: "sparkles")
            } footer: {
                Text("When you categorise with AI, transaction descriptions, amounts, dates and account names are sent to Google. On Gemini's free tier Google may use them to improve its products; a key from a project with billing enabled keeps them out of training.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 540)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// A secret stored in the keychain: paste and save, remove, and a test that reports what it reached.
private struct APIKeyField: View {
    let keychainAccount: String
    let placeholder: String
    let getKey: (title: String, url: URL)
    var onChange: () -> Void = {}
    let test: (String) async throws -> String

    @State private var key = ""
    @State private var hasKey = false
    @State private var status: Result<String, Error>?
    @State private var checking = false

    var body: some View {
        SecureField("API key", text: $key, prompt: Text(hasKey ? "Saved in your keychain" : placeholder))
            .onSubmit(save)
            .onAppear { hasKey = Keychain.string(for: keychainAccount) != nil }
        HStack {
            Link(getKey.title, destination: getKey.url).font(.callout)
            Spacer()
            if hasKey {
                Button("Remove", role: .destructive) {
                    run { try Keychain.set(nil, for: keychainAccount) }
                }
            }
            Button("Save", action: save)
                .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        HStack {
            switch status {
            case .success(let message)?: Label(message, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .failure(let error)?: Label(error.localizedDescription, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case nil: EmptyView()
            }
            Spacer()
            if checking { ProgressView().controlSize(.small) }
            Button("Test Connection", action: check)
                .disabled(!hasKey || checking)
        }
    }

    private func save() {
        run { try Keychain.set(key, for: keychainAccount) }
        key = ""
        check()
    }

    private func run(_ body: () throws -> Void) {
        do { try body() } catch { status = .failure(error) }
        hasKey = Keychain.string(for: keychainAccount) != nil
        if !hasKey { status = nil }
        onChange()
    }

    private func check() {
        guard let saved = Keychain.string(for: keychainAccount) else { return }
        checking = true
        status = nil
        Task {
            do { status = .success(try await test(saved)) } catch { status = .failure(error) }
            checking = false
        }
    }
}
