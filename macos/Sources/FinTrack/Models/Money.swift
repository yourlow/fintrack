import Foundation

/// Money is held as integer cents everywhere. Text is parsed with `Decimal` (exact base-10) and
/// never passes through `Double`, so "0.1 + 0.2" problems can't happen.
enum Money {
    /// Parses bank and user formats: `$1,234.56`, `-12.30`, `(12.30)`, `12.30-`, `12.30 DR`, `12.30 CR`.
    /// More than two decimal places round half away from zero (12.345 → 12.35, -12.345 → -12.35).
    static func cents(from text: String) -> Int? {
        var s = text.trimmingCharacters(in: .whitespaces).uppercased()
        guard !s.isEmpty else { return nil }
        var negative = false

        if s.hasSuffix("DR") { negative = true; s.removeLast(2) }
        else if s.hasSuffix("CR") { s.removeLast(2) }
        s = s.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("("), s.hasSuffix(")") { negative = true; s = String(s.dropFirst().dropLast()) }
        if s.hasSuffix("-") { negative.toggle(); s.removeLast() }
        s = s.replacingOccurrences(of: "AUD", with: "")
        s.removeAll { $0 == "$" || $0 == "," || $0 == " " }
        if s.hasPrefix("-") { negative.toggle(); s.removeFirst() }
        else if s.hasPrefix("+") { s.removeFirst() }

        guard s.range(of: #"^(\d+(\.\d*)?|\.\d+)$"#, options: .regularExpression) != nil,
              let value = Decimal(string: s, locale: Locale(identifier: "en_US_POSIX"))
        else { return nil }

        var scaled = value * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        guard rounded < 1_000_000_000_000_000 else { return nil }
        let cents = NSDecimalNumber(decimal: rounded).intValue
        return negative ? -cents : cents
    }

    static let currencyCode = Locale.current.currency?.identifier ?? "AUD"

    /// `$1,234.56` / `-$1,234.56` in the user's locale.
    static func format(_ cents: Int) -> String {
        decimal(cents).formatted(.currency(code: currencyCode))
    }

    /// Plain editable form: `1234.56`.
    static func plain(_ cents: Int) -> String {
        let sign = cents < 0 ? "-" : ""
        let magnitude = cents.magnitude
        return "\(sign)\(magnitude / 100).\(String(format: "%02d", Int(magnitude % 100)))"
    }

    static func decimal(_ cents: Int) -> Decimal {
        Decimal(cents) / 100
    }
}

/// Dates are stored as ISO `YYYY-MM-DD` strings; these convert for display and editing.
enum Day {
    private static let iso: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func string(_ date: Date) -> String { iso.string(from: date) }
    static func date(_ string: String) -> Date? { iso.date(from: string) }
    static var today: String { string(Date()) }

    static func display(_ string: String) -> String {
        date(string)?.formatted(date: .abbreviated, time: .omitted) ?? string
    }

    static func month(_ yearMonth: String) -> String {
        date(yearMonth + "-01")?.formatted(.dateTime.month(.abbreviated).year(.twoDigits)) ?? yearMonth
    }
}
