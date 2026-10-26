import QuickLook
import SwiftUI
import UniformTypeIdentifiers

/// `Everyday Account → Groceries`. The bank side is known; the other is what gets claimed.
struct FlowView: View {
    let transaction: Transaction
    /// Clicking the claimable side calls this (to open the category picker).
    var onClaim: (() -> Void)?

    var body: some View {
        HStack(spacing: 10) {
            claimable(side(transaction.from, known: transaction.isMoneyOut, prompt: "Where did it come from?"),
                      enabled: !transaction.isMoneyOut)
            Image(systemName: "arrow.right").font(.title3).foregroundStyle(.secondary)
            claimable(side(transaction.to, known: !transaction.isMoneyOut, prompt: "Where did it go?"),
                      enabled: transaction.isMoneyOut)
        }
    }

    @ViewBuilder
    private func claimable(_ content: some View, enabled: Bool) -> some View {
        if enabled, let onClaim, transaction.sourceAccountID != nil {
            Button(action: onClaim) { content }
                .buttonStyle(.plain)
                .help("Choose a category")
                .pointerStyle(.link)
        } else {
            content
        }
    }

    private func side(_ name: String?, known: Bool, prompt: String) -> some View {
        HStack(spacing: 6) {
            if known, transaction.sourceAccountID != nil {
                Image(systemName: "lock.fill").font(.caption).foregroundStyle(.secondary)
                    .help("From the bank — this side is fixed")
            }
            Text(name ?? prompt)
                .foregroundStyle(name == nil ? .secondary : .primary)
                .italic(name == nil)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(name == nil ? Color.orange.opacity(0.12) : Color.secondary.opacity(0.12),
                    in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if name == nil {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.orange.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4]))
            }
        }
    }
}

/// One-click categories. Money out lists expenses first, money in lists income first; your own
/// bank and card accounts follow for transfers. The current choice is highlighted.
struct CategoryButtons: View {
    let transaction: Transaction
    let accounts: [Account]
    let shortcuts: [Shortcut]
    let onChoose: (String) -> Void
    let onMore: () -> Void

    struct CategorySection {
        var title: String
        var accounts: [Account]
    }

    static func sections(for transaction: Transaction, accounts: [Account]) -> [CategorySection] {
        let others = accounts.filter { $0.id != transaction.sourceAccountID && $0.type != .equity }
        let primary: AccountType = transaction.isMoneyOut ? .expense : .revenue
        let secondary: AccountType = transaction.isMoneyOut ? .revenue : .expense
        return [
            CategorySection(title: transaction.isMoneyOut ? "Spending" : "Income", accounts: others.filter { $0.type == primary }),
            CategorySection(title: transaction.isMoneyOut ? "Transfer to" : "Transfer from", accounts: others.filter(\.type.canBeSource)),
            CategorySection(title: transaction.isMoneyOut ? "Income (refund given)" : "Refund of", accounts: others.filter { $0.type == secondary }),
        ].filter { !$0.accounts.isEmpty }
    }

