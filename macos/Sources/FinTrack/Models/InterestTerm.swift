import SwiftUI

/// A rate that applies to an account between two dates (inclusive).
struct InterestTerm: Identifiable, Hashable {
    var id: String = UUID().uuidString
    /// Thousandths of a percent: 5.25% p.a. = 5250.
    var rateMillipercent: Int
    var startsOn: String
    var endsOn: String

    var rateText: String { Rate.format(rateMillipercent) }
}

enum Rate {
    /// "5.25" or "5.25%" → 5250. Exact decimal parsing; more than 3 places rounds half away from zero.
    static func millipercent(from text: String) -> Int? {
        let cleaned = text.replacingOccurrences(of: "%", with: "").trimmingCharacters(in: .whitespaces)
        guard cleaned.range(of: #"^(\d+(\.\d*)?|\.\d+)$"#, options: .regularExpression) != nil,
              let value = Decimal(string: cleaned, locale: Locale(identifier: "en_US_POSIX")) else { return nil }
        var scaled = value * 1000
        var rounded = Decimal()
        NSDecimalRound(&rounded, &scaled, 0, .plain)
        let result = NSDecimalNumber(decimal: rounded).intValue
        return (0...100_000).contains(result) ? result : nil
    }

    static func format(_ millipercent: Int) -> String {
        let whole = millipercent / 1000
        var fraction = String(format: "%03d", millipercent % 1000)
        while fraction.count > 2, fraction.hasSuffix("0") { fraction.removeLast() }
        return "\(whole).\(fraction)%"
    }
}
