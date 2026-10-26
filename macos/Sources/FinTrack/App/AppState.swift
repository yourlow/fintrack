import SwiftUI

enum Screen: String, CaseIterable, Identifiable {
    case inbox, transactions, accounts, shortcuts, reports, feeds

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .transactions: "Transactions"
        case .accounts: "Accounts"
        case .shortcuts: "Shortcuts"
        case .reports: "Reports"
        case .feeds: "Bank Feeds"
        }
    }

    var symbol: String {
        switch self {
        case .inbox: "tray.full"
        case .transactions: "list.bullet.rectangle"
        case .accounts: "building.columns"
        case .shortcuts: "keyboard"
        case .reports: "chart.bar.xaxis"
        case .feeds: "arrow.triangle.2.circlepath"
        }
    }

    var key: KeyEquivalent { KeyEquivalent(Character("\(Screen.allCases.firstIndex(of: self)! + 1)")) }
}

@Observable
final class AppState {
    var screen: Screen = .inbox
    var importingCSV = false
    var importingLegacy = false
    var categorisingWithAI = false
    /// Transactions to tick when the AI sheet opens.
    var aiPreselection = Set<String>()
    /// Bumped by ⇧⌘A on the inbox, which then opens the AI sheet with its own selection or search.
    var inboxAIRequest = 0
    var showingHelp = false
    var exportingTax = false
}
