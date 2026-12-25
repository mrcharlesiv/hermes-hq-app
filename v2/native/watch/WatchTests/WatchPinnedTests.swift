import Foundation
import Testing
@testable import HermesWatch

// #1149 v8: pinned bots are first in both views, whatever the sort, in the iPhone's order of the pins; the small pin shows
// for them only. Made-up bots only.

@Suite("Watch pinned bots") @MainActor struct WatchPinnedTests {
    private func makeStore(_ handoff: WatchHandoff) -> WatchStore {
        let defaults = UserDefaults(suiteName: "WatchPinned-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
            LiveWatchConversationSource(account: account, relay: RosterAcceptedRelay(), fetch: { _ in throw URLError(.notConnectedToInternet) })
        })
        var fixture = handoff
        for i in fixture.accounts.indices {
            for j in fixture.accounts[i].bots.indices { fixture.accounts[i].bots[j].session = "demo-" + fixture.accounts[i].bots[j].profile }
        }
        store.take(fixture)
        return store
    }

    private func handoff(sort: String?, groupBy: String? = nil) -> WatchHandoff {
        // The iPhone's order as sent: Manual leaves the pins scattered, Recent has them first already.
        let bots = [
            WatchRosterBot(profile: "otto", name: "Otto", lastActive: 90, section: "Work"),
            WatchRosterBot(profile: "wren", name: "Wren", pinned: true, lastActive: 10),
            WatchRosterBot(profile: "ivy", name: "Ivy", lastActive: 50, section: "Home"),
            WatchRosterBot(profile: "juno", name: "Juno", pinned: true, lastActive: 70),
        ]
        return WatchHandoff(current: "a", accounts: [WatchAccount(id: "a", label: "Demo", url: "https://a.example.com", bearer: "x",
                                                                  bots: bots, rosterKnown: true, sort: sort)], groupBy: groupBy)
    }

    @Test func pinnedAreFirstUnderManualAndRecentAndWithNoSort() {
        #expect(makeStore(handoff(sort: "manual")).bots.map(\.id) == ["wren", "juno", "otto", "ivy"])
        #expect(makeStore(handoff(sort: "recent")).bots.map(\.id) == ["wren", "juno", "otto", "ivy"])
        #expect(makeStore(handoff(sort: nil)).bots.map(\.id) == ["wren", "juno", "otto", "ivy"])
    }

    @Test func aMessageHereNeverMovesAPinnedBotAndNeverAboveOne() async {
        let store = makeStore(handoff(sort: "recent"))
        store.send("Hello", in: "ivy")
        await cacheEventually { store.bots.map(\.id) == ["wren", "juno", "ivy", "otto"] }
        #expect(store.bots.map(\.id) == ["wren", "juno", "ivy", "otto"])
    }

    @Test func theListUnderNoneHasThePinsOnTopWithoutAHeader() {
        let blocks = WatchBotGroups.blocks(makeStore(handoff(sort: "manual")).bots, groupBy: .none)
        #expect(blocks.count == 1 && blocks[0].title == nil && blocks[0].bots.map(\.id) == ["wren", "juno", "otto", "ivy"])
    }

    @Test func theListUnderSectionsHasPinnedFirstThenTheSections() {
        let blocks = WatchBotGroups.blocks(makeStore(handoff(sort: "manual", groupBy: "sections")).bots, groupBy: .sections)
        #expect(blocks.map(\.title) == ["Pinned", "Work", "Home"])
        #expect(blocks.map { $0.bots.map(\.id) } == [["wren", "juno"], ["otto"], ["ivy"]])
    }

    @Test func allGatewaysPutsEveryGatewaysPinsFirstThenEachGroup() {
        var first = handoff(sort: "manual")
        let other = WatchAccount(id: "b", label: "Lab", url: "https://b.example.com", bearer: "y", bots: [
            WatchRosterBot(profile: "herald", name: "Herald", lastActive: 5),
            WatchRosterBot(profile: "ivy", name: "Ivy", pinned: true, lastActive: 1)], rosterKnown: true, sort: "manual")
        first.accounts.append(other)
        first.allGateways = true
        let store = makeStore(first)
        #expect(store.isAllGateways)
        #expect(store.bots.map(\.profile) == ["wren", "juno", "ivy", "otto", "ivy", "herald"])
        #expect(store.bots.map(\.pinned) == [true, true, true, false, false, false])
    }

    @Test func thePinShowsForPinnedBotsOnlyAndIsSpoken() {
        let store = makeStore(handoff(sort: "recent"))
        #expect(store.bots.map(\.showsPin) == [true, true, false, false])
        #expect(store.bots[0].spokenLabel == "Wren, pinned" && store.bots[2].spokenLabel == "Otto")
    }

    @Test func theStableOrderKeepsEachGroupsOwnOrder() {
        #expect(WatchBotOrder.pinnedFirst(["a", "B", "c", "D"], pinned: { $0 == $0.uppercased() }) == ["B", "D", "a", "c"])
        let entries = [WatchBotOrder.Entry(id: "x", pinned: false, lastActive: 9), WatchBotOrder.Entry(id: "p", pinned: true, lastActive: 1)]
        #expect(WatchBotOrder.arranged(entries, mode: .manual) == ["p", "x"])
    }
}
