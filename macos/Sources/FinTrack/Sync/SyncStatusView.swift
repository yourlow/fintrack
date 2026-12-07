import SwiftUI

/// A quiet iCloud line: "Synced 2 min ago", "Syncing…", or a small warning that opens the problem.
/// Tapping it syncs now.
struct SyncStatusView: View {
    @Environment(CloudSync.self) private var sync
    @State private var showingDetail = false

    var body: some View {
        Button {
            if sync.problem != nil || sync.parked > 0 { showingDetail = true } else { Task { await sync.syncNow() } }
        } label: {
            Label {
                Text(summary).lineLimit(1)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(sync.problem != nil ? Color.orange : Color.secondary)
                    .symbolEffect(.pulse, isActive: sync.status == .syncing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(sync.problem ?? "Sync with iCloud now")
        .popover(isPresented: $showingDetail) { detail }
    }

    private var symbol: String {
        switch sync.status {
        case .off: "icloud.slash"
        case .syncing: "arrow.triangle.2.circlepath.icloud"
        case .idle: sync.problem != nil ? "exclamationmark.icloud" : "checkmark.icloud"
        }
    }

    private var summary: String {
        switch sync.status {
        case .off: return "iCloud sync off"
        case .syncing: return sync.waiting > 0 ? "Syncing \(sync.waiting)…" : "Syncing…"
        case .idle:
            if sync.problem != nil { return "iCloud sync problem" }
            if sync.waiting > 0 { return "\(sync.waiting) to upload" }
            guard let last = sync.lastSynced else { return "iCloud" }
            return "Synced \(last.formatted(.relative(presentation: .named)))"
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("iCloud Sync", systemImage: symbol).font(.headline)
            if case .off(let reason) = sync.status { Text(reason) }
            if let problem = sync.problem { Text(problem) }
            if sync.waiting > 0 { Text("\(sync.waiting) change\(sync.waiting == 1 ? "" : "s") waiting to upload.") }
            if sync.parked > 0 {
                Text("\(sync.parked) incoming change\(sync.parked == 1 ? "" : "s") waiting for related records.")
            }
            Button("Sync Now") {
                showingDetail = false
                Task { await sync.syncNow() }
            }
            .disabled(sync.status != .idle)
        }
        .font(.callout)
        .padding()
        .frame(width: 300, alignment: .leading)
        .presentationCompactAdaptation(.popover)
    }
}
