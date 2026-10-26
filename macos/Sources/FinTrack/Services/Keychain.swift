import Foundation
import Security

/// Secrets (API keys) in the login keychain, never in the database or UserDefaults.
enum Keychain {
    private static let service = "com.matthewholloway.fintrack"

    static func string(for account: String) -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching([
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
        ] as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves `value`, or removes the item when it's nil or blank.
    static func set(_ value: String?, for account: String) throws {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
        SecItemDelete(query as CFDictionary)
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
        var item = query
        item[kSecValueData] = Data(value.utf8)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SQLiteError(message: SecCopyErrorMessageString(status, nil) as String? ?? "Couldn't save to the keychain (\(status)).")
        }
    }
}
