// [all-gateways] The shared "gateway sections" building block (spec 3x-all-gateways §3): what a page that lists every
// gateway shows as its sections, in the one order every page shares (D1), folded per page (D2), filtered per page (D3),
// with a header and one row to act on for a gateway that can't list anything (D9). Pure and UIKit-free; the app's
// header views that draw it come with the pages that take sections (phase 2).

import Foundation

/// What a page shows while All Gateways is on (D3): every gateway in sections, every gateway's items in one list with
/// no sections (D11, only on a page that draws it), or one gateway. The page's own choice: picking it never switches
/// the app's gateway nor turns All Gateways off (the sidebar's foot and Settings do that).
nonisolated enum GatewayPageFilter: Hashable, Sendable {
    case all
    /// D11 "All in One List": one list, each row labelled with its gateway, the page's shared settings applied.
    case merged
    case gateway(String)

    static let allStored = "all"
    static let mergedStored = "merged"

    init(stored: String?) {
        guard let stored, !stored.isEmpty, stored != Self.allStored else { self = .all; return }
        self = stored == Self.mergedStored ? .merged : .gateway(stored)
    }

    var stored: String {
        switch self {
        case .all: Self.allStored
        case .merged: Self.mergedStored
        case .gateway(let id): id
        }
    }

    var accountId: String? {
        if case .gateway(let id) = self { return id }
        return nil
    }

    /// The filter as the page applies it: a gateway no longer saved (or no longer in All Gateways) shows them all, and
    /// so does One List on a page that doesn't draw it.
    func resolved(among ids: [String], mergedList: Bool = false) -> GatewayPageFilter {
        switch self {
        case .all: return .all
        case .merged: return mergedList ? .merged : .all
        case .gateway(let id): return ids.contains(id) ? self : .all
        }
    }
}

/// The one thing to do under a gateway that has nothing to list (D9): its header stays, with this row under it.
nonisolated enum GatewaySectionAction: Hashable, Sendable {
    case signIn
    case wake
    case reconnect
    case connecting

    /// From the header's status word (`SecondaryGatewayStatus.shortLabel`, the primary's connection word).
    init?(statusLabel: String?) {
        switch statusLabel {
        case "Signed Out": self = .signIn
        case "Sleeping": self = .wake
        case "Offline": self = .reconnect
        case "Connecting…": self = .connecting
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .signIn: "Sign In Again…"
        case .wake: "Wake Gateway"
        case .reconnect: "Reconnect"
        case .connecting: "Connecting…"
        }
    }

    var symbol: String {
        switch self {
        case .signIn: "person.badge.key"
        case .wake: "bolt.fill"
        case .reconnect: "arrow.clockwise"
        case .connecting: "ellipsis"
        }
    }

    /// Connecting is said, not offered: the row can't be tapped.
    var isActionable: Bool { self != .connecting }
}

