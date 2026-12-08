// [sidebar-separators] The Mac's sidebar places as one list (Settings › Tabs' order) with separators the user adds,
// moves and removes as any place. The 2026-11-22 divider (a fixed line between the main places and the pages added
// later, with moves kept on their own side) read as a second list with rules of its own; a separator is now an entry
// of the list, where the user puts it.
//
// The places stay in `TabOrder` (the iPhone's and iPad's bar reads them as before); each separator is stored as the
// key of the place it follows ("" for the top), so neither the bar nor an older build ever sees one.

import Foundation

/// A sidebar entry: a place (`TabChoice`) or the `n`th separator from the top.
nonisolated enum SidebarEntry: Hashable, Sendable {
    case place(TabChoice)
    case separator(Int)

    var place: TabChoice? {
        if case .place(let choice) = self { return choice }
        return nil
    }

    var isSeparator: Bool { place == nil }

    var key: String {
        switch self {
        case .place(let choice): choice.key
        case .separator(let index): "separator.\(index)"
        }
    }
}

nonisolated enum SidebarLayout {
    /// Each separator as the key of the place before it ("" at the top), top to bottom. Absent until the first read on
    /// a Mac, which carries over where the 2026-11-22 divider stood (`migrated`).
    static let key = "hqn.sidebarSeparators"
    static let separatorTitle = "Separator"
    static let separatorSymbol = "minus"

    // MARK: Stored

    /// The entries the sidebar shows, in order.
    static var entries: [SidebarEntry] {
        get { entries(in: .standard) }
        set { if set(newValue, in: .standard) { NotificationCenter.default.post(name: TabOrder.didChange, object: nil) } }
    }

    static func entries(in defaults: UserDefaults) -> [SidebarEntry] {
        entries(tabs: TabOrder.tabs(in: defaults), anchors: anchors(in: defaults) ?? [])
    }

    /// Stores the places' order in `TabOrder` and the separators beside it; answers whether anything changed.
    @discardableResult
    static func set(_ entries: [SidebarEntry], in defaults: UserDefaults) -> Bool {
        let before = self.entries(in: defaults)
        let (tabs, anchors) = split(entries)
        TabOrder.set(tabs, in: defaults)
        defaults.set(anchors, forKey: key)
        return self.entries(in: defaults) != before
    }

    static func anchors(in defaults: UserDefaults) -> [String]? {
        defaults.array(forKey: key).map { $0.compactMap { $0 as? String } }
    }

    // MARK: Building and splitting

    /// `tabs` with the separators put back after their places. A separator whose place has left the list is dropped
    /// (`removing` moves it to the place before first, so that is only a place lost some other way).
    static func entries(tabs: [TabChoice], anchors: [String]) -> [SidebarEntry] {
        var out: [SidebarEntry] = []
        var count = 0
        func separators(after anchor: String) {
            for stored in anchors where stored == anchor {
                out.append(.separator(count))
                count += 1
            }
        }
        separators(after: "")
        for tab in tabs {
            out.append(.place(tab))
            separators(after: tab.key)
        }
        return out
    }

    static func split(_ entries: [SidebarEntry]) -> (tabs: [TabChoice], anchors: [String]) {
        var tabs: [TabChoice] = []
        var anchors: [String] = []
        var last = ""
        for entry in entries {
            if let place = entry.place {
                tabs.append(place)
                last = place.key
            } else {
                anchors.append(last)
            }
        }
        return (tabs, anchors)
    }

    /// The separators numbered again top to bottom (after a move or an insert, `separator(n)` is the nth again).
    static func renumbered(_ entries: [SidebarEntry]) -> [SidebarEntry] {
        let (tabs, anchors) = split(entries)
        return self.entries(tabs: tabs, anchors: anchors)
    }

    // MARK: Changes (pure, for `SidebarEditing` and Settings › Tabs)

    static func adding(_ choice: TabChoice, to entries: [SidebarEntry]) -> [SidebarEntry] {
        guard !entries.contains(.place(choice)) else { return entries }
        return entries + [.place(choice)]
    }

    static func addingSeparator(to entries: [SidebarEntry]) -> [SidebarEntry] {
        renumbered(entries + [.separator(Int.max)])
    }

    /// `entry` taken out; a separator after a removed place stays where it was, after the place before it.
    static func removing(_ entry: SidebarEntry, from entries: [SidebarEntry]) -> [SidebarEntry] {
        renumbered(entries.filter { $0 != entry })
    }

    /// Whether `entry` has a shown neighbour `step` rows away (-1 up, +1 down). `shown` says which entries have a row
    /// (Bots has none while the bots are in the sidebar; a page this gateway lacks has none either).
    static func canMove(_ entry: SidebarEntry, by step: Int, in entries: [SidebarEntry], shown: (SidebarEntry) -> Bool) -> Bool {
        let rows = entries.filter(shown)
        guard let index = rows.firstIndex(of: entry) else { return false }
        return rows.indices.contains(index + step)
    }

    /// `entry` one shown row up or down, past any entry without a row.
    static func moving(_ entry: SidebarEntry, by step: Int, in entries: [SidebarEntry], shown: (SidebarEntry) -> Bool) -> [SidebarEntry] {
        let rows = entries.filter(shown)
        guard let index = rows.firstIndex(of: entry), rows.indices.contains(index + step) else { return entries }
        return placing(entry, beside: rows[index + step], after: step > 0, in: entries)
    }

    /// `entry` dropped above `target`, or after the last shown row (nil).
    static func moving(_ entry: SidebarEntry, before target: SidebarEntry?, in entries: [SidebarEntry], shown: (SidebarEntry) -> Bool) -> [SidebarEntry] {
        guard target != entry else { return entries }
        if let target { return placing(entry, beside: target, after: false, in: entries) }
        guard let last = entries.filter(shown).last, last != entry else { return entries }
        return placing(entry, beside: last, after: true, in: entries)
    }

    private static func placing(_ entry: SidebarEntry, beside neighbour: SidebarEntry, after: Bool, in entries: [SidebarEntry]) -> [SidebarEntry] {
        var next = entries
        guard let from = next.firstIndex(of: entry) else { return entries }
        next.remove(at: from)
        guard let at = next.firstIndex(of: neighbour) else { return entries }
        next.insert(entry, at: after ? at + 1 : at)
        return renumbered(next)
    }

    // MARK: The old divider

    /// What a Mac stored before separators: the places in the order the sidebar drew them (main places first, the
    /// pages added later after them, whatever order Settings › Tabs had saved) and one separator where the divider
    /// was, after the last main place, while a main place with a row stood over a page. `botsHaveRow`: Bots is a row
    /// (the bots are not listed in the sidebar), so it counts as a main place above the line.
    static func migrated(tabs: [TabChoice], botsHaveRow: Bool) -> (tabs: [TabChoice], anchors: [String]) {
        let mains = tabs.filter { $0.addedPageID == nil }
        let pages = tabs.filter { $0.addedPageID != nil }
        let mainWithRow = mains.contains { $0 != .main(.bots) || botsHaveRow }
        guard mainWithRow, !pages.isEmpty, let last = mains.last else { return (mains + pages, []) }
        return (mains + pages, [last.key])
    }

    /// Carries the old divider over once (the key absent): after it, separators are only what the user adds.
    static func migrateIfNeeded(in defaults: UserDefaults, botsHaveRow: Bool) {
        guard anchors(in: defaults) == nil else { return }
        let (tabs, anchors) = migrated(tabs: TabOrder.tabs(in: defaults), botsHaveRow: botsHaveRow)
        TabOrder.set(tabs, in: defaults)
        defaults.set(anchors, forKey: key)
    }
}

private extension TabChoice {
    /// The page's id, nil for a main place.
    nonisolated var addedPageID: String? {
        if case .page(let id) = self { return id }
        return nil
    }
}