    var body: some View {
        let keys = Dictionary(shortcuts.map { ($0.accountID, $0.key) }, uniquingKeysWith: { first, _ in first })
        let claimed = Set((transaction.isMoneyOut ? transaction.debitAccounts : transaction.creditAccounts)
            .components(separatedBy: ", "))

        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(transaction.isMoneyOut ? "Where did it go?" : "Where did it come from?").font(.headline)
                Spacer()
                Button("Search…", systemImage: "magnifyingglass", action: onMore)
                    .buttonStyle(.borderless)
                    .help("Or press /")
            }
            if transaction.sourceAccountID == nil {
                Text("Set the bank account first (press E).").foregroundStyle(.secondary)
            } else {
                ForEach(Self.sections(for: transaction, accounts: accounts), id: \.title) { section in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(section.title).font(.caption).foregroundStyle(.secondary)
                        FlowLayout(spacing: 6) {
                            ForEach(section.accounts) { account in
                                let isClaimed = claimed.contains(account.name)
                                Button { onChoose(account.id) } label: {
                                    HStack(spacing: 5) {
                                        Text(account.name)
                                        if let key = keys[account.id] { KeyCap(key: key) }
                                    }
                                }
                                .buttonStyle(.bordered)
                                .tint(isClaimed ? .accentColor : nil)
                                .controlSize(.regular)
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Wraps its children onto new lines like text.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].indices.isEmpty, rows[rows.count - 1].width + spacing + size.width > width {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            rows[rows.count - 1] = row
        }
        return rows
    }
}

/// Free-text notes and the tax-deduction label, saved as soon as they change.
struct NotesAndTax: View {
    let transaction: Transaction
    var onDone: () -> Void = {}

    @Environment(Ledger.self) private var ledger
    @State private var notes = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Notes — what it was for, business use %, who was there…", text: $notes, axis: .vertical)
                .lineLimit(2...6)
                .focused($editing)
                .onSubmit(save)
                .onExitCommand { save() }
                .onChange(of: editing) { if !editing { save() } }
            Picker("Tax", selection: Binding {
                transaction.deductionCode
            } set: { code in
                ledger.perform { try ledger.setDeduction(code, for: transaction.id) }
            }) {
                Text("Not deductible").tag(String?.none)
                Divider()
                ForEach(ledger.deductionTypes()) { Text($0.label).tag(Optional($0.code)) }
            }
            .frame(maxWidth: 420)
            if transaction.deductionCode != nil, transaction.attachmentCount == 0 {
                Label("Deductible but no receipt attached yet", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        .onAppear { notes = transaction.notes ?? "" }
        .onDisappear(perform: save)
    }

    private func save() {
        if notes != (transaction.notes ?? "") {
            ledger.perform { try ledger.setNotes(notes, for: transaction.id) }
        }
        if editing { editing = false; onDone() }
    }
}

/// Receipt thumbnails. Drop files on it, paste, add from Finder, or take a photo with an iPhone.
/// Click a thumbnail (or ⌘Y) for Quick Look.
struct ReceiptsStrip: View {
    let transactionID: String

    @Environment(Ledger.self) private var ledger
    @Environment(\.undoManager) private var undoManager
    @State private var previewURL: URL?
    @State private var choosingFiles = false
    @State private var targeted = false

    var body: some View {
        let attachments = ledger.attachments(for: transactionID)

        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Receipts").font(.headline)
                Spacer()
                Button("Preview", systemImage: "eye") { previewURL = attachments.first?.url }
                    .keyboardShortcut("y", modifiers: .command)
                    .disabled(attachments.isEmpty)
                Button("Add…", systemImage: "paperclip") { choosingFiles = true }
            }
            .buttonStyle(.borderless)

            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(attachments) { attachment in
                        ReceiptTile(attachment: attachment)
                            .onTapGesture { previewURL = attachment.url }
                            .contextMenu {
                                Button("Quick Look") { previewURL = attachment.url }
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([attachment.url]) }
                                Divider()
                                Button("Remove", role: .destructive) {
                                    ledger.perform { try ledger.removeAttachment(attachment.id, undoManager: undoManager) }
                                }
                            }
                    }
                    if attachments.isEmpty {
                        Text("Drop receipts here, paste with ⌘V, or File ▸ Import from iPhone ▸ Take Photo")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(height: 70)
                            .padding(.horizontal, 12)
                    }
                }
                .padding(4)
            }
            .background(targeted ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.06),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.secondary.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [4])))
        }
        .dropDestination(for: URL.self) { urls, _ in
            ledger.perform { for url in urls { try ledger.attach(fileAt: url, to: transactionID) } }
            return true
        } isTargeted: { targeted = $0 }
        .importsItemProviders([.image, .pdf]) { providers in
            ReceiptLoader.load(providers, into: transactionID, ledger: ledger)
        }
        .fileImporter(isPresented: $choosingFiles, allowedContentTypes: [.image, .pdf], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            ledger.perform { for url in urls { try ledger.attach(fileAt: url, to: transactionID) } }
        }
        .quickLookPreview($previewURL, in: attachments.map(\.url))
    }
}

private struct ReceiptTile: View {
    let attachment: Attachment

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let image = ThumbnailCache.image(for: attachment.url) {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "doc").font(.title).foregroundStyle(.secondary)
                }
            }
            .frame(width: 64, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(attachment.filename).font(.caption2).lineLimit(1).truncationMode(.middle).frame(width: 72)
        }
        .help(attachment.filename)
    }
}

enum ThumbnailCache {
    private static let cache = NSCache<NSURL, NSImage>()

    static func image(for url: URL) -> NSImage? {
        if let image = cache.object(forKey: url as NSURL) { return image }
        guard let image = NSImage(contentsOf: url) else { return nil }
        cache.setObject(image, forKey: url as NSURL)
        return image
    }
}

/// Turns pasted, dropped or iPhone-captured items into attachments.
enum ReceiptLoader {
    static let types: [UTType] = [.fileURL, .image, .pdf]

    @discardableResult
    static func load(_ providers: [NSItemProvider], into transactionID: String, ledger: Ledger) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { ledger.perform { try ledger.attach(fileAt: url, to: transactionID) } }
                }
            } else if let type = provider.registeredContentTypes.first(where: { $0.conforms(to: .image) || $0.conforms(to: .pdf) }) {
                accepted = true
                _ = provider.loadDataRepresentation(for: type) { data, _ in
                    guard let data else { return }
                    let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
                        .replacingOccurrences(of: ":", with: "-")
                    let name = "Receipt \(stamp).\(type.preferredFilenameExtension ?? "jpg")"
                    DispatchQueue.main.async { ledger.perform { try ledger.attach(data: data, filename: name, to: transactionID) } }
                }
            }
        }
        return accepted
    }
}