/// One gateway's section on a page: its header and the row to act on when it can't list anything.
nonisolated struct GatewaySection: Hashable, Sendable, Identifiable {
    var meta: GatewaySectionMeta
    var isCollapsed: Bool
    var canMoveUp: Bool
    var canMoveDown: Bool
    /// Set when the gateway is offline, sleeping, signed out or still connecting (D9).
    var action: GatewaySectionAction?

    var id: String { meta.accountId }

    /// The header's spoken line: "Mac Studio, Offline, 3 items, collapsed".
    func spokenLabel(count: Int? = nil) -> String {
        let shown = count ?? meta.itemCount
        let items = shown == 1 ? "1 item" : "\(shown) items"
        return [meta.title, meta.statusLabel, items, isCollapsed ? "collapsed" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

nonisolated enum GatewaySections {
    /// The page's sections: every gateway in the order all pages share (D1, new gateways last in their own order), the
    /// page's folds (D2) and its filter (D3; one gateway or all of them). Move Up / Move Down follow the whole order
    /// even when the page shows one gateway, so its header menu says what the other pages will do.
    static func build(_ metas: [GatewaySectionMeta], savedOrder: [String], collapsed: Set<String>,
                      filter: GatewayPageFilter) -> [GatewaySection] {
        let ids = order(metas.map(\.accountId), saved: savedOrder)
        let byId = Dictionary(metas.map { ($0.accountId, $0) }, uniquingKeysWith: { first, _ in first })
        let applied = filter.resolved(among: ids)
        return ids.enumerated().compactMap { index, id -> GatewaySection? in
            guard let meta = byId[id], applied.accountId == nil || applied.accountId == id else { return nil }
            return GatewaySection(meta: meta,
                                  isCollapsed: collapsed.contains(id),
                                  canMoveUp: ids.count > 1 && index > 0,
                                  canMoveDown: ids.count > 1 && index < ids.count - 1,
                                  action: GatewaySectionAction(statusLabel: meta.statusLabel))
        }
    }

    /// The gateways in the shared order: saved ones first as saved, then new ones in `current`'s order.
    static func order(_ current: [String], saved: [String]) -> [String] {
        GatewayDisambiguation.mergedOrder(saved: saved, current: current)
    }

    /// The order to save when `current` has a gateway the saved order lacks (nil: nothing to save). The saved accounts
    /// are most-recently-used first (`SavedAccounts.select` moves the one in use to the top), so a gateway missing
    /// from the saved order would jump to the top on every focus; once each gateway is saved, a focus moves nothing.
    static func settledOrder(saved: [String], current: [String]) -> [String]? {
        let known = Set(saved)
        guard current.contains(where: { !known.contains($0) }) else { return nil }
        return order(current, saved: saved)
    }

    /// The saved order after a header's Move Up (-1) / Move Down (+1).
    static func moving(_ id: String, by delta: Int, saved: [String], visible: [String]) -> [String] {
        GatewayDisambiguation.reordered(saved: saved, visible: visible, moving: id, by: delta)
    }

    /// The saved order after a header was dragged onto another's place (the Mac).
    static func moving(_ id: String, to target: String, saved: [String], visible: [String]) -> [String] {
        GatewayDisambiguation.reordered(saved: saved, visible: visible, moving: id, to: target)
    }
}

/// One page's own folds (D2) and filter (D3), saved on this device. The order is shared by every page
/// (`GatewayGroupPrefs.order`, D1). The Bots list keeps the folds it always had (`hqn.gatewayGroups.collapsed`).
nonisolated struct GatewayPageState {
    static let didChange = Notification.Name("hqn.gatewayPages.didChange")
    static let botsPage = "bots"
    static let legacyCollapsedKey = "hqn.gatewayGroups.collapsed"

    let page: String
    private let defaults: UserDefaults

    init(page: String, defaults: UserDefaults = .standard) {
        self.page = page
        self.defaults = defaults
    }

    var collapsedKey: String { page == Self.botsPage ? Self.legacyCollapsedKey : "\(Self.legacyCollapsedKey).\(page)" }
    var filterKey: String { "hqn.gatewayPages.filter.\(page)" }

    var collapsed: Set<String> {
        Set(defaults.stringArray(forKey: collapsedKey) ?? [])
    }

    func setCollapsed(_ accountId: String, _ isCollapsed: Bool) {
        var next = collapsed
        if isCollapsed { next.insert(accountId) } else { next.remove(accountId) }
        let sorted = next.sorted()
        guard sorted != (defaults.stringArray(forKey: collapsedKey) ?? []) else { return }
        defaults.set(sorted, forKey: collapsedKey)
        NotificationCenter.default.post(name: Self.didChange, object: page)
    }

    func toggleCollapsed(_ accountId: String) {
        setCollapsed(accountId, !collapsed.contains(accountId))
    }

    var filter: GatewayPageFilter {
        GatewayPageFilter(stored: defaults.string(forKey: filterKey))
    }

    func setFilter(_ filter: GatewayPageFilter) {
        guard filter != self.filter else { return }
        if filter == .all { defaults.removeObject(forKey: filterKey) } else { defaults.set(filter.stored, forKey: filterKey) }
        NotificationCenter.default.post(name: Self.didChange, object: page)
    }
}

/// The page-top gateway selector (the owner's selector table, spec 3x-all-gateways §2). The sidebar's foot and Settings
/// hold the app's mode (All Gateways or one gateway); a page's own selector only exists while All Gateways is on.
nonisolated enum GatewayPageSelector {
    /// A page that lists every gateway in sections (Bots now; Sessions, New Chat, Tasks and Tiles next), or a page that
    /// shows one gateway at a time (Files, Terminal, Kanban, Settings, …; and Sessions until it takes sections).
    enum Kind: Hashable, Sendable {
        case sections
        case single
    }

    enum Item: Hashable, Sendable {
        case all
        /// D11: All in One List, offered only by a page that draws it (`mergedList`).
        case merged
        case gateway(String)
    }

    /// Rule 2: only while All Gateways is in effect (two or more Hermes gateways, a Hermes one in use). One gateway
    /// mode: no selector on any page, at most the gateway's name as a plain line.
    static func isShown(allGatewaysInEffect: Bool) -> Bool { allGatewaysInEffect }

    /// Phase 1: only a sections page has a selector. A one-gateway page's selector would switch the whole app
    /// (D3 says it moves that page's gateway only), so it waits for phase 2; the title stays the gateway switcher.
    static func isShown(_ kind: Kind, allGatewaysInEffect: Bool) -> Bool {
        kind == .sections && isShown(allGatewaysInEffect: allGatewaysInEffect)
    }

    /// Rules 3 and 4: a sections page offers All Gateways (and All in One List when it draws one, D11) and each
    /// gateway; a one-gateway page each gateway only.
    static func items(_ kind: Kind, gateways: [String], mergedList: Bool = false) -> [Item] {
        let each = gateways.map(Item.gateway)
        guard kind == .sections else { return each }
        return (mergedList ? [.all, .merged] : [.all]) + each
    }

    /// The checked item: a sections page's filter; a one-gateway page's gateway (the pages' gateway, D4).
    static func checked(_ kind: Kind, filter: GatewayPageFilter, shown: String?, gateways: [String],
                        mergedList: Bool = false) -> Item? {
        switch kind {
        case .sections:
            switch filter.resolved(among: gateways, mergedList: mergedList) {
            case .all: return .all
            case .merged: return .merged
            case .gateway(let id): return .gateway(id)
            }
        case .single:
            return shown.flatMap { gateways.contains($0) ? Item.gateway($0) : nil }
        }
    }
}

extension UnifiedGatewayRoster {
    /// [all-gateways] The roster as a page filtered to one gateway shows it (D3): that gateway's section, and its own
    /// pinned, hidden and found rows. Lookups by key stay whole (an open chat elsewhere still resolves).
    nonisolated func filtered(to filter: GatewayPageFilter) -> UnifiedGatewayRoster {
        guard let id = filter.resolved(among: orderedAccountIds).accountId else { return self }
        var next = self
        next.gateways = gateways.filter { $0.meta.accountId == id }
        next.pinnedBots = pinnedBots.filter { $0.accountId == id }
        next.pinnedRooms = pinnedRooms.filter { $0.accountId == id }
        next.hiddenBots = hiddenBots.filter { $0.accountId == id }
        next.hiddenRooms = hiddenRooms.filter { $0.accountId == id }
        next.searchBots = searchBots.filter { $0.accountId == id }
        next.searchRooms = searchRooms.filter { $0.accountId == id }
        return next
    }
}

/// [all-gateways] D10: what a sections page's view settings are while All Gateways is on. ONE set for the whole page,
/// saved on this device under the page's own key, never the gateway in use's: focusing another gateway's bot changes
/// nothing on the page. The first read seeds it once from the settings in use then (the focused gateway's); after that
/// the seed is never read again. One-gateway mode keeps each gateway's own settings and never touches this set.
/// Bots uses it now (`BotsViewSettings`); Sessions, Tasks and Tiles take their own `Settings` as they get sections.
nonisolated enum AllGatewaysView {
    static let didChange = Notification.Name("hqn.allGateways.view.didChange")
    static func key(_ page: String) -> String { "hqn.allGateways.view.\(page)" }
}

nonisolated struct AllGatewaysViewSettings<Settings: Codable & Equatable & Sendable> {
    let page: String
    private let defaults: UserDefaults

    init(page: String, defaults: UserDefaults = .standard) {
        self.page = page
        self.defaults = defaults
    }

    var key: String { AllGatewaysView.key(page) }

    /// The saved set; nil before the first read (or if it can no longer be read, so it is seeded again).
    var stored: Settings? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    }

    /// The page's set, seeding it from `seed` (read only when there is no set yet).
    func current(seed: () -> Settings) -> Settings {
        if let stored { return stored }
        let first = seed()
        write(first)
        return first
    }

    /// A change from the page's menu: saved for every gateway's section on the page.
    func update(seed: () -> Settings, _ change: (inout Settings) -> Void) {
        var next = current(seed: seed)
        change(&next)
        guard next != stored else { return }
        write(next)
        NotificationCenter.default.post(name: AllGatewaysView.didChange, object: page)
    }

    private func write(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}
