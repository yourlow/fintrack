import Foundation

/// Reads bank CSV exports into rows. Handles a header row (Date / Description / Amount, or separate
/// Debit and Credit columns) and the headerless `date, amount, description, balance` layout most
/// Australian banks use.
enum CSVImport {
    enum DateOrder: String, CaseIterable, Identifiable {
        case auto = "Automatic", dayFirst = "Day/Month/Year", monthFirst = "Month/Day/Year", iso = "Year-Month-Day"
        var id: String { rawValue }
    }

    struct Result {
        var rows: [Ledger.ImportRow]
        var problems: [String]
        var detectedOrder: DateOrder
    }

    static func read(_ text: String, order: DateOrder) -> Result {
        var records = parse(text).filter { !$0.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty } }
        guard !records.isEmpty else { return Result(rows: [], problems: ["The file is empty."], detectedOrder: order) }

        let header = records[0].map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
        func column(_ names: [String]) -> Int? { header.firstIndex { names.contains($0) } }

        var dateColumn = 0, amountColumn: Int? = 1, descriptionColumn = 2
        var debitColumn: Int?, creditColumn: Int?
        var firstLine = 1
        if let date = column(["date", "transaction date", "posted date", "effective date"]) {
            records.removeFirst()
            firstLine = 2
            dateColumn = date
            descriptionColumn = column(["description", "transaction", "narrative", "details", "memo", "transaction details", "payee"]) ?? 1
            amountColumn = column(["amount", "transaction amount", "value"])
            debitColumn = column(["debit", "debit amount", "withdrawal", "withdrawals", "money out"])
            creditColumn = column(["credit", "credit amount", "deposit", "deposits", "money in"])
        }

        let order = order == .auto ? detectOrder(records.map { $0[safe: dateColumn] ?? "" }) : order
        var rows: [Ledger.ImportRow] = []
        var problems: [String] = []

        for (offset, record) in records.enumerated() {
            let line = offset + firstLine
            guard let date = parseDate(record[safe: dateColumn] ?? "", order: order) else {
                problems.append("Line \(line): couldn't read the date “\(record[safe: dateColumn] ?? "")”.")
                continue
            }
            let amount: Int?
            if let amountColumn {
                amount = Money.cents(from: record[safe: amountColumn] ?? "")
            } else {
                // Separate columns: money out is negative, money in positive.
                let out = (debitColumn.flatMap { Money.cents(from: record[safe: $0] ?? "") }).map { -abs($0) }
                let into = (creditColumn.flatMap { Money.cents(from: record[safe: $0] ?? "") }).map { abs($0) }
                amount = out ?? into
            }
            guard let amount else {
                problems.append("Line \(line): couldn't read the amount.")
                continue
            }
            let description = (record[safe: descriptionColumn] ?? "").trimmingCharacters(in: .whitespaces)
            rows.append(.init(date: date, description: description.isEmpty ? "(no description)" : description, amountCents: amount))
        }
        return Result(rows: rows, problems: problems, detectedOrder: order)
    }

    /// RFC 4180: quoted fields, doubled quotes, commas and newlines inside quotes.
    static func parse(_ text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        var iterator = text.makeIterator()
        var pending: Character? = nil

        while let character = pending ?? iterator.next() {
            pending = nil
            if quoted {
                if character == "\"" {
                    if let next = iterator.next() {
                        if next == "\"" { field.append("\"") } else { quoted = false; pending = next }
                    } else {
                        quoted = false
                    }
                } else {
                    field.append(character)
                }
                continue
            }
            switch character {
            case "\"": quoted = true
            case ",": record.append(field); field = ""
            case "\n", "\r\n", "\r":
                record.append(field); field = ""
                records.append(record); record = []
            case "\u{FEFF}": break
            default: field.append(character)
            }
        }
        if !field.isEmpty || !record.isEmpty {
            record.append(field)
            records.append(record)
        }
        return records
    }

    /// A first number above 12 means day-first; a second above 12 means month-first.
    private static func detectOrder(_ values: [String]) -> DateOrder {
        for value in values {
            let parts = value.split(whereSeparator: { "/-. ".contains($0) }).compactMap { Int($0) }
            guard parts.count == 3 else { continue }
            if parts[0] > 31 { return .iso }
            if parts[0] > 12 { return .dayFirst }
            if parts[1] > 12 { return .monthFirst }
        }
        return Locale.current.region?.identifier == "US" ? .monthFirst : .dayFirst
    }

    static func parseDate(_ text: String, order: DateOrder) -> String? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(whereSeparator: { "/-. ".contains($0) }).map(String.init)
        guard parts.count >= 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2].prefix(4)) else { return nil }
        var (year, month, day): (Int, Int, Int)
        switch order {
        case .iso: (year, month, day) = (a, b, c)
        case .monthFirst: (year, month, day) = (c, a, b)
        case .dayFirst, .auto: (year, month, day) = (c, b, a)
        }
        if year < 100 { year += 2000 }
        let string = String(format: "%04d-%02d-%02d", year, month, day)
        return Day.date(string) != nil && (1...12).contains(month) && (1...31).contains(day) ? string : nil
    }
}
