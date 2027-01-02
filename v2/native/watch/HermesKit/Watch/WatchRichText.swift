import Foundation

// The Markdown a bot writes, as blocks a watch can draw (#1149 v4). Foundation only, compiled into the watch.
//
// The iPhone's chat renders with swift-markdown into UIKit `NSAttributedString`s (`MarkdownRenderer`, `MarkdownBlock`):
// that parser and its drawing are tied to UIKit and an extra package, so the watch does not share them. It has this
// small block parser instead, which finds the same kinds of block the iPhone draws (headings, lists, code, quotes,
// tables, rules, images, math, links) and leaves the words inside a block to `AttributedString(markdown:)`
// (`WatchInline`). Anything the watch can't draw well (a diagram, an HTML page, a file) becomes `.unsupported`, which
// the view shows as a small "Open on iPhone" card.

nonisolated enum WatchColumnAlignment: Equatable, Sendable { case leading, center, trailing }

nonisolated struct WatchRichTable: Equatable, Sendable {
    var header: [String]
    var rows: [[String]]
    var alignments: [WatchColumnAlignment]
    var columns: Int { header.count }
}

nonisolated struct WatchRichListItem: Equatable, Sendable {
    /// 0 for a top-level item; each deeper level is one step in.
    var depth: Int
    /// "•", "◦", "1." …; a task item has "☐" or "☑".
    var marker: String
    var text: String
}

nonisolated enum WatchRichBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    /// Inline Markdown, new lines kept.
    case paragraph(String)
    case list([WatchRichListItem])
    /// `complete` is false while a streaming fence has not closed yet.
    case code(language: String?, text: String, complete: Bool)
    /// `label` is a GitHub alert's name ("Note", "Warning"); the text is inline Markdown.
    case quote(label: String?, text: String)
    case table(WatchRichTable)
    case rule
    case image(alt: String, url: URL?)
    /// A display formula, shown as its source.
    case math(String)
    /// A web address alone on its paragraph.
    case link(URL)
    /// Something the iPhone draws and the watch doesn't: `kind` is its name ("Diagram", "File", "Page").
    case unsupported(kind: String, detail: String)
}

