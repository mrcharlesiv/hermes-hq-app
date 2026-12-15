// [all-gateways] D10 and D11 (spec 3x-all-gateways): one set of view settings for a sections page while All Gateways
// is on, saved under the page's own key, seeded once and never moved by a focus change; the shared gateway order that
// a focus no longer reorders; the shared Sort By the unified roster takes; and the All in One List page choice.

import Foundation
import Testing
@testable import HermesHQNative

@MainActor
@Suite(.serialized)
struct AllGatewaysViewSettingsTests {
    private func scratch() -> UserDefaults {
        let name = "allgw-view-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func bot(_ id: String, active: TimeInterval) -> Bot {
        Bot(id: id, name: id.capitalized, role: nil, preview: nil, lastActive: Date(timeIntervalSince1970: active),
            isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil, hidden: false,
            canonicalSessionId: nil, head: nil)
    }

    private func source(_ id: String, bots: [Bot], manual: Bool = false, primary: Bool = false) -> GatewayRosterBuilder.Source {
        .init(accountId: id, title: id, hostAndPort: "\(id).example.com", kind: .standard, tone: .online,
              statusLabel: nil, isPrimary: primary, isHydrating: false, bots: bots, rooms: [], manualOrder: manual)
    }

    // MARK: D10: the shared set

    @Test func theSharedSetIsSeededOnceFromTheFocusedGatewaysSettings() {
        let store = AllGatewaysViewSettings<BotsViewSettings>(page: "bots", defaults: scratch())
        #expect(store.stored == nil)
        var seeds = 0
        let otto = BotsViewSettings(activity: .recent, sort: .manual, pinnedLook: .rows)
        let first = store.current { seeds += 1; return otto }
        #expect(first == otto)
        // Later reads never ask again, whatever the focused gateway's settings are now.
        let second = store.current { seeds += 1; return BotsViewSettings(groupBy: .none) }
        #expect(second == otto)
        #expect(seeds == 1)
        #expect(store.stored == otto)
    }

    @Test func aCrossGatewayFocusLeavesTheSettingsAndTheSectionOrderAlone() {
        let store = AllGatewaysViewSettings<BotsViewSettings>(page: "bots", defaults: scratch())
        let studio = BotsViewSettings(kind: .bots, activity: .active, sort: .recent, groupBy: .none, pinnedLook: .rows,
                                      chatsUnder: .standard)
        store.update(seed: { studio }) { $0.activity = .recent }
        let before = store.current { studio }

        // Focus moves to another gateway, whose own settings differ in every field.
        let lab = BotsViewSettings(kind: .groups, activity: .older, sort: .manual, groupBy: .sections,
                                   pinnedLook: .faces, chatsUnder: .initial)
        #expect(store.current { lab } == before)
        #expect(before.activity == .recent && before.kind == .bots && before.sort == .recent)

        // The saved accounts are most recently used first: the gateway in use moves to the top on a focus.
        var saved: [String] = []
        let ids = ["gw-studio", "gw-lab", "gw-home"]
        saved = GatewaySections.settledOrder(saved: saved, current: ids) ?? saved
        #expect(saved == ids)
        let afterFocus = ["gw-lab", "gw-studio", "gw-home"]
        #expect(GatewaySections.settledOrder(saved: saved, current: afterFocus) == nil)
        #expect(GatewaySections.order(afterFocus, saved: saved) == ids)

        let bots = [bot("otto", active: 10)]
        let roster = GatewayRosterBuilder.build(sources: [source("gw-lab", bots: bots, primary: true),
                                                          source("gw-studio", bots: bots),
                                                          source("gw-home", bots: bots)],
                                                savedOrder: saved, sort: before.sort)
        #expect(roster.orderedAccountIds == ids)
    }

