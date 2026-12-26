import Foundation
import Testing
@testable import HermesWatch

// The order of the bots on the watch (#1149 v5): the iPhone's Sort By (Recent Activity with pins, or Manual), an old
// iPhone that sends none, All Gateways Together, and no bot moving while the carousel is being scrolled. Made-up bots only.

private typealias Entry = WatchBotOrder.Entry
private func entry(_ id: String, pinned: Bool = false, _ last: Double? = nil) -> Entry { Entry(id: id, pinned: pinned, lastActive: last) }

@Suite("Watch bot order") struct WatchBotOrderTests {
    @Test func recentKeepsTheIPhonesOrderWhenTheWatchKnowsNothingNewer() {
        let sent = [entry("pin", pinned: true, 10), entry("ivy", 90), entry("otto", 50), entry("wren", 50)]   // a tie: wren stays below otto
        #expect(WatchBotOrder.arranged(sent, mode: .recent) == ["pin", "ivy", "otto", "wren"])
        #expect(WatchBotOrder.arranged(sent, mode: .recent, activity: ["otto": 40, "ivy": 80]) == ["pin", "ivy", "otto", "wren"])   // older than the iPhone's
    }

    @Test func aMessageHereMovesABotToTheTopOfTheUnpinnedOnes() {
        let sent = [entry("pin", pinned: true, 10), entry("ivy", 90), entry("otto", 50), entry("wren", 20)]
        #expect(WatchBotOrder.arranged(sent, mode: .recent, activity: ["wren": 100]) == ["pin", "wren", "ivy", "otto"])
        // Two of them: the newer one first; a pinned bot never moves, however recent.
        #expect(WatchBotOrder.arranged(sent, mode: .recent, activity: ["otto": 100, "wren": 120, "pin": 500])
                == ["pin", "wren", "otto", "ivy"])
    }

    @Test func manualNeverMovesABot() {
        let sent = [entry("ivy", 10), entry("otto", 90), entry("wren", 50)]
        #expect(WatchBotOrder.arranged(sent, mode: .manual, activity: ["wren": 500]) == ["ivy", "otto", "wren"])
    }

    @Test func anOlderIPhoneWithNoSortLeavesTheOrderAsItWas() {
        let sent = [entry("ivy"), entry("otto"), entry("wren")]
        #expect(WatchBotOrder.arranged(sent, mode: nil, activity: ["wren": 500]) == ["ivy", "otto", "wren"])
        var account = WatchAccount(id: "a", label: "Demo", url: "https://a.example.com",
                                   bots: [WatchRosterBot(profile: "ivy", name: "Ivy"), WatchRosterBot(profile: "otto", name: "Otto")])
        #expect(account.sortMode == nil)
        #expect(account.arrangedProfiles(activity: ["otto": 9]) == ["ivy", "otto"])
        account.sort = "something-newer"                       // a sort this build doesn't know is no sort
        #expect(account.sortMode == nil)
    }

    @Test func theSharedRecencyRuleIsPinnedThenNewestWithTiesInPlace() {
        struct Row { let id: String; let pinned: Bool; let time: Double }
        let rows = [Row(id: "a", pinned: false, time: 5), Row(id: "b", pinned: true, time: 1), Row(id: "c", pinned: false, time: 9),
                    Row(id: "d", pinned: false, time: 5), Row(id: "e", pinned: true, time: 7)]
        #expect(WatchBotOrder.recencySorted(rows, pinned: \.pinned, time: \.time).map(\.id) == ["e", "b", "c", "a", "d"])
    }

    @Test func theNewFieldsSurviveTheWireAndAnOlderPayloadDecodes() throws {
        let sent = WatchAccount(id: "a", label: "Demo", url: "https://a.example.com",
                                bots: [WatchRosterBot(profile: "ivy", name: "Ivy", pinned: true, lastActive: 1_900_000_000)], sort: "manual")
        let back = try #require(WatchHandoff.decode(try WatchHandoff(current: "a", accounts: [sent]).encoded()))
        #expect(back.accounts[0].sortMode == .manual)
        #expect(back.accounts[0].bots[0].pinned == true && back.accounts[0].bots[0].lastActive == 1_900_000_000)
        let old = Data(#"{"version":1,"accounts":[{"id":"a","label":"Demo","url":"https://a.example.com","cookies":[],"overSSH":false,"bots":[{"profile":"ivy","name":"Ivy","unread":false}]}]}"#.utf8)
        let decoded = try #require(WatchHandoff.decode(old))
        #expect(decoded.accounts[0].sort == nil && decoded.accounts[0].bots[0].pinned == nil)
    }
}

