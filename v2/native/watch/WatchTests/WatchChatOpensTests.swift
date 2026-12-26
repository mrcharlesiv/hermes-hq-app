import Foundation
import Testing
@testable import HermesWatch

// Opening a bot's chat shows that bot's chat (#1149): a new Bot Chat, a renewed sign-in or a replaced reader of the same
// gateway is followed without a word; another gateway or person never shows the old one's words. Made-up data only.

private let nextSession = "20260101_090000_bb0002"
private let nextPath = "/api/sessions/\(nextSession)/messages"

private func otto(_ session: String?) -> [WatchRosterBot] { [WatchRosterBot(profile: "otto", name: "Otto", session: session)] }
private func handoff(_ account: WatchAccount) -> WatchHandoff { WatchHandoff(current: account.id, accounts: [account]) }
private func renewed(_ account: WatchAccount = cacheAccount()) -> WatchAccount {
    var fresh = account
    fresh.cookies = [.init(name: "hermes_session_at", value: "cookie-2", domain: "hermes.example.com", path: "/")]
    fresh.reviewBinding = "binding-2"
    return fresh
}

@MainActor private func liveStore(_ gateway: CacheStubGateway, account: WatchAccount = cacheAccount(),
                                  source: LiveWatchConversationSource? = nil) -> WatchStore {
    let defaults = UserDefaults(suiteName: "WatchChatOpensTests-\(UUID().uuidString)")!
    return WatchStore(source: source ?? NoGatewayWatchConversationSource(),
                      appState: source == nil ? .noGateway : .bots, defaults: defaults,
                      live: { cacheSource(gateway, account: $0) })
}

@Suite("Watch: a bot's chat opens") @MainActor struct WatchChatOpensTests {
    private let old = ["Message 1", "Message 2", "Message 3", "Message 4"]
    private let new = ["Message 101", "Message 102"]

    private func gatewayWithBothChats() -> CacheStubGateway {
        let gateway = CacheStubGateway()
        gateway.set(cacheMessagesPath, cachePage(1...4))
        gateway.set(nextPath, cachePage(101...102, session: nextSession))
        return gateway
    }

    private func opened(_ gateway: CacheStubGateway, account: WatchAccount = cacheAccount()) async -> WatchStore {
        let store = liveStore(gateway)
        store.take(handoff(account))
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        return store
    }

    private func wall(_ store: WatchStore) -> Bool { "\(store.history(in: "otto"))" == "ownerChanged" }

    @Test func aFailedFirstReadStaysInTheChatAndIsReadAgainByItself() async {
        let gateway = CacheStubGateway()
        let source = cacheSource(gateway)
        gateway.set(cacheMessagesPath, Data(), 502)
        source.loadRetry = .milliseconds(20)
        let store = liveStore(gateway, source: source)
        store.open("otto")
        defer { store.close("otto") }
        await cacheEventually { store.history(in: "otto") == .unloaded }
        #expect(store.history(in: "otto") == .unloaded)
        // The chat says it itself; the whole screen is not replaced by "Can't reach this gateway".
        #expect(!store.appState.isUnreachable)
        gateway.set(cacheMessagesPath, cachePage(1...4))
        await cacheEventually { store.history(in: "otto") == .complete }
        #expect(store.messages(in: "otto").map(\.text) == old)
    }

    @Test func tryAgainReadsAChatThatCouldNotBeRead() async {
        let gateway = CacheStubGateway()
        let source = cacheSource(gateway)
        source.loadRetry = .seconds(60)
        let store = liveStore(gateway, source: source)
        store.open("otto")
        defer { store.close("otto") }
        await cacheEventually { store.history(in: "otto") == .unloaded }
        gateway.set(cacheMessagesPath, cachePage(1...4))
        store.loadOlder(in: "otto")
        await cacheEventually { store.history(in: "otto") == .complete }
        #expect(store.messages(in: "otto").map(\.text) == old)
    }

    @Test func aGatewayThatDoesNotAnswerAnOpenChatDoesNotTakeTheWholeScreen() async {
        let store = await opened(gatewayWithBothChats())
        store.failed(.unreachable)
        #expect(store.appState == .bots)
        store.close("otto")
        store.failed(.unreachable)
        #expect(store.appState != .bots)
    }

