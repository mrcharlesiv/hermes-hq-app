import Foundation

// How a table is drawn on a watch (#1149 v4). A phone scrolls a wide table sideways; a watch can't. Up to three
// columns fit side by side in small type. A wider table becomes one small card per row: its first cell is the card's
// title and the other cells follow as "Header: value" lines.

nonisolated struct WatchTableCard: Equatable, Sendable {
    var title: String
    var fields: [Field]

    struct Field: Equatable, Sendable {
        var label: String
        var value: String
    }
}

nonisolated enum WatchTableLayout: Equatable, Sendable {
    /// Columns side by side (1 to 3 of them).
    case grid
    /// One card per row.
    case cards([WatchTableCard])

    static let maxGridColumns = 3

    static func layout(_ table: WatchRichTable) -> WatchTableLayout {
        table.columns <= maxGridColumns ? .grid : .cards(cards(table))
    }

    static func cards(_ table: WatchRichTable) -> [WatchTableCard] {
        table.rows.map { row in
            let title = row.first ?? ""
            var fields: [WatchTableCard.Field] = []
            for (index, cell) in row.enumerated().dropFirst() where !cell.isEmpty {
                fields.append(.init(label: table.header.indices.contains(index) ? table.header[index] : "", value: cell))
            }
            return WatchTableCard(title: title, fields: fields)
        }
    }

    /// The relative width of each column of a grid, from the longest word and the typical text in it: a narrow column
    /// (a number, a day) isn't given as much room as one of sentences. Sums to 1.
    static func columnShares(_ table: WatchRichTable) -> [Double] {
        let weights: [Double] = table.header.indices.map { column in
            let cells = ([table.header[column]] + table.rows.compactMap { $0.indices.contains(column) ? $0[column] : nil })
            let typical = cells.map { Double($0.count) }.reduce(0, +) / Double(max(cells.count, 1))
            let longestWord = cells.flatMap { $0.split(separator: " ") }.map { Double($0.count) }.max() ?? 1
            return min(max(typical, longestWord, 4), 40)
        }
        let total = weights.reduce(0, +)
        return weights.map { $0 / max(total, 1) }
    }
}
