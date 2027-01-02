import Foundation

// The words inside a block, as the watch draws them (#1149 v4): the same inline Markdown the iPhone's chat reads
// (bold, italic, strike, code, links) through `AttributedString(markdown:)`, plus web addresses written bare.

nonisolated enum WatchInline {
    /// `markdown` without unfinished markers (a reply still arriving), as an attributed string with its links.
    static func attributed(_ markdown: String) -> AttributedString {
        // Words with no Markdown character in them (most table cells, list items and plain sentences) are the same words
        // as attributed text: no `AttributedString(markdown:)`, which is the costly part. A bare address still becomes a link.
        if !markdown.contains(where: { Self.marks.contains($0) }) {
            var text = AttributedString(markdown)
            linkify(&text)
            return text
        }
        WatchPerf.count(.inline)
        let shown = WatchMessageFormatter.displayMarkdown(markdown)
        var text = (try? AttributedString(markdown: shown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(shown)
        // A mail, phone or app address in a bot's text is shown as words and goes nowhere from the watch.
        for run in text.runs where run.link.map({ !WatchLinkTarget.openable($0) }) == true { text[run.range].link = nil }
        linkify(&text)
        return text
    }

    /// Characters that can start Markdown inside a line (emphasis, code, links, images, HTML, entities, escapes).
    private static let marks: Set<Character> = ["\\", "*", "_", "~", "`", "[", "]", "<", ">", "&", "!", "^"]

    private static let bareAddress = TRx(#"https?://[^\s<>"`]+"#)

    /// Bare http(s) addresses become links; written links stay as they are. Closing punctuation the sentence put after
    /// an address ("…/a.", "(…/a)") is not part of it.
    static func linkify(_ text: inout AttributedString) {
        let plain = String(text.characters)
        guard plain.contains("http") else { return }
        for found in bareAddress.re.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard var range = Range(found.range, in: plain) else { continue }
            while let last = plain[range].last, ".,;:!?)]}'\"".contains(last) { range = range.lowerBound..<plain.index(before: range.upperBound) }
            guard let url = URL(string: String(plain[range])), WatchLinkTarget.openable(url) else { continue }
            let from = text.index(text.startIndex, offsetByCharacters: plain.distance(from: plain.startIndex, to: range.lowerBound))
            let to = text.index(from, offsetByCharacters: plain.distance(from: range.lowerBound, to: range.upperBound))
            if text[from..<to].runs.contains(where: { $0.link != nil }) { continue }
            text[from..<to].link = url
        }
    }

    /// The links a string holds, in order (written or bare).
    static func links(in markdown: String) -> [URL] {
        attributed(markdown).runs.compactMap(\.link)
    }
}
