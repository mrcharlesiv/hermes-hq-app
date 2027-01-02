import Foundation

// What a chat bubble shows of a long message, a table and a code block (#1149 v5). On the wrist a bubble is a short,
// still preview: no sideways scrolling (a nested scroll view took the Digital Crown from the chat), and a tap opens the
// whole thing in a sheet the Crown scrolls. Long messages show their first blocks and "Show more".

nonisolated enum WatchRichPreview {
    /// About how many characters of a message a bubble draws before "Show more" (a few screens on the wrist).
    static let characters = 1_400
    /// At most this many blocks in a bubble.
    static let blocks = 14
    /// A table or code preview stands for about this many characters of the budget.
    static let previewCost = 260

    /// Code: this many lines, each cut at `codeColumns` characters.
    static let codeLineCount = 6
    static let codeColumns = 48
    /// Tables: the header and this many rows, of at most `tableColumns` columns.
    static let tableRows = 3
    static let tableColumns = 3

    /// How much of the budget a block takes.
    static func cost(_ block: WatchRichBlock) -> Int {
        switch block {
        case .heading(_, let text), .paragraph(let text), .quote(_, let text): max(text.count, 20)
        case .list(let items): items.reduce(0) { $0 + max($1.text.count, 12) }
        case .code, .table, .math: previewCost
        case .rule: 4
        case .image, .link, .unsupported: 80
        }
    }

    /// How many of `blocks` a bubble shows: whole blocks while the budget lasts, always at least one.
    static func shownCount(_ blocks: [WatchRichBlock], budget: Int = characters, limit: Int = Self.blocks) -> Int {
        var used = 0
        for (index, block) in blocks.enumerated() {
            if index >= limit { return index }
            used += cost(block)
            if used > budget { return max(index, 1) }
        }
        return blocks.count
    }

    /// The first lines of a code block, each cut short, and how many lines are left out.
    static func codeLines(_ text: String, lines: Int = codeLineCount, columns: Int = codeColumns) -> (lines: [String], more: Int) {
        let all = text.components(separatedBy: "\n")
        let shown = all.prefix(lines).map { line -> String in
            let expanded = line.replacingOccurrences(of: "\t", with: "    ")
            return expanded.count > columns ? String(expanded.prefix(columns - 1)) + "…" : expanded
        }
        return (Array(shown), max(0, all.count - lines))
    }

    /// The header and first rows of a table, at most `columns` wide.
    static func tableCells(_ table: WatchRichTable, rows: Int = tableRows, columns: Int = tableColumns) -> [[String]] {
        ([table.header] + table.rows.prefix(rows)).map { Array($0.prefix(columns)) }
    }

    /// "5 columns · 12 rows" under a table preview that leaves something out; nil when the preview is the whole table.
    static func tableSummary(_ table: WatchRichTable, rows: Int = tableRows, columns: Int = tableColumns) -> String? {
        guard table.rows.count > rows || table.columns > columns else { return nil }
        let cols = table.columns == 1 ? "1 column" : "\(table.columns) columns"
        let lines = table.rows.count == 1 ? "1 row" : "\(table.rows.count) rows"
        return "\(cols) · \(lines)"
    }
}
