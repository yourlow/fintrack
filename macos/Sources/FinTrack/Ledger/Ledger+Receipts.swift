import CryptoKit
import Foundation

/// Receipts and other files attached to transactions. Files are stored once each, named by their
/// SHA-256, in an `Attachments` folder beside the database; the `attachments` table links them.
extension Ledger {
    struct AttachmentRow {
        var id: String
        var transactionID: String
        var filename: String
        var sha256: String
        var fileExtension: String
        var byteSize: Int
        var addedAt: String
    }

    var attachmentsFolder: URL {
        url.deletingLastPathComponent().appending(path: "Attachments", directoryHint: .isDirectory)
    }

    func fileURL(sha256: String, fileExtension: String) -> URL {
        attachmentsFolder.appending(path: fileExtension.isEmpty ? sha256 : "\(sha256).\(fileExtension)")
    }

    func attachments(for transactionID: String) -> [Attachment] {
        read { try attachmentRowsQuery(transactionID) }.map {
            Attachment(id: $0.id, filename: $0.filename, sha256: $0.sha256, fileExtension: $0.fileExtension,
                       url: fileURL(sha256: $0.sha256, fileExtension: $0.fileExtension))
        }
    }

    func attachmentRows(for transactionID: String) -> [AttachmentRow] {
        (try? attachmentRowsQuery(transactionID)) ?? []
    }

    private func attachmentRowsQuery(_ transactionID: String) throws -> [AttachmentRow] {
        try db.query("""
            SELECT id, transaction_id, filename, sha256, extension, byte_size, added_at
            FROM attachments WHERE transaction_id = ? ORDER BY added_at, filename
            """, transactionID) {
            AttachmentRow(id: $0.string(0), transactionID: $0.string(1), filename: $0.string(2), sha256: $0.string(3),
                          fileExtension: $0.string(4), byteSize: $0.int(5), addedAt: $0.string(6))
        }
    }

    func restoreAttachmentRows(_ rows: [AttachmentRow]) throws {
        for row in rows {
            try db.run("""
                INSERT OR IGNORE INTO attachments (id, transaction_id, filename, sha256, extension, byte_size, added_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, row.id, row.transactionID, row.filename, row.sha256, row.fileExtension, row.byteSize, row.addedAt)
        }
        changed()
    }

    func attach(fileAt source: URL, to transactionID: String) throws {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try attach(data: Data(contentsOf: source), filename: source.lastPathComponent, to: transactionID)
    }

    func attach(data: Data, filename: String, to transactionID: String) throws {
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let ext = (filename as NSString).pathExtension.lowercased()
        let destination = fileURL(sha256: sha, fileExtension: ext)
        try FileManager.default.createDirectory(at: attachmentsFolder, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try data.write(to: destination, options: .atomic)
        }
        try db.run("""
            INSERT INTO attachments (id, transaction_id, filename, sha256, extension, byte_size, added_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """, UUID().uuidString, transactionID, filename, sha, ext, data.count, Self.now)
        changed()
    }

    func removeAttachment(_ id: String, undoManager: UndoManager?) throws {
        let rows = try db.query("""
            SELECT id, transaction_id, filename, sha256, extension, byte_size, added_at FROM attachments WHERE id = ?
            """, id) {
            AttachmentRow(id: $0.string(0), transactionID: $0.string(1), filename: $0.string(2), sha256: $0.string(3),
                          fileExtension: $0.string(4), byteSize: $0.int(5), addedAt: $0.string(6))
        }
        try db.run("DELETE FROM attachments WHERE id = ?", id)
        changed()
        // The file stays until next launch, so undo can simply restore the row.
        undoManager?.registerUndo(withTarget: self) { ledger in ledger.perform { try ledger.restoreAttachmentRows(rows) } }
        undoManager?.setActionName("Remove Receipt")
    }

    /// Deletes stored files no attachment row points at any more.
    func removeOrphanedAttachmentFiles() {
        guard let files = try? FileManager.default.contentsOfDirectory(at: attachmentsFolder, includingPropertiesForKeys: nil),
              let used = try? Set(db.query("SELECT sha256 FROM attachments") { $0.string(0) }) else { return }
        for file in files where !used.contains(file.deletingPathExtension().lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