    @Test func aChatWithNoMessagesSaysSo() async {
        let gateway = CacheStubGateway()
        gateway.set(cacheMessagesPath, Data(#"{"session_id":"\#(cacheSession)","messages":[],"pagination":{"limit":30,"offset":0,"order":"latest","returned":0}}"#.utf8))
        let store = await opened(gateway)
        defer { store.close("otto") }
        #expect(store.messages(in: "otto").isEmpty)
        #expect(WatchHistoryTop.of(store.history(in: "otto"), hasMessages: false) == .empty)
    }

    @Test func aChatTheWatchMayNotAnswerForIsStillShownWithoutANote() async {
        let gateway = gatewayWithBothChats()
        gateway.set(WatchAsksWire.path, Data(#"{"detail":{"error":"watch asks refused"}}"#.utf8), 403)
        let store = await opened(gateway)
        defer { store.close("otto") }
        await cacheEventually { gateway.paths.contains(WatchAsksWire.path) }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(!store.messages(in: "otto").contains { $0.id == "watch-chat-unavailable" })
        #expect(store.messages(in: "otto").map(\.text).starts(with: old))
    }

    @Test func leavingForAnotherPersonAsksTheScreenToGoToTheBots() async {
        let store = await opened(gatewayWithBothChats())
        store.take(handoff(cacheAccount(preview: "Same person")))
        #expect(store.abandonedChats == 0)
        store.take(handoff(cacheAccount(id: "acct-2")))
        #expect(store.abandonedChats == 1)
    }

    @Test func aNewSessionWhileOpenIsFollowedWithTheOldWordsKeptUntilTheNewOnesAreThere() async {
        let gateway = gatewayWithBothChats()
        let store = await opened(gateway)
        defer { store.close("otto") }
        gateway.hold(true)
        store.take(handoff(cacheAccount(bots: otto(nextSession))))
        #expect(!wall(store))
        #expect(store.messages(in: "otto").map(\.text) == old)
        gateway.hold(false)
        await cacheEventually { store.messages(in: "otto").first?.text == "Message 101" }
        #expect(store.messages(in: "otto").map(\.text) == new)
    }

    @Test func aSessionThatBecomesKnownIsRead() async {
        let gateway = gatewayWithBothChats()
        let store = await opened(gateway, account: cacheAccount(bots: otto(nil)))
        defer { store.close("otto") }
        store.take(handoff(cacheAccount(bots: otto(nextSession))))
        #expect(!wall(store))
        await cacheEventually { !store.messages(in: "otto").isEmpty }
        #expect(store.messages(in: "otto").map(\.text) == new)
    }

    @Test func aRenewedSignInOfTheSamePersonKeepsTheChatOnScreen() async {
        let gateway = gatewayWithBothChats()
        let store = await opened(gateway)
        defer { store.close("otto") }
        store.take(handoff(renewed()))
        #expect(!wall(store))
        #expect(store.messages(in: "otto").map(\.text) == old)
    }

    @Test func aReplacedReaderOfTheSameGatewayIsOpenedByTheStore() async {
        let gateway = gatewayWithBothChats()
        let first = cacheSource(gateway)
        let store = liveStore(gateway, source: first)
        store.open("otto")
        defer { store.close("otto") }
        await cacheEventually { store.history(in: "otto") != .loading }
        store.failed(.signInExpired)
        store.take(handoff(cacheAccount()))
        #expect(store.source !== first)
        #expect(!wall(store))
        await cacheEventually { !store.messages(in: "otto").isEmpty }
        #expect(store.messages(in: "otto").map(\.text) == old)
    }

    @Test func anotherGatewayNeverShowsOrTakesTheOldChatsWords() async {
        let gateway = gatewayWithBothChats()
        let store = await opened(gateway)
        defer { store.close("otto") }
        let owner = store.voiceOwner(in: "otto")
        gateway.hold(true)
        store.take(handoff(cacheAccount(id: "acct-2", url: "https://other.example.com")))
        #expect(!wall(store))
        #expect(store.messages(in: "otto").isEmpty)
        #expect(!store.send("Made for the first gateway", in: "otto", owner: owner))
        #expect(!store.send("Typed for the first gateway", in: "otto"))
        gateway.hold(false)
    }

    @Test func anotherPersonNeverSeesOrSendsTheOldChatsWords() async {
        let gateway = gatewayWithBothChats()
        let store = await opened(gateway)
        defer { store.close("otto") }
        let owner = store.voiceOwner(in: "otto")
        gateway.hold(true)
        store.take(handoff(cacheAccount(id: "acct-2")))
        #expect(!wall(store))
        #expect(store.messages(in: "otto").isEmpty)
        #expect(!store.send("Made by the first person", in: "otto", owner: owner))
        gateway.hold(false)
    }
}