nonisolated enum WatchRichText {
    /// How many blocks one message shows before the rest is left to the iPhone (a very long answer stays readable).
    static let maxBlocks = 60
    /// How many blocks the whole-message sheet ("Show more") draws at most.
    static let maxSheetBlocks = 400

    static func blocks(_ markdown: String) -> [WatchRichBlock] {
        WatchPerf.count(.blocks)
        var parser = Parser(lines: markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"))
        return parser.run()
    }

    // MARK: Line shapes

    private static let heading = TRx(#"^ {0,3}(#{1,6})[ \t]+(.*?)(?:[ \t]+#+)?[ \t]*$"#)
    private static let rule = TRx(#"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    private static let item = TRx(#"^([ \t]*)([-*+]|\d{1,9}[.)])[ \t]+(.*)$"#)
    private static let fence = TRx(#"^ {0,3}(`{3,}|~{3,})[ \t]*([^`\s]*)[^`]*$"#)
    private static let imageLine = TRx(#"^!\[([^\]]*)\]\(([^)\s]+)(?:\s+"[^"]*")?\)$"#)
    private static let alertHead = TRx(#"^\[!(NOTE|TIP|IMPORTANT|WARNING|CAUTION)\]\s*(.*)$"#, [.caseInsensitive])
    private static let mediaLine = TRx(#"^(?:MEDIA:|@(?:file|folder|image):)\s*(\S.*)$"#)
    private static let htmlStart = TRx(#"^ {0,3}<(?:/?[A-Za-z][A-Za-z0-9-]*)(?:\s[^>]*)?/?>"#)

    private struct Parser {
        var lines: [String]
        var index = 0
        var out: [WatchRichBlock] = []
        var prose: [String] = []

        init(lines: [String]) { self.lines = lines }

        mutating func flush() {
            defer { prose.removeAll() }
            let text = prose.map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            if !text.contains("\n"), let url = Self.bareURL(text) { out.append(.link(url)); return }
            if !text.contains("\n"), let media = WatchRichText.mediaLine.groups(text), let path = media[1] {
                out.append(.unsupported(kind: Self.mediaKind(path), detail: Self.fileName(path)))
                return
            }
            out.append(.paragraph(text))
        }

        static func bareURL(_ text: String) -> URL? {
            guard text.count <= 300, text.hasPrefix("http://") || text.hasPrefix("https://"),
                  !text.contains(where: \.isWhitespace), let url = URL(string: text), url.host != nil else { return nil }
            return url
        }

        static func fileName(_ path: String) -> String {
            let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: " `\"'"))
            return (trimmed as NSString).lastPathComponent
        }

        static func mediaKind(_ path: String) -> String {
            switch (fileName(path) as NSString).pathExtension.lowercased() {
            case "png", "jpg", "jpeg", "gif", "webp", "heic": return "Image"
            case "mp4", "mov", "m4v": return "Video"
            case "mp3", "m4a", "wav", "aac": return "Audio"
            case "html", "htm": return "Page"
            default: return "File"
            }
        }

        mutating func run() -> [WatchRichBlock] {
            while index < lines.count {
                let line = lines[index]
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty { flush(); index += 1; continue }
                if let open = WatchRichText.fence.groups(line), let marks = open[1] {
                    flush(); fenced(marks: marks, language: open[2] ?? ""); continue
                }
                if trimmed.hasPrefix("$$") || trimmed.hasPrefix("\\["), displayMath(trimmed) { continue }
                if let h = WatchRichText.heading.groups(line), let hashes = h[1] {
                    flush(); out.append(.heading(level: hashes.count, text: h[2] ?? "")); index += 1; continue
                }
                if WatchRichText.rule.test(line) {
                    if prose.count == 1, trimmed.allSatisfy({ $0 == "-" }) {   // "Title\n---": a level-2 heading
                        out.append(.heading(level: 2, text: prose[0].trimmingCharacters(in: .whitespaces))); prose.removeAll()
                    } else { flush(); out.append(.rule) }
                    index += 1
                    continue
                }
                if trimmed.hasPrefix(">") { flush(); quote(); continue }
                if index + 1 < lines.count, line.contains("|"), Self.isDivider(lines[index + 1]), let table = table() {
                    flush(); out.append(.table(table)); continue
                }
                if WatchRichText.item.test(line) { flush(); list(); continue }
                if let img = WatchRichText.imageLine.groups(trimmed) {
                    flush()
                    out.append(.image(alt: img[1] ?? "", url: Self.imageURL(img[2] ?? "")))
                    index += 1
                    continue
                }
                if prose.isEmpty, WatchRichText.htmlStart.test(line) {
                    flush(); html(); continue
                }
                prose.append(line)
                index += 1
            }
            flush()
            return out
        }

        static func imageURL(_ raw: String) -> URL? {
            guard raw.hasPrefix("https://"), let url = URL(string: raw), url.host != nil else { return nil }
            return url
        }

        // MARK: Code

        mutating func fenced(marks: String, language: String) {
            let char = marks.first!
            index += 1
            var body: [String] = []
            var closed = false
            while index < lines.count {
                let t = lines[index].trimmingCharacters(in: .whitespaces)
                if t.count >= marks.count, t.allSatisfy({ $0 == char }) { closed = true; index += 1; break }
                body.append(lines[index])
                index += 1
            }
            let lang = language.lowercased()
            let text = body.joined(separator: "\n")
            if ["mermaid"].contains(lang) { out.append(.unsupported(kind: "Diagram", detail: "Mermaid")); return }
            if ["math", "latex", "tex"].contains(lang) { out.append(.math(text.trimmingCharacters(in: .whitespacesAndNewlines))); return }
            out.append(.code(language: lang.isEmpty ? nil : lang, text: text, complete: closed))
        }

        /// `$$ … $$` or `\[ … \]`, on one line or across lines. False when it never closes (then it is just prose).
        mutating func displayMath(_ first: String) -> Bool {
            let dollars = first.hasPrefix("$$")
            let open = dollars ? "$$" : "\\[", close = dollars ? "$$" : "\\]"
            let afterOpen = String(first.dropFirst(open.count))
            if afterOpen.hasSuffix(close) {
                flush()
                out.append(.math(String(afterOpen.dropLast(close.count)).trimmingCharacters(in: .whitespacesAndNewlines)))
                index += 1
                return true
            }
            var parts = afterOpen.isEmpty ? [] : [afterOpen]
            var cursor = index + 1
            while cursor < lines.count {
                let t = lines[cursor].trimmingCharacters(in: .whitespaces)
                if t.hasSuffix(close) {
                    let rest = String(t.dropLast(close.count))
                    if !rest.isEmpty { parts.append(rest) }
                    flush()
                    out.append(.math(parts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)))
                    index = cursor + 1
                    return true
                }
                parts.append(lines[cursor])
                cursor += 1
            }
            return false
        }

        // MARK: Quote

        mutating func quote() {
            var body: [String] = []
            while index < lines.count {
                let t = lines[index].trimmingCharacters(in: .whitespaces)
                guard t.hasPrefix(">") else { break }
                var rest = String(t.dropFirst())
                if rest.hasPrefix(" ") { rest.removeFirst() }
                body.append(rest)
                index += 1
            }
            var label: String?
            if let first = body.first, let alert = WatchRichText.alertHead.groups(first.trimmingCharacters(in: .whitespaces)),
               let kind = alert[1] {
                label = kind.prefix(1).uppercased() + kind.dropFirst().lowercased()
                let tail = alert[2] ?? ""
                body[0] = tail
                if tail.isEmpty { body.removeFirst() }
            }
            let text = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            out.append(.quote(label: label, text: text))
        }

        // MARK: Lists

        mutating func list() {
            var items: [WatchRichListItem] = []
            var counters: [Int: Int] = [:]
            while index < lines.count {
                let line = lines[index]
                if let g = WatchRichText.item.groups(line), let indent = g[1], let mark = g[2], let rest = g[3] {
                    let depth = min(3, Self.width(indent) / 2)
                    counters = counters.filter { $0.key <= depth }
                    var marker = "•"
                    if mark.first!.isNumber {
                        let start = Int(mark.dropLast()) ?? 1
                        let number = counters[depth].map { $0 + 1 } ?? start
                        counters[depth] = number
                        marker = "\(number)."
                    } else {
                        marker = depth == 0 ? "•" : "◦"
                    }
                    var text = rest
                    if text.hasPrefix("[ ] ") { marker = "☐"; text = String(text.dropFirst(4)) }
                    else if text.hasPrefix("[x] ") || text.hasPrefix("[X] ") { marker = "☑"; text = String(text.dropFirst(4)) }
                    items.append(WatchRichListItem(depth: depth, marker: marker, text: text))
                    index += 1
                } else if let last = items.indices.last, !line.trimmingCharacters(in: .whitespaces).isEmpty,
                          Self.width(line.prefix { $0 == " " || $0 == "\t" }) >= 2,
                          !WatchRichText.fence.test(line) {
                    // A wrapped line of the item above.
                    items[last].text += "\n" + line.trimmingCharacters(in: .whitespaces)
                    index += 1
                } else {
                    break
                }
            }
            out.append(.list(items))
        }

        static func width<S: StringProtocol>(_ indent: S) -> Int { indent.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) } }

        // MARK: Tables

        static func isDivider(_ line: String) -> Bool {
            let t = line.trimmingCharacters(in: .whitespaces)
            return t.contains("-") && t.contains("|") && t.allSatisfy { "|-: \t".contains($0) }
        }

        static func cells(_ line: String) -> [String] {
            var t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("|") { t.removeFirst() }
            if t.hasSuffix("|"), !t.hasSuffix("\\|") { t.removeLast() }
            var cells: [String] = []
            var current = ""
            var escaped = false
            var inCode = false
            for char in t {
                if escaped {
                    if char != "|" { current.append("\\") }
                    current.append(char)
                    escaped = false
                    continue
                }
                if char == "\\" { escaped = true; continue }
                if char == "`" { inCode.toggle() }
                if char == "|", !inCode { cells.append(current.trimmingCharacters(in: .whitespaces)); current = ""; continue }
                current.append(char)
            }
            cells.append(current.trimmingCharacters(in: .whitespaces))
            return cells
        }

        mutating func table() -> WatchRichTable? {
            let header = Self.cells(lines[index])
            let divider = Self.cells(lines[index + 1])
            guard header.count == divider.count, header.count >= 1 else { return nil }
            let alignments: [WatchColumnAlignment] = divider.map {
                let left = $0.hasPrefix(":"), right = $0.hasSuffix(":")
                return left && right ? .center : right ? .trailing : .leading
            }
            var rows: [[String]] = []
            var cursor = index + 2
            while cursor < lines.count, lines[cursor].contains("|"), !lines[cursor].trimmingCharacters(in: .whitespaces).isEmpty {
                var row = Self.cells(lines[cursor])
                if row.count > header.count { row = Array(row.prefix(header.count)) }
                while row.count < header.count { row.append("") }
                rows.append(row)
                cursor += 1
            }
            index = cursor
            return WatchRichTable(header: header, rows: rows, alignments: alignments)
        }

        // MARK: HTML

        mutating func html() {
            var body: [String] = []
            while index < lines.count, !lines[index].trimmingCharacters(in: .whitespaces).isEmpty {
                body.append(lines[index]); index += 1
            }
            let plain = body.joined(separator: " ").replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            let words = plain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            out.append(words.isEmpty ? .unsupported(kind: "Page", detail: "HTML") : .paragraph(words))
        }
    }
}
