// [all-gateways] The shared gateway sections (spec 3x-all-gateways §3) and the page selector's rules (§2): one order
// for every page (D1), folds per page (D2), a page's own filter (D3), a header and one row for a gateway that can't
// list anything (D9), and the owner's selector table.

import Foundation
import Testing
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct GatewaySectionsTests {
    private func meta(_ id: String, _ title: String, status: String? = nil, tone: GatewayConnectionTone = .online,
                      primary: Bool = false, count: Int = 2) -> GatewaySectionMeta {
        GatewaySectionMeta(accountId: id, title: title, hostAndPort: "\(id).example.com", kind: .standard, tone: tone,
                           statusLabel: status, isPrimary: primary, isHydrating: false, itemCount: count)
    }

    private func defaults() -> UserDefaults {
        let name = "q.gatewaySections.\(UUID().uuidString)"
        let made = UserDefaults(suiteName: name)!
        made.removePersistentDomain(forName: name)
        return made
    }

    private var metas: [GatewaySectionMeta] {
        [meta("gw-studio", "Mac Studio", primary: true), meta("gw-home", "Home Server"), meta("gw-cloud", "Cloud", status: "Sleeping", tone: .offline)]
    }

    @Test func sectionsFollowTheSharedOrderWithNewGatewaysLast() {
        let sections = GatewaySections.build(metas, savedOrder: ["gw-cloud", "gw-studio"], collapsed: [], filter: .all)
        #expect(sections.map(\.id) == ["gw-cloud", "gw-studio", "gw-home"])
        #expect(sections.map(\.canMoveUp) == [false, true, true])
        #expect(sections.map(\.canMoveDown) == [true, true, false])
    }

    @Test func aPageFilteredToOneGatewayShowsItsSectionButMovesInTheWholeOrder() {
        let sections = GatewaySections.build(metas, savedOrder: [], collapsed: [], filter: .gateway("gw-home"))
        #expect(sections.map(\.id) == ["gw-home"])
        // Move Up / Move Down say what every other page will do: Home Server sits between the two others.
        #expect(sections[0].canMoveUp && sections[0].canMoveDown)
    }

    @Test func aFilterOnAGatewayNoLongerSavedShowsThemAll() {
        let sections = GatewaySections.build(metas, savedOrder: [], collapsed: [], filter: .gateway("gw-gone"))
        #expect(sections.count == 3)
        #expect(GatewayPageFilter.gateway("gw-gone").resolved(among: ["gw-home"]) == .all)
        #expect(GatewayPageFilter(stored: nil) == .all)
        #expect(GatewayPageFilter(stored: "all") == .all)
        #expect(GatewayPageFilter(stored: "gw-home") == .gateway("gw-home"))
    }

    @Test func aGatewayThatCantListKeepsItsHeaderAndOneRowToActOn() {
        let sections = GatewaySections.build([
            meta("a", "Offline One", status: "Offline", tone: .offline, count: 0),
            meta("b", "Signed Out One", status: "Signed Out", tone: .offline, count: 0),
            meta("c", "Sleeping One", status: "Sleeping", tone: .offline, count: 0),
            meta("d", "Connecting One", status: "Connecting…", tone: .pending, count: 0),
            meta("e", "Ready One"),
        ], savedOrder: [], collapsed: ["a"], filter: .all)
        #expect(sections.map(\.action) == [.reconnect, .signIn, .wake, .connecting, nil])
        #expect(sections[0].isCollapsed)
        #expect(sections[3].action?.isActionable == false)
        #expect(sections[1].action?.title == "Sign In Again…")
        #expect(sections[0].spokenLabel() == "Offline One, Offline, 0 items, collapsed")
        #expect(sections[4].spokenLabel(count: 1) == "Ready One, 1 item")
    }

    @Test func movingUpDownAndOntoAnotherHeaderChangesTheOneSharedOrder() {
        let visible = ["gw-studio", "gw-home", "gw-cloud"]
        #expect(GatewaySections.moving("gw-cloud", by: -1, saved: [], visible: visible) == ["gw-studio", "gw-cloud", "gw-home"])
        #expect(GatewaySections.moving("gw-studio", by: 1, saved: [], visible: visible) == ["gw-home", "gw-studio", "gw-cloud"])
        #expect(GatewaySections.moving("gw-cloud", to: "gw-studio", saved: [], visible: visible).first == "gw-cloud")
    }

    @Test func foldsAreSavedPerPageAndBotsKeepsItsOldKey() {
        let store = defaults()
        let bots = GatewayPageState(page: GatewayPageState.botsPage, defaults: store)
        let tasks = GatewayPageState(page: "tasks", defaults: store)
        #expect(bots.collapsedKey == "hqn.gatewayGroups.collapsed")
        #expect(tasks.collapsedKey == "hqn.gatewayGroups.collapsed.tasks")
        tasks.toggleCollapsed("gw-home")
        #expect(tasks.collapsed == ["gw-home"])
        #expect(bots.collapsed.isEmpty, "D2: folding on Tasks leaves Bots open")
        bots.setCollapsed("gw-cloud", true)
        #expect(store.stringArray(forKey: "hqn.gatewayGroups.collapsed") == ["gw-cloud"])
        #expect(tasks.collapsed == ["gw-home"])
    }

    @Test func aPagesFilterIsItsOwnAndSaysSo() async {
        let store = defaults()
        let tasks = GatewayPageState(page: "tasks", defaults: store)
        let tiles = GatewayPageState(page: "tiles", defaults: store)
        var heard: [String] = []
        let watch = NotificationCenter.default.addObserver(forName: GatewayPageState.didChange, object: nil, queue: nil) { note in
            if let page = note.object as? String { MainActor.assumeIsolated { heard.append(page) } }
        }
        defer { NotificationCenter.default.removeObserver(watch) }
        tasks.setFilter(.gateway("gw-home"))
        tasks.setFilter(.gateway("gw-home"))   // no change, no note
        #expect(tasks.filter == .gateway("gw-home"))
        #expect(tiles.filter == .all, "D3: one page's choice is that page's only")
        tasks.setFilter(.all)
        #expect(store.object(forKey: tasks.filterKey) == nil)
        #expect(heard == ["tasks", "tasks"])
    }

    // MARK: The owner's selector table (spec 3x-all-gateways §2)

    @Test func noPageSelectorInOneGatewayMode() {
        #expect(GatewayPageSelector.isShown(allGatewaysInEffect: false) == false)
        #expect(GatewayPageSelector.isShown(allGatewaysInEffect: true))
    }

    @Test func onlyASectionsPageHasASelectorInPhaseOne() {
        #expect(GatewayPageSelector.isShown(.sections, allGatewaysInEffect: true))
        #expect(!GatewayPageSelector.isShown(.single, allGatewaysInEffect: true), "a one-gateway page keeps the switcher")
        #expect(!GatewayPageSelector.isShown(.sections, allGatewaysInEffect: false))
    }

    @Test func aSectionsPageOffersAllGatewaysThenEachGateway() {
        let items = GatewayPageSelector.items(.sections, gateways: ["gw-studio", "gw-home"])
        #expect(items == [.all, .gateway("gw-studio"), .gateway("gw-home")])
        #expect(GatewayPageSelector.checked(.sections, filter: .all, shown: "gw-studio", gateways: ["gw-studio", "gw-home"]) == .all)
        #expect(GatewayPageSelector.checked(.sections, filter: .gateway("gw-home"), shown: "gw-studio",
                                            gateways: ["gw-studio", "gw-home"]) == .gateway("gw-home"))
    }

    @Test func aOneGatewayPageOffersOnlyTheGatewaysAndChecksTheOneItShows() {
        let items = GatewayPageSelector.items(.single, gateways: ["gw-studio", "gw-home"])
        #expect(items == [.gateway("gw-studio"), .gateway("gw-home")])
        #expect(!items.contains(.all))
        #expect(GatewayPageSelector.checked(.single, filter: .all, shown: "gw-home", gateways: ["gw-studio", "gw-home"]) == .gateway("gw-home"))
    }

    // MARK: A page filtered to one gateway (D3)

    @Test func theRosterFilteredToOneGatewayKeepsOnlyItsRows() {
        let pinned = Bot(id: "default", name: "Hermes", preview: nil, lastActive: nil, isWorking: false, unread: false, pinned: true, hidden: false)
        let otto = Bot(id: "otto", name: "Otto", preview: nil, lastActive: nil, isWorking: false, unread: false, pinned: false, hidden: false)
        let wren = Bot(id: "wren", name: "Wren", preview: nil, lastActive: nil, isWorking: false, unread: false, pinned: false, hidden: false)
        let studio = GatewayRosterBuilder.Source(accountId: "gw-studio", title: "Mac Studio", hostAndPort: "studio.example.com",
                                                 kind: .standard, tone: .online, statusLabel: nil, isPrimary: true,
                                                 isHydrating: false, bots: [pinned, otto], rooms: [])
        let home = GatewayRosterBuilder.Source(accountId: "gw-home", title: "Home Server", hostAndPort: "home.example.com",
                                               kind: .standard, tone: .online, statusLabel: nil, isPrimary: false,
                                               isHydrating: false, bots: [pinned, wren], rooms: [])
        let roster = GatewayRosterBuilder.build(sources: [studio, home], savedOrder: [])
        #expect(roster.filtered(to: .all) == roster)
        let one = roster.filtered(to: .gateway("gw-home"))
        #expect(one.gateways.map(\.meta.accountId) == ["gw-home"])
        #expect(one.pinnedBots.map(\.accountId) == ["gw-home"])
        #expect(one.gateways[0].bots.map(\.bot.id) == ["wren"])
        #expect(one.botsByWireKey.count == roster.botsByWireKey.count, "an open chat on the other gateway still resolves")
        #expect(roster.filtered(to: .gateway("gw-gone")) == roster)
    }
}
