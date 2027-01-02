import Foundation

nonisolated extension SheetNumberFormat {
    /// Accept one mantissa digit, optional decimals and a complete E±00 token.
    /// Keep the sign out of the literal units on either side of the number.
    static func scientific(_ number: Double, pieces: [Piece], at marker: Int) -> String? {
        func literal(_ piece: Piece) -> Bool {
            if case .literal = piece { return true }
            return false
        }
        func words(_ pieces: ArraySlice<Piece>) -> String {
            pieces.compactMap { if case .literal(let text) = $0 { text } else { nil as String? } }.joined()
        }
        let prefix = pieces.prefix(while: literal)
        let body = pieces[prefix.count..<marker]
        guard body.first == .mark("0"), marker + 1 < pieces.count,
              case .literal(let sign) = pieces[marker + 1], sign == "+" || sign == "-" else { return nil }
        let decimals = body.dropFirst(2)
        guard body.count == 1 || body.dropFirst().first == .mark("."),
              decimals.count <= 15, decimals.allSatisfy({ $0 == .mark("0") || $0 == .mark("#") }) else { return nil }
        let tail = pieces.dropFirst(marker + 2)
        let width = tail.prefix { $0 == .mark("0") }.count
        let suffix = tail.dropFirst(width)
        guard width > 0, suffix.allSatisfy(literal) else { return nil }

        let parts = String(format: "%.\(decimals.count)E", abs(number)).split(separator: "E")
        guard parts.count == 2, let exponent = Int(parts[1]) else { return nil }
        var mantissa = String(parts[0])
        for digit in decimals.reversed() {
            guard digit == .mark("#"), mantissa.last == "0" else { break }
            mantissa.removeLast()
        }
        if mantissa.last == "." { mantissa.removeLast() }
        let digits = String(abs(exponent)), pad = String(repeating: "0", count: max(0, width - digits.count))
        let exponentSign = exponent < 0 ? "-" : sign == "+" ? "+" : ""
        let leading = (number < 0 ? "-" : "") + words(prefix)
        return leading + mantissa + "E" + exponentSign + pad + digits + words(suffix)
    }
}
