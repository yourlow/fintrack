import SwiftUI
import UIKit

/// Lets iCloud wake the app when the Mac changes something; the sync engine handles the rest.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        return true
    }
}

/// FinTrack on iPhone: the same database and ledger code as the Mac, kept in step through iCloud.
/// Bank feeds stay on the Mac; new bank lines arrive here by sync.
@main
struct FinTrackPhoneApp: App {
    @UIApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var cloudSync = CloudSync()
    @State private var opened = Result { try Ledger.openDefault() }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            switch opened {
            case .success(let ledger):
                PhoneRootView()
                    .environment(ledger)
                    .environment(cloudSync)
                    .task { cloudSync.start(ledger) }
                    .onChange(of: scenePhase) { if scenePhase == .active { Task { await cloudSync.syncNow() } } }
            case .failure(let error):
                ContentUnavailableView("Couldn't open the database", systemImage: "exclamationmark.triangle",
                                       description: Text(error.localizedDescription))
            }
        }
    }
}

enum PhoneTab: Hashable {
    case inbox, transactions, accounts, reports, settings
}

struct PhoneRootView: View {
    @Environment(Ledger.self) private var ledger
    @State private var tab: PhoneTab = .inbox

    var body: some View {
        @Bindable var ledger = ledger

        TabView(selection: $tab) {
            Tab("Inbox", systemImage: "tray.full", value: .inbox) {
                InboxScreen()
            }
            .badge(ledger.transactions(.pending, ascending: true).count)
            Tab("Transactions", systemImage: "list.bullet.rectangle", value: .transactions) {
                TransactionsScreen()
            }
            Tab("Accounts", systemImage: "building.columns", value: .accounts) {
                AccountsScreen()
            }
            Tab("Reports", systemImage: "chart.bar.xaxis", value: .reports) {
                ReportsScreen()
            }
            Tab("Settings", systemImage: "gearshape", value: .settings) {
                SettingsScreen()
            }
        }
        .alert("Something went wrong", isPresented: Binding { ledger.errorMessage != nil } set: { if !$0 { ledger.errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(ledger.errorMessage ?? "")
        }
    }
}
