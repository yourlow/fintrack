import SwiftUI

/// Run as a bare executable (e.g. from Xcode via Package.swift), the process isn't a regular
/// foreground app, so its window never receives key events. Promote it and bring it forward.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // Lets iCloud tell the sync engine when the other device has changed something.
        NSApp.registerForRemoteNotifications()
    }
}

@main
struct FinTrackApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate
    @State private var app = AppState()
    @State private var bankSync = BankSync()
    @State private var cloudSync = CloudSync()
    @Environment(\.scenePhase) private var scenePhase
    @State private var opened = Result { try Ledger.openDefault() }

    var body: some Scene {
        Window("FinTrack", id: "main") {
            switch opened {
            case .success(let ledger):
                RootView()
                    .environment(ledger)
                    .environment(app)
                    .environment(bankSync)
                    .environment(cloudSync)
                    .task { cloudSync.start(ledger) }
                    .onChange(of: scenePhase) { if scenePhase == .active { Task { await cloudSync.syncNow() } } }
            case .failure(let error):
                ContentUnavailableView("Couldn't open the database", systemImage: "exclamationmark.triangle",
                                       description: Text(error.localizedDescription))
                    .frame(width: 480, height: 320)
            }
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(after: .newItem) {
                if case .success(let ledger) = opened {
                    Button("Sync Bank Feeds") { bankSync.sync(ledger) }
                        .keyboardShortcut("r", modifiers: .command)
                        .disabled(bankSync.isSyncing || !bankSync.hasKey)
                }
                Button("Import Bank CSV…") { app.importingCSV = true }
                    .keyboardShortcut("i", modifiers: .command)
                Button("Import Old FinTrack Database…") { app.importingLegacy = true }
                Button("Categorise with AI…") {
                    if app.screen == .inbox { app.inboxAIRequest += 1 } else { app.categorisingWithAI = true }
                }
                    .keyboardShortcut("a", modifiers: [.command, .shift])
                Divider()
                Button("Export Tax Records…") { app.exportingTax = true }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Divider()
                if case .success(let ledger) = opened {
                    Button("Show Database in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([ledger.url])
                    }
                }
            }
            ImportFromDevicesCommands()
            CommandMenu("Go") {
                ForEach(Screen.allCases) { screen in
                    Button(screen.title) { app.screen = screen }
                        .keyboardShortcut(screen.key, modifiers: .command)
                }
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts") { app.showingHelp = true }
                    .keyboardShortcut("/", modifiers: .command)
            }
        }

        Settings { SettingsView().environment(bankSync) }
    }
}