    @Test func aNewGatewayJoinsTheSavedOrderLastWithoutMovingTheOthers() {
        let saved = ["gw-studio", "gw-lab"]
        #expect(GatewaySections.settledOrder(saved: saved, current: ["gw-new", "gw-lab", "gw-studio"])
                == ["gw-studio", "gw-lab", "gw-new"])
    }

    @Test func theSetIsNotSeededBeforeTheFocusedGatewaysStoreExists() {
        let key = AllGatewaysView.key(GatewayPageState.botsPage)
        let kept = UserDefaults.standard.object(forKey: key)
        let keptSeed = BotsView.seed, keptReady = BotsView.seedReady
        defer {
            UserDefaults.standard.set(kept, forKey: key)
            BotsView.seed = keptSeed
            BotsView.seedReady = keptReady
        }
        UserDefaults.standard.removeObject(forKey: key)
        var ready = false
        BotsView.seedReady = { ready }
        BotsView.seed = { BotsViewSettings(sort: ready ? .manual : .recent) }
        // The store isn't there yet: the page reads the seed but does not keep a Recent that isn't the gateway's.
        #expect(BotsView.shared.sort == .recent)
        #expect(BotsView.store.stored == nil)
        ready = true
        #expect(BotsView.shared.sort == .manual, "seeded once the gateway's Sort By is known")
        #expect(BotsView.store.stored?.sort == .manual)
    }

    @Test func theFilterMenuEditsTheSharedSetAndNotTheGatewaysOwn() {
        let keys = [AllGatewaysView.key(GatewayPageState.botsPage), BotGroupBy.key, BotPinnedLook.key, BotChatsPrefs.key]
        let kept = keys.map { UserDefaults.standard.object(forKey: $0) }
        let keptActivity = BotsFilterMemory.activity, keptKind = BotsFilterMemory.kind
        let keptSharing = BotsView.sharing, keptSeed = BotsView.seed
        defer {
            for (key, value) in zip(keys, kept) { UserDefaults.standard.set(value, forKey: key) }
            BotsFilterMemory.activity = keptActivity
            BotsFilterMemory.kind = keptKind
            BotsView.sharing = keptSharing
            BotsView.seed = keptSeed
        }
        UserDefaults.standard.removeObject(forKey: keys[0])
        BotGroupBy.saved = .sections
        BotPinnedLook.saved = .faces
        BotChatsPrefs.all = .initial
        BotsFilterMemory.activity = .all
        BotsFilterMemory.kind = .all

        var seeds = 0
        BotsView.seed = { seeds += 1; return BotsViewSettings(sort: .manual) }
        BotsView.sharing = { true }
        BotsView.activity = .active
        BotsView.kind = .bots
        BotsView.groupBy = .none
        BotsView.pinnedLook = .rows
        BotsView.chatsUnder = .standard
        BotsView.updateShared { $0.sort = .recent }

        let shared = BotsView.store.stored
        #expect(shared == BotsViewSettings(kind: .bots, activity: .active, sort: .recent, groupBy: .none,
                                           pinnedLook: .rows, chatsUnder: .standard))
        #expect(seeds == 1)
        #expect(BotsView.sharedSort == .recent)
        // One-gateway mode's settings are untouched.
        #expect(BotGroupBy.saved == .sections)
        #expect(BotPinnedLook.saved == .faces)
        #expect(BotChatsPrefs.all == .initial)
        #expect(BotsFilterMemory.activity == .all)
        #expect(BotsFilterMemory.kind == .all)

        // One gateway again: today's places, and the shared set stays as it was for next time.
        BotsView.sharing = { false }
        #expect(BotsView.sharedSort == nil)
        #expect(BotsView.groupBy == .sections)
        BotsView.pinnedLook = .rows
        #expect(BotPinnedLook.saved == .rows)
        #expect(BotsView.store.stored == shared)
    }

    @Test func aSetSavedByANewerBuildKeepsWhatThisOneKnows() throws {
        let data = Data(#"{"show":"bots","sortWord":"manual","pinnedWord":"tiles","futureField":1}"#.utf8)
        let decoded = try JSONDecoder().decode(BotsViewSettings.self, from: data)
        #expect(decoded.kind == .bots)
        #expect(decoded.sort == .manual)
        #expect(decoded.pinnedLook == .faces)   // an unknown look falls back
        #expect(decoded.activity == .all)
    }

    // MARK: D10: the unified roster takes the shared Sort By

    @Test func theSharedSortByOrdersEveryGatewaysSection() {
        // Incoming order is each gateway's own (its manual order when it has one).
        let bots = [bot("otto", active: 10), bot("ivy", active: 30), bot("wren", active: 20)]
        let sources = [source("gw-one", bots: bots, manual: true, primary: true), source("gw-two", bots: bots)]
        let recency = ["ivy", "wren", "otto"], incoming = ["otto", "ivy", "wren"]

        let own = GatewayRosterBuilder.build(sources: sources, savedOrder: [])
        #expect(own.gateways.map { $0.bots.map(\.bot.id) } == [incoming, recency])

        let recent = GatewayRosterBuilder.build(sources: sources, savedOrder: [], sort: .recent)
        #expect(recent.gateways.map { $0.bots.map(\.bot.id) } == [recency, recency])

        // Manual: each section keeps its own gateway's order (D10's one exception); a gateway with no order of its own
        // keeps the one it showed (recent first), not the arrival order.
        let manual = GatewayRosterBuilder.build(sources: sources, savedOrder: [], sort: .manual)
        #expect(manual.gateways.map { $0.bots.map(\.bot.id) } == [incoming, recency])
        let manualSections = GatewayRosterBuilder.build(sources: sources, savedOrder: [], sort: .manual, groupBy: .sections)
        #expect(manualSections.gateways.map { $0.bots.map(\.bot.id) } == [incoming, recency])

        // Group By › None lists by activity even under Manual, as the one-gateway list does.
        let none = GatewayRosterBuilder.build(sources: sources, savedOrder: [], sort: .manual, groupBy: BotGroupBy.none)
        #expect(none.gateways.map { $0.bots.map(\.bot.id) } == [recency, recency])
    }

    // MARK: A focus hop keeps the places (phase 1a)

    @Test func aGatewayNeverProbedForKanbanStartsFromTheLastGatewaysAnswer() {
        let account = GatewayAccount(id: "https://home.example.com|kanban-\(UUID().uuidString)", baseURL: URL(string: "https://home.example.com")!,
                                     kind: .password, username: "demo", label: "Home Server")
        let defaults = UserDefaults.standard
        defer { for key in [PagesTabs.overrideKey(account), PagesTabs.availabilityKey(account)] { defaults.removeObject(forKey: key) } }
        // Never probed: the hop keeps the Kanban place the last gateway had, rather than dropping it until the probe.
        #expect(PagesTabs.decision(account) == .absent)
        #expect(PagesTabs.decision(account, unprobed: .on) == .on)
        // Once probed, the gateway's own answer decides.
        defaults.set(KanbanAvailability.absent.rawValue, forKey: PagesTabs.availabilityKey(account))
        #expect(PagesTabs.decision(account, unprobed: .on) == .absent)
        // The person's Kanban Tab choice still wins over the carried answer.
        defaults.removeObject(forKey: PagesTabs.availabilityKey(account))
        defaults.set("on", forKey: PagesTabs.overrideKey(account))
        #expect(PagesTabs.decision(account, unprobed: .absent) == .on)
        defaults.set("off", forKey: PagesTabs.overrideKey(account))
        #expect(PagesTabs.decision(account, unprobed: .on) == .absent)
    }

    // MARK: D11: All in One List

    @Test func allInOneListIsOfferedOnlyByAPageThatDrawsIt() {
        let ids = ["gw-studio", "gw-lab"]
        #expect(GatewayPageFilter(stored: "merged") == .merged)
        #expect(GatewayPageFilter.merged.stored == "merged")
        #expect(GatewayPageFilter.merged.accountId == nil)
        #expect(GatewayPageSelector.items(.sections, gateways: ids, mergedList: true)
                == [.all, .merged, .gateway("gw-studio"), .gateway("gw-lab")])
        #expect(GatewayPageSelector.items(.sections, gateways: ids) == [.all, .gateway("gw-studio"), .gateway("gw-lab")])
        // A one-gateway page never gets it.
        #expect(GatewayPageSelector.items(.single, gateways: ids, mergedList: true) == [.gateway("gw-studio"), .gateway("gw-lab")])
        #expect(GatewayPageSelector.checked(.sections, filter: .merged, shown: nil, gateways: ids, mergedList: true) == .merged)
        // Saved on a page that doesn't draw it: the page shows its sections.
        #expect(GatewayPageSelector.checked(.sections, filter: .merged, shown: nil, gateways: ids) == .all)
        #expect(GatewayPageFilter.merged.resolved(among: ids) == .all)
    }
}
