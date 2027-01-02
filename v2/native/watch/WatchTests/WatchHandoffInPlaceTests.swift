import Foundation
import Testing
@testable import HermesWatch

// A handoff from the iPhone while a chat is open (#1149 perf, D5): the iPhone hands over again whenever a bot says
// something, and the watch must not start over for it. Made-up gateways, sessions and messages only.

private func handoff(_ account: WatchAccount = cacheAccount()) -> WatchHandoff { WatchHandoff(current: account.id, accounts: [account]) }

@MainActor private func store(_ gateway: CacheStubGateway, sources: ((LiveWatchConversationSource) -> Void)? = nil) -> WatchStore {
    let defaults = UserDefaults(suiteName: "WatchHandoffInPlaceTests-\(UUID().uuidString)")!
    return WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
        let source = cacheSource(gateway, account: account)
        sources?(source)
        return source
    })
}

@Suite("Watch handoff while a chat is open") @MainActor struct WatchHandoffInPlaceTests {
    private func opened(_ gateway: CacheStubGateway, sources: ((LiveWatchConversationSource) -> Void)? = nil) async -> WatchStore {
        gateway.set(cacheMessagesPath, cachePage(1...4))
        let store = store(gateway, sources: sources)
        store.take(handoff())
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        return store
    }

    @Test func aHandoffWithTheSameGatewayLeavesTheOpenChatAlone() async {
        let gateway = CacheStubGateway()
        let store = await opened(gateway)
        #expect(store.messages(in: "otto").count == 4)
        // The iPhone sends a handoff whenever a bot says something: a new preview, one more bot.
        let bots = [WatchRosterBot(profile: "otto", name: "Otto", session: cacheSession, preview: "Hello again"),
                    WatchRosterBot(profile: "ivy", name: "Ivy", session: "20260101_090000_aa0009")]
        store.take(handoff(cacheAccount(bots: bots)))
        #expect(store.messages(in: "otto").map(\.text) == ["Message 1", "Message 2", "Message 3", "Message 4"])
        #expect(store.history(in: "otto") != .loading)
        #expect(store.bots.map(\.id).sorted() == ["ivy", "otto"])
        #expect(store.bots.first { $0.id == "otto" }?.preview == "Hello again")
    }

    @Test func noRequestToAuthMeAfterAHandoffOfTheSameGateway() async {
        let gateway = CacheStubGateway()
        let store = await opened(gateway)
        store.take(handoff(cacheAccount(preview: "One")))
        store.take(handoff(cacheAccount(preview: "Two")))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!gateway.paths.contains("/api/auth/me"))
    }

    @Test func aReplyOnItsWayIsNotCancelled() async {
        let gateway = CacheStubGateway()
        let store = await opened(gateway)
        store.send("Anything new?", in: "otto")
        #expect(store.working.contains("otto"))
        store.take(handoff(cacheAccount(preview: "Anything new?")))
        #expect(store.working.contains("otto"))
        // The answer is in the chat a moment later: the same reply follows it to the end.
        gateway.set(cacheMessagesPath, cachePage(1...6))
        await cacheEventually { store.working.isEmpty }
        #expect(store.working.isEmpty)
        #expect(store.messages(in: "otto").contains { $0.text == "Message 6" })
    }

    // Protects: words made for the old Bot Chat never go to the new one, and the old ones are not sent from.
    @Test func aNewBotChatBehindTheOpenChatIsFollowedAndNothingOldIsSentToIt() async {
        let gateway = CacheStubGateway()
        let store = await opened(gateway)
        let owner = store.voiceOwner(in: "otto")
        let next = "20260101_090000_bb0002"
        gateway.set("/api/sessions/\(next)/messages", cachePage(101...102, session: next))
        store.take(handoff(cacheAccount(bots: [WatchRosterBot(profile: "otto", name: "Otto", session: next)])))
        #expect(!store.send("Made for the old chat", in: "otto", owner: owner))
        await cacheEventually { store.messages(in: "otto").first?.text == "Message 101" }
        #expect(store.messages(in: "otto").map(\.text) == ["Message 101", "Message 102"])
    }

    // Protects: another gateway or person never sees or takes the old one's words.
    @Test func anotherGatewayOrAddressStartsAfresh() async {
        let gateway = CacheStubGateway()
        let store = await opened(gateway)
        let owner = store.voiceOwner(in: "otto")
        store.take(handoff(cacheAccount(id: "acct-2")))
        #expect(store.messages(in: "otto").isEmpty)
        #expect(!store.send("Made by the first person", in: "otto", owner: owner))
        let again = await opened(CacheStubGateway())
        again.take(handoff(cacheAccount(url: "https://other.example.com")))
        #expect(again.messages(in: "otto").isEmpty)
    }

    @Test func aNoticeOnScreenGivesWayToTheNewHandoff() async {
        let gateway = CacheStubGateway()
        let store = await opened(gateway)
        store.failed(.signInExpired)
        #expect(store.appState == .signInExpired)
        store.take(handoff(cacheAccount(preview: "Signed in again")))
        #expect(store.appState == .bots)
    }
}
