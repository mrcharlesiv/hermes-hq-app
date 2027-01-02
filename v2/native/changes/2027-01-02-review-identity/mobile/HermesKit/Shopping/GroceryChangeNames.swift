import Foundation

nonisolated extension ShoppingCards.Order {
    /// The card can regroup its rows. Number ambiguous names in the Bot's original order.
    var changeItemNames: [String] {
        let names = items.map { item in
            let words = item.title.split(whereSeparator: \.isNewline).joined(separator: " ")
            return item.detail.isEmpty ? words : "\(words) (\(item.detail))"
        }
        func numbered(_ index: Int) -> String {
            let group = items[index].group
            let recipe = group.isEmpty || group.rangeOfCharacter(from: .controlCharacters) != nil ? "" : " [\(group)]"
            return "Item \(index + 1) — \(names[index])\(recipe)"
        }
        let counts = Dictionary(grouping: names, by: { $0 })
        let labels = names.indices.map { counts[names[$0]]?.count == 1 ? names[$0] : numbered($0) }
        // A literal title may match a generated label. Number every original row in that case.
        return Set(labels).count == labels.count ? labels : names.indices.map(numbered)
    }
}
