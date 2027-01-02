import Foundation

nonisolated extension SheetFormula {
    // Check before a comparison or an enclosing IFERROR can consume the result.
    static func finite(_ number: Double) throws -> Double {
        guard number.isFinite else { throw Failure(words: "#NUM!") }
        return number
    }

    static func power(_ base: Double, _ exponent: Double) throws -> Double {
        try finite(pow(base, exponent))
    }

    static func rounded(_ number: Double, places: Double, rule: FloatingPointRoundingRule) throws -> Double {
        let places = places.rounded(.towardZero)
        // Scaling past the significant digits can overflow even when the result is just the input.
        if number == 0 || floor(log10(abs(number))) + places >= 15 { return number }
        if places < -308 {
            if rule == .awayFromZero { throw Failure(words: "#NUM!") }
            return 0
        }
        let scale = pow(10, places)
        guard scale.isFinite else { return number }
        let near = number * scale
        // Judge decimal ties by the digits people see, including 2.675 rounded to cents.
        let seen = Double(String(format: "%.15g", near)) ?? near
        return try finite(seen.rounded(rule) / scale)
    }
}
