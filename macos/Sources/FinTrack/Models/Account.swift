import SwiftUI

enum Side: String, CaseIterable, Identifiable, Hashable {
    case debit, credit

    var id: String { rawValue }
    var name: String { self == .debit ? "Debit" : "Credit" }
    var short: String { self == .debit ? "Dr" : "Cr" }
    var color: Color { self == .debit ? .blue : .orange }
    var opposite: Side { self == .debit ? .credit : .debit }
}

enum AccountType: String, CaseIterable, Identifiable, Hashable {
    case asset, liability, equity, revenue, expense

    var id: String { rawValue }

    var name: String {
        switch self {
        case .asset: "Asset"
        case .liability: "Liability"
        case .equity: "Equity"
        case .revenue: "Income"
        case .expense: "Expense"
        }
    }

    /// Plain-English examples, shown when picking a type.
    var examples: String {
        switch self {
        case .asset: "Bank accounts, cash, things you own"
        case .liability: "Credit cards, loans — money you owe"
        case .equity: "Opening balances, owner's capital"
        case .revenue: "Salary, interest, refunds received"
        case .expense: "Groceries, rent, fuel — money spent"
        }
    }

    /// The side that increases this kind of account.
    var normalSide: Side { self == .asset || self == .expense ? .debit : .credit }

    var symbol: String {
        switch self {
        case .asset: "building.columns"
        case .liability: "creditcard"
        case .equity: "scalemass"
        case .revenue: "arrow.down.circle"
        case .expense: "cart"
        }
    }

    /// Accounts money can be imported into (a bank account or card).
    var canBeSource: Bool { self == .asset || self == .liability }
}

struct Account: Identifiable, Hashable {
    var id: String
    var name: String
    var type: AccountType
    var groupID: String?
    var groupName: String?

    /// The name the overview uses: the group if there is one ("Spending"), else the account.
    var overviewName: String { groupName ?? name }

    /// What a debit or credit does to this account, in words — the answer to "which is which?".
    func effect(of side: Side) -> String {
        side == type.normalSide ? "increases" : "decreases"
    }
}

struct AccountGroup: Identifiable, Hashable {
    var id: String
    var name: String
}
