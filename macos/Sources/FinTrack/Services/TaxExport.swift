import SwiftUI

/// Writes a financial year's deductible transactions to a folder: a CSV for the accountant or myTax,
/// and each receipt renamed "2025-03-14 Officeworks.pdf".
enum TaxExport {
    /// Australian financial years ("2024–25" runs 1 July 2024 – 30 June 2025) that have deductions, newest first.
    static func years(in ledger: Ledger) -> [Int] {
        let starts = ledger.transactions(.deductible).compactMap { transaction -> Int? in
            guard let year = Int(transaction.date.prefix(4)), let month = Int(transaction.date.dropFirst(5).prefix(2)) else { return nil }
            return month >= 7 ? year : year - 1
        }
        return Array(Set(starts)).sorted(by: >)
    }

    static func label(_ startYear: Int) -> String { "\(startYear)–\(String(startYear + 1).suffix(2))" }

    static func export(year startYear: Int, from ledger: Ledger, to folder: URL) throws -> URL {
        let from = "\(startYear)-07-01", to = "\(startYear + 1)-06-30"
        let transactions = ledger.transactions(.deductible, ascending: true).filter { $0.date >= from && $0.date <= to }
        let types = Dictionary(uniqueKeysWithValues: ledger.deductionTypes().map { ($0.code, $0.name) })

        let destination = folder.appending(path: "Tax \(label(startYear))", directoryHint: .isDirectory)
        let receipts = destination.appending(path: "Receipts", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: receipts, withIntermediateDirectories: true)

        var rows = [["Date", "Description", "Bank description", "Amount", "Category", "Deduction", "Notes", "Receipts"]]
        var used = Set<String>()
        for transaction in transactions {
            var names: [String] = []
            for attachment in ledger.attachments(for: transaction.id) {
                let base = "\(transaction.date) \(safe(transaction.title))"
                var name = attachment.fileExtension.isEmpty ? base : "\(base).\(attachment.fileExtension)"
                var counter = 2
                while used.contains(name) {
                    name = "\(base) \(counter).\(attachment.fileExtension)"
                    counter += 1
                }
                used.insert(name)
                try? FileManager.default.removeItem(at: receipts.appending(path: name))
                try FileManager.default.copyItem(at: attachment.url, to: receipts.appending(path: name))
                names.append(name)
            }
            rows.append([
                transaction.date, transaction.title, transaction.rawDescription,
                Money.plain(abs(transaction.amountCents)),
                transaction.to ?? "",
                transaction.deductionCode.map { "\($0) \(types[$0] ?? "")" } ?? "",
                transaction.notes ?? "",
                names.joined(separator: "; "),
            ])
        }
        let total = transactions.reduce(0) { $0 + abs($1.amountCents) }
        rows.append(["", "Total", "", Money.plain(total), "", "", "", ""])

        let csv = rows.map { $0.map(quote).joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
        try csv.write(to: destination.appending(path: "Deductions \(label(startYear)).csv"), atomically: true, encoding: .utf8)
        return destination
    }

    private static func quote(_ field: String) -> String {
        field.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" })
            ? "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : field
    }

    private static func safe(_ name: String) -> String {
        String(name.map { "/:\\".contains($0) ? "-" : $0 }.prefix(60)).trimmingCharacters(in: .whitespaces)
    }
}
