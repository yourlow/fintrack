import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @Environment(Ledger.self) private var ledger
    @Environment(AppState.self) private var app
    @State private var csvURL: URL?
    @State private var notice: String?

    var body: some View {
        @Bindable var app = app
        @Bindable var ledger = ledger

        NavigationSplitView {
            List(selection: Binding($app.screen)) {
                ForEach(Screen.allCases) { screen in
                    Label(screen.title, systemImage: screen.symbol)
                        .badge(screen == .inbox ? ledger.transactions(.pending, ascending: true).count : 0)
                        .tag(screen)
                }
            }
            .safeAreaInset(edge: .bottom) {
                SyncStatusView()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190)
        } detail: {
            switch app.screen {
            case .inbox: InboxView()
            case .transactions: TransactionsView()
            case .accounts: AccountsView()
            case .shortcuts: ShortcutsView()
            case .reports: ReportsView()
            case .feeds: BankFeedsView()
            }
        }
        .navigationTitle(app.screen.title)
        .fileImporter(isPresented: $app.importingCSV, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result { csvURL = url }
        }
        .sheet(item: $csvURL) { url in
            CSVImportSheet(url: url) { message in notice = message }
        }
        .fileImporter(isPresented: $app.importingLegacy, allowedContentTypes: [.data]) { result in
            guard case .success(let url) = result else { return }
            ledger.perform { notice = try ledger.importLegacy(from: url) }
        }
        .sheet(isPresented: $app.showingHelp) { HelpView() }
        .sheet(isPresented: $app.categorisingWithAI, onDismiss: { app.aiPreselection = [] }) {
            AICategoriseSheet(preselected: app.aiPreselection) { message in notice = message }
        }
        .sheet(isPresented: $app.exportingTax) { TaxExportSheet { notice = $0 } }
        .alert("Something went wrong", isPresented: Binding { ledger.errorMessage != nil } set: { if !$0 { ledger.errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(ledger.errorMessage ?? "")
        }
        .alert(notice ?? "", isPresented: Binding { notice != nil } set: { if !$0 { notice = nil } }) {
            Button("OK") {}
        }
    }
}
