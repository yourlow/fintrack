import Foundation

/// Asks Google's Gemini to categorise transactions. Only plain values go in and come out, so the
/// network call can run off the main thread; the caller decides what to write to the ledger.
enum Gemini {
    static let keychainAccount = "gemini-api-key"
    static let modelDefaultsKey = "geminiModel"
    static let defaultModel = "gemini-3.5-flash-lite"

    static var apiKey: String? { Keychain.string(for: keychainAccount) }

    static var model: String {
        let saved = UserDefaults.standard.string(forKey: modelDefaultsKey)?.trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? defaultModel : saved
    }

    /// Accounts and transactions travel under short keys ("A3", "T12") that the model copies far more
    /// reliably than UUIDs; the response schema only allows keys that were sent.
    struct Account: Sendable { var key: String; var name: String; var type: String }
    struct Item: Sendable { var key: String; var date: String; var amount: String; var bank: String; var description: String }
    struct Example: Sendable { var description: String; var account: String }

    enum Confidence: String, Decodable, Sendable, CaseIterable { case high, medium, low }

    struct Suggestion: Decodable, Sendable {
        var transaction: String
        var reason: String
        /// An account key, or "none" when the model can't tell.
        var account: String
        var confidence: Confidence
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func categorise(_ items: [Item], accounts: [Account], examples: [Example],
                           model: String, apiKey: String) async throws -> [Suggestion] {
        let instructions = """
            You categorise personal bank transactions for a double-entry ledger kept by someone in Australia.
            For each transaction choose the one account the money went to (money out) or came from (money in).
            The user's past choices are the strongest guide: if a description matches one, use the same account.
            Otherwise reason from the merchant name, amount and direction. Transfers to the user's own bank or card
            accounts are allowed. Never choose the transaction's own bank account.
            Answer "none" rather than guess. Confidence is "high" only when a past choice or the merchant makes it
            obvious, "low" when you're mostly guessing. Keep each reason under 12 words.
            """
        let prompt = """
            Accounts:
            \(accounts.map { "\($0.key) · \($0.name) (\($0.type))" }.joined(separator: "\n"))

            Past choices (bank description → account):
            \(examples.isEmpty ? "None yet." : examples.map { "\($0.description) → \($0.account)" }.joined(separator: "\n"))

            Transactions to categorise:
            \(items.map { "\($0.key) · \($0.date) · \($0.amount) · \($0.bank) · \($0.description)" }.joined(separator: "\n"))
            """
        let schema: [String: Any] = [
            "type": "OBJECT",
            "properties": ["suggestions": [
                "type": "ARRAY",
                "items": [
                    "type": "OBJECT",
                    "properties": [
                        "transaction": ["type": "STRING", "enum": items.map(\.key)],
                        "reason": ["type": "STRING"],
                        "account": ["type": "STRING", "enum": accounts.map(\.key) + ["none"]],
                        "confidence": ["type": "STRING", "enum": Confidence.allCases.map(\.rawValue)],
                    ],
                    // Reason first, so the choice follows from it.
                    "propertyOrdering": ["transaction", "reason", "account", "confidence"],
                    "required": ["transaction", "reason", "account", "confidence"],
                ],
            ]],
            "required": ["suggestions"],
        ]
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": instructions]]],
            "contents": [["role": "user", "parts": [["text": prompt]]]],
            "generationConfig": ["responseMimeType": "application/json", "responseSchema": schema],
        ]

        let data = try await send("models/\(model):generateContent", method: "POST", body: body, apiKey: apiKey)
        let response = try JSONDecoder().decode(Response.self, from: data)
        if let reason = response.promptFeedback?.blockReason {
            throw Failure(message: "Gemini refused the request (\(reason)).")
        }
        let text = (response.candidates?.first?.content?.parts ?? [])
            .filter { $0.thought != true }.compactMap(\.text).joined()
        guard let json = text.data(using: .utf8),
              let result = try? JSONDecoder().decode(Result.self, from: json) else {
            let finish = response.candidates?.first?.finishReason.map { " (\($0))" } ?? ""
            throw Failure(message: "Gemini's answer couldn't be read\(finish). Try again, or a different model in Settings.")
        }
        return result.suggestions
    }

    /// Checks the key and model name without spending tokens.
    static func check(model: String, apiKey: String) async throws {
        _ = try await send("models/\(model)", method: "GET", body: nil, apiKey: apiKey)
    }

    private static func send(_ path: String, method: String, body: [String: Any]?, apiKey: String) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/\(path)")!)
        request.httpMethod = method
        request.timeoutInterval = 120
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error.message
            let model = path.split(separator: "/")[1].split(separator: ":")[0]
            let explanation = switch status {
            case 400 where message?.localizedCaseInsensitiveContains("API key") == true,
                 401, 403: "Gemini didn't accept the API key. Check it in Settings (⌘,)."
            case 404: "Gemini doesn't know the model “\(model)”. Change it in Settings (⌘,)."
            case 429: "Gemini's rate limit was hit. Wait a minute and try again."
            default: "Gemini returned an error (\(status))\(message.map { ": \($0)" } ?? ".")"
            }
            throw Failure(message: explanation)
        }
        return data
    }

    private struct Result: Decodable { var suggestions: [Suggestion] }

    private struct Response: Decodable {
        struct Candidate: Decodable {
            struct Content: Decodable {
                struct Part: Decodable { var text: String?; var thought: Bool? }
                var parts: [Part]?
            }
            var content: Content?
            var finishReason: String?
        }
        struct Feedback: Decodable { var blockReason: String? }
        var candidates: [Candidate]?
        var promptFeedback: Feedback?
    }

    private struct ErrorBody: Decodable {
        struct Detail: Decodable { var message: String }
        var error: Detail
    }
}