private func account(_ id: String, sort: String?, _ bots: [(String, Bool, Double?)]) -> WatchAccount {
    WatchAccount(id: id, label: id.capitalized, url: "https://\(id).example.com", bearer: "access-\(id)",
                 bots: bots.map { WatchRosterBot(profile: $0.0, name: $0.0.capitalized, session: "s-\($0.0)", pinned: $0.1, lastActive: $0.2) },
                 rosterKnown: true, sort: sort)
}

@Suite("Watch order in All Gateways and on screen") @MainActor struct WatchStoreOrderTests {

    private func store(_ handoff: WatchHandoff, now: @escaping () -> Date) -> WatchStore {
        let defaults = UserDefaults(suiteName: "WatchOrderTests-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, now: now, live: { account in
            // The real source (it never reorders by itself), with a gateway that never answers.
            LiveWatchConversationSource(account: account, relay: RosterAcceptedRelay(), fetch: { _ in throw URLError(.notConnectedToInternet) })
        })
        store.take(handoff)
        return store
    }

    private let phone = WatchHandoff(current: "a", accounts: [
        account("a", sort: "recent", [("pin", true, 10), ("ivy", false, 900), ("otto", false, 500), ("wren", false, 100)]),
        account("b", sort: "manual", [("zed", false, 1), ("juno", false, 800), ("otto", false, 400)])])

    @Test func theCarouselFollowsThePhonesOrder() {
        let s = store(phone) { Date(timeIntervalSince1970: 2_000) }
        #expect(s.bots.map(\.id) == ["pin", "ivy", "otto", "wren"])
        s.selectGateway("b")
        #expect(s.bots.map(\.id) == ["zed", "juno", "otto"])                  // Manual: as saved, not by activity
    }

    @Test func allGatewaysKeepsTheGroupsAndEachOnesOwnSort() {
        var handoff = phone
        handoff.allGateways = true
        handoff.gatewayOrder = ["b", "a"]
        let s = store(handoff) { Date(timeIntervalSince1970: 2_000) }
        #expect(s.isAllGateways)
        // v8: a pin is first even over another gateway's group; the rest keeps the groups.
        #expect(s.bots.map(\.profile) == ["pin", "zed", "juno", "otto", "ivy", "otto", "wren"])
        #expect(s.bots.map(\.gateway) == ["a", "b", "b", "b", "a", "a", "a"])
    }

    @Test func aMessageSentHereMovesTheBotWhenTheCarouselStands() async {
        let s = store(phone) { Date(timeIntervalSince1970: 2_000) }
        s.send("hello", in: "wren")
        await cacheEventually { s.bots.map(\.id) == ["pin", "wren", "ivy", "otto"] }
        #expect(s.bots.map(\.id) == ["pin", "wren", "ivy", "otto"])
    }

    @Test func nothingMovesWhileTheCarouselScrollsOrAChatIsOpenUntilItRests() async {
        let s = store(phone) { Date(timeIntervalSince1970: 2_000) }
        s.carouselMoving(true)
        s.send("hello", in: "wren")
        await cacheEventually { !s.messages(in: "wren").isEmpty }
        #expect(s.bots.map(\.id) == ["pin", "ivy", "otto", "wren"])           // a finger is on it
        s.carouselMoving(false)
        #expect(s.bots.map(\.id) == ["pin", "wren", "ivy", "otto"])           // it came to rest: now

        let t = store(phone) { Date(timeIntervalSince1970: 2_000) }
        t.open("otto")                                                         // a chat is open: the list is covered
        t.send("hello", in: "otto")
        await cacheEventually { !t.messages(in: "otto").isEmpty }
        #expect(t.bots.map(\.id) == ["pin", "ivy", "otto", "wren"])
        t.close("otto")
        #expect(t.bots.map(\.id) == ["pin", "otto", "ivy", "wren"])           // back on the list
    }

    @Test func aMessageNotNewerThanThePhonesDoesNotMoveAnything() {
        let s = store(phone) { Date(timeIntervalSince1970: 50) }               // the watch's clock is behind
        s.send("hello", in: "wren")
        #expect(s.bots.map(\.id) == ["pin", "ivy", "otto", "wren"])
    }

    @Test func manualAndOldPhonesIgnoreLocalActivity() {
        var old = phone
        old.accounts[0].sort = nil
        let s = store(old) { Date(timeIntervalSince1970: 2_000) }
        s.send("hello", in: "wren")
        #expect(s.bots.map(\.id) == ["pin", "ivy", "otto", "wren"])
        s.selectGateway("b")
        s.send("hello", in: "otto")
        #expect(s.bots.map(\.id) == ["zed", "juno", "otto"])
    }
}
