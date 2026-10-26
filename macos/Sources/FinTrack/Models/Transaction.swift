import SwiftUI

struct Transaction: Identifiable, Hashable {
    var id: String
    var date: String
    var rawDescription: String
    var description: String?
    /// Signed as the bank reports it: negative is money out of the source account.
    var amountCents: Int
    var sourceAccountID: String?
    var debitCents: Int
    var creditCents: Int
    var entryCount: Int
    /// Account names on each side, for list display ("Groceries", "Bank").
    var debitAccounts: String
    var creditAccounts: String
    var notes: String?
    var deductionCode: String?
    var isImported: Bool
    var attachmentCount: Int
    var sourceAccountName: String?
    /// Set when the AI chose the current categories; cleared when you change them.
    var ai: AICategorisation?

    var isMoneyOut: Bool { amountCents < 0 }
    var isCategorisedByAI: Bool { ai != nil }

    /// Money moves from the credited account to the debited one, so "from" is the credit side and
    /// "to" the debit side. Before categorising, the bank account fills its own side and the other is nil.
    var from: String? {
        if isRecordedTransferIn { transferPartnerAccount }
        else if !creditAccounts.isEmpty { creditAccounts } else if isMoneyOut { sourceAccountName } else { nil }
    }

    var to: String? {
        if isRecordedTransferIn { sourceAccountName }
        else if !debitAccounts.isEmpty { debitAccounts } else if !isMoneyOut { sourceAccountName } else { nil }
    }

    var title: String {
        if let description, !description.isEmpty { description } else { rawDescription }
    }

    /// The other account, when this is one half of a matched transfer between your own accounts.
    var transferPartnerAccount: String? = nil
    /// The money-in half of a transfer that its money-out partner records: done with no entries of its own.
    var isRecordedTransferIn = false

    var isTransfer: Bool { transferPartnerAccount != nil }

    var isBalanced: Bool {
        isRecordedTransferIn || (entryCount > 0 && debitCents == creditCents && debitCents == abs(amountCents))
    }
}

/// Which model categorised a transaction, why, and when.
struct AICategorisation: Hashable {
    var model: String
    var reason: String?
    var categorisedAt: String

    var summary: String {
        [("Categorised by AI (\(model))"), reason].compactMap { $0 }.joined(separator: ": ")
    }
}

struct Entry: Identifiable, Hashable {
    var id: String = UUID().uuidString
    var accountID: String
    var side: Side
    var amountCents: Int
}

struct Attachment: Identifiable, Hashable {
    var id: String
    var filename: String
    var sha256: String
    var fileExtension: String
    var url: URL
}
