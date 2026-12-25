// A tiny regular-expression wrapper, shared by the iPhone's chat rules and the watch's (`VisibleText`).

import Foundation

/// A tiny wrapper so the ports read like the web's regular expressions.
nonisolated struct TRx: @unchecked Sendable {
    let re: NSRegularExpression

    init(_ pattern: String, _ options: NSRegularExpression.Options = []) {
        // Patterns are literals in this folder; a bad one is a programming error caught by the unit tests.
        re = (try? NSRegularExpression(pattern: pattern, options: options)) ?? NSRegularExpression()
    }

    func test(_ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// The groups of the first match (index 0 = the whole match); nil where a group did not take part.
    func groups(_ text: String) -> [String?]? {
        guard let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: text).map { String(text[$0]) } }
    }

    func firstRange(_ text: String) -> Range<String.Index>? {
        guard let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return Range(m.range, in: text)
    }

    func replace(_ text: String, with template: String) -> String {
        re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    func allMatches(_ text: String) -> [String] {
        re.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }
}
