import Foundation

/// Which tables sync, and how a row maps to a record. Static lookups (account types, deduction
/// types) are created by the migrations on every device and never sync.
///
/// Each synced row is one record named `Type:key`. A row's children travel inside its record, so a
/// transaction and its entries (and AI mark) always arrive together and apply in one go.
enum SyncTable: String, CaseIterable, Codable, Comparable {
    // In foreign-key order: parents before the rows that point at them.
    case accountGroup = "AccountGroup"
    case account = "Account"
    case shortcut = "Shortcut"
    case interestTerm = "InterestTerm"
    case bankFeed = "BankFeed"
    case transaction = "Transaction"
    case attachment = "Attachment"
    case transfer = "Transfer"
    case transferRejection = "TransferRejection"

    struct Child {
        var table: String
        /// The child's column holding the parent's key.
        var parentColumn: String
        var columns: [String]
        var order: String
    }

    var table: String {
        switch self {
        case .accountGroup: "account_groups"
        case .account: "accounts"
        case .shortcut: "shortcuts"
        case .interestTerm: "interest_terms"
        case .bankFeed: "bank_feeds"
        case .transaction: "transactions"
        case .attachment: "attachments"
        case .transfer: "transfers"
        case .transferRejection: "transfer_rejections"
        }
    }

    var key: [String] {
        switch self {
        case .bankFeed: ["remote_id"]
        case .transfer: ["out_id"]
        case .transferRejection: ["out_id", "in_id"]
        default: ["id"]
        }
    }

    /// Every synced column, key included; `modified_at` is handled separately.
    var columns: [String] {
        switch self {
        case .accountGroup: ["id", "name", "created_at"]
        case .account: ["id", "name", "type", "group_id", "created_at"]
        case .shortcut: ["id", "name", "key", "account_id", "created_at"]
        case .interestTerm: ["id", "account_id", "rate_millipercent", "starts_on", "ends_on"]
        case .bankFeed: ["remote_id", "institution", "institution_logo", "name", "account_number", "account_id",
                         "sync_from", "synced_through", "balance_cents", "balance_at", "last_synced_at", "product_name"]
        case .transaction: ["id", "date", "raw_description", "description", "amount_cents", "source_account_id",
                            "notes", "deduction_code", "origin", "external_id", "created_at"]
        case .attachment: ["id", "transaction_id", "filename", "sha256", "extension", "byte_size", "added_at"]
        case .transfer: ["out_id", "in_id", "matched_at"]
        case .transferRejection: ["out_id", "in_id"]
        }
    }

    var children: [Child] {
        switch self {
        case .transaction: [
            Child(table: "entries", parentColumn: "transaction_id",
                  columns: ["id", "account_id", "side", "amount_cents", "position"], order: "position"),
            Child(table: "ai_categorisations", parentColumn: "transaction_id",
                  columns: ["model", "reason", "categorised_at"], order: "rowid"),
        ]
        case .bankFeed: [
            Child(table: "bank_feed_rates", parentColumn: "remote_id",
                  columns: ["id", "kind", "rate_millipercent", "min_balance_cents", "max_balance_cents",
                            "lasts_months", "conditions", "position"], order: "position"),
        ]
        default: []
        }
    }

    static func < (lhs: SyncTable, rhs: SyncTable) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }

    func recordName(_ key: [String]) -> String {
        ([rawValue] + key).joined(separator: ":")
    }

    /// `Transaction:ABC` → (.transaction, ["ABC"]).
    static func parse(_ name: String) -> (table: SyncTable, key: [String])? {
        let parts = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        guard let table = parts.first.flatMap(SyncTable.init(rawValue:)), parts.count == table.key.count + 1 else { return nil }
        return (table, Array(parts.dropFirst()))
    }
}

/// A column value as SQLite holds it. NULL is an absent key.
enum SyncValue: Codable, Hashable {
    case int(Int)
    case text(String)

    init?(_ value: Any?) {
        switch value {
        case let value as Int: self = .int(value)
        case let value as String: self = .text(value)
        default: return nil
        }
    }

    var sqlValue: Any {
        switch self {
        case .int(let value): value
        case .text(let value): value
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int.self) { self = .int(value) } else { self = .text(try container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .int(let value): try container.encode(value)
        case .text(let value): try container.encode(value)
        }
    }
}

/// One synced row, its children and when it last changed, independent of CloudKit.
struct SyncRecord: Codable, Equatable {
    typealias Fields = [String: SyncValue]

    var table: SyncTable
    var fields: Fields
    /// Child table name → its rows (without the parent column).
    var children: [String: [Fields]] = [:]
    var modifiedAt: String

    var key: [String] {
        table.key.map { column in
            switch fields[column] {
            case .text(let value)?: value
            case .int(let value)?: String(value)
            case nil: ""
            }
        }
    }

    var name: String { table.recordName(key) }
}
