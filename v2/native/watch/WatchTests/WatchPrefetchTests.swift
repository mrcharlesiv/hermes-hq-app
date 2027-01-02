import Foundation
import Testing
@testable import HermesWatch

// Prefetch (#1149 perf): the newest page of the chat the carousel rests on is read ahead, within limits.
// Made-up gateways, sessions and messages only.

private let sessions = ["otto": cacheSession, "ivy": "20260101_090000_aa0002", "wren": "20260101_090000_aa0003",
                        "juno": "20260101_090000_aa0004", "herald": "20260101_090000_aa0005"]

private func account() -> WatchAccount {
    cacheAccount(bots: ["otto", "ivy", "wren", "juno", "herald"].map { WatchRosterBot(profile: $0, name: $0.capitalized, session: sessions[$0]) })
}

@MainActor private func gateway() -> CacheStubGateway {
    let gateway = CacheStubGateway()
    for (profile, session) in sessions {
        gateway.set("/api/sessions/\(session)/messages", cachePage(1...6, session: session))
        _ = profile
    }
    return gateway
}

@Suite("Watch chat prefetch") @MainActor struct WatchPrefetchTests {
    @Test func aPrefetchedChatOpensWithItsMessagesAlreadyThere() async {
        let gateway = gateway()
        let source = cacheSource(gateway, account: account())
        source.prefetch("ivy")
        await cacheEventually { source.prefetchCompleted == 1 }
        #expect(gateway.count(prefix: "/api/sessions/\(sessions["ivy"]!)/messages") == 1)
        gateway.hold(true)   // the gateway is silent from here on
        source.open("ivy")
        #expect(source.messages(in: "ivy").count == 6)
        #expect(source.history(in: "ivy") != .loading)
    }

    @Test func aBotIsPrefetchedAtMostOnceAMinute() async {
        let gateway = gateway()
        let source = cacheSource(gateway, account: account())
        source.prefetch("otto")
        await cacheEventually { source.prefetchCompleted == 1 }
        source.prefetch("otto")
        source.prefetch("otto")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.prefetchRequests == 1)
        source.prefetchGap = .zero   // a minute later
        source.prefetch("otto")
        await cacheEventually { source.prefetchCompleted == 2 }
        #expect(source.prefetchRequests == 2)
    }

    @Test func oneAtATimeAndNoMoreThanThreeWaiting() async {
        let gateway = gateway()
        gateway.hold(true)
        let source = cacheSource(gateway, account: account())
        for bot in ["otto", "ivy", "wren", "juno", "herald"] { source.prefetch(bot) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(gateway.mostInFlight == 1)
        gateway.hold(false)
        await cacheEventually { source.prefetchCompleted == 3 }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.prefetchCompleted == 3 && source.prefetchRequests == 3 && gateway.mostInFlight == 1)
        // The two that did not fit are asked for again later, as the carousel rests on them.
        source.prefetch("juno")
        await cacheEventually { source.prefetchCompleted == 4 }
        #expect(source.prefetchCompleted == 4)
    }

    @Test func nothingIsReadWithTheAppAwayOnAMeteredLinkOrForTheOpenChat() async {
        let gateway = gateway()
        let source = cacheSource(gateway, account: account())
        source.isActive = { false }
        source.prefetch("otto")
        source.isActive = { true }
        source.allowsPrefetch = { false }
        source.prefetch("otto")
        source.allowsPrefetch = { true }
        source.open("ivy")
        await cacheEventually { source.history(in: "ivy") != .loading }
        let before = gateway.paths.count
        source.prefetch("ivy")     // on screen already
        source.prefetch("nobody")  // no Bot Chat
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.prefetchRequests == 0)
        #expect(gateway.paths.count == before)
        #expect(!gateway.paths.contains { $0.hasPrefix("/api/sessions/\(cacheSession)") })
    }

    @Test func aPrefetchDoesNotTouchTheChatAlreadyOpenMeanwhile() async {
        let gateway = gateway()
        gateway.hold(true)
        let source = cacheSource(gateway, account: account())
        source.prefetch("otto")
        try? await Task.sleep(for: .milliseconds(50))
        source.open("otto")   // the tap came before the answer
        gateway.set("/api/sessions/\(cacheSession)/messages", cachePage(1...8))
        gateway.hold(false)
        await cacheEventually { source.messages(in: "otto").count == 8 }
        #expect(source.messages(in: "otto").count == 8)
        #expect(Set(source.messages(in: "otto").map(\.id)).count == 8)
    }

    @Test func theStoreHandsTheCarouselsBotOnToTheSource() async {
        let gateway = gateway()
        var made: LiveWatchConversationSource?
        let defaults = UserDefaults(suiteName: "WatchPrefetchTests-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: {
            let source = cacheSource(gateway, account: $0)
            made = source
            return source
        })
        store.take(WatchHandoff(current: "acct-1", accounts: [account()]))
        let bot = try! #require(store.bots.first { $0.id == "wren" })
        store.prefetch(bot)
        await cacheEventually { made?.prefetchCompleted == 1 }
        #expect(gateway.count(prefix: "/api/sessions/\(sessions["wren"]!)/messages") == 1)
    }
}
