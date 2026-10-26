import SwiftUI

/// One key → one category. The other side is always the transaction's own bank account.
struct Shortcut: Identifiable, Hashable {
    var id: String
    var name: String
    var key: String
    var accountID: String
}

/// Keys the inbox uses itself, so shortcuts can't take them.
enum ReservedKeys {
    static let all: Set<String> = ["j", "k", "e", "r", "x", "u", "/", "?", " "]
}
