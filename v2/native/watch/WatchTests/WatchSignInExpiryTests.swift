import Foundation
import Testing
@testable import HermesWatch

// A sign-in on the watch runs out by itself and only the iPhone renews it (#1149): the watch says so, keeps unsent words,
// and goes on where it was when a renewed one comes. Gateways behind Cloudflare Access are not supported yet. Made-up data.

@MainActor private final class HeldRelay: WatchRelay {
    var sent: [WatchRelayMessage] = []
    var failure: WatchRelayError?
    func send(_ message: WatchRelayMessage) async throws {
        sent.append(message)
        if let failure { throw failure }
    }
}

private func account(cookie: String = "short-1", until: Double? = nil, binding: String? = "sign-in-1") -> WatchAccount {
    var account = cacheAccount()
    account.cookies = [.init(name: "hermes_session_at", value: cookie, domain: "hermes.example.com", path: "/", expires: until)]
    account.reviewBinding = binding
    return account
}
private func handoff(_ account: WatchAccount) -> WatchHandoff { WatchHandoff(current: account.id, accounts: [account]) }

@Suite("Watch: a sign-in that runs out") @MainActor struct WatchSignInExpiryTests {
    private let gateway = CacheStubGateway()
    private let relay = HeldRelay()
    private let defaults = UserDefaults(suiteName: "WatchSignInExpiryTests-\(UUID().uuidString)")!

    private func store() -> WatchStore {
        gateway.set(cacheMessagesPath, cachePage(1...4))
        let gateway = gateway, relay = relay
        return WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
            let source = LiveWatchConversationSource(account: account, relay: relay, fetch: gateway.fetch)
            source.isActive = { true }
            source.stream.capabilities = WatchCapabilityCache()    // the gateway is asked what it can do before every first send
            source.pollInterval = .milliseconds(30)
            source.idleRefresh = .seconds(60)
            source.asksIdle = .seconds(60)
            return source
        })
    }

    @Test func withTheIPhoneAwayTheWatchSaysSoAndKeepsUnsentWords() async {
        let store = store()
        store.take(handoff(account()))
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        relay.failure = .phoneAway
        store.post("Water the fern", in: "otto")
        await cacheEventually { store.messages(in: "otto").last?.delivery == .failed }

        store.phoneReachable = { false }
        store.failed(.signInExpired)
        #expect(store.appState == .signInExpiredPhoneAway)
        #expect(store.appState.notice?.title == "Sign-in expired")
        #expect(store.appState.notice?.message == "Bring your iPhone nearby to renew it. Unsent messages are kept.")
        #expect(store.appState.notice?.action == .tryAgain)
        #expect(WatchOutbox.load(defaults).items.map(\.text) == ["Water the fern"])

        store.phoneReachable = { true }
        store.phoneReachabilityChanged()
        #expect(store.appState == .signInExpired)                  // the iPhone is asked from here (`WatchRootView`)
        store.take(handoff(account(cookie: "short-2")))
        #expect(store.appState == .bots)
        #expect(store.messages(in: "otto").last?.text == "Water the fern")
        store.close("otto")
    }

    @Test func aSignInPastItsExpiryIsNotTriedAtAll() async {
        let store = store()
        store.take(handoff(account(until: 1_000)))
        #expect(store.appState == .signInExpired)
        try? await Task.sleep(for: .milliseconds(60))
        #expect(gateway.paths.isEmpty)
    }

    @Test func aRenewedSignInReachesAMessageOnItsWayAndDoesNotStopIt() async {
        let store = store()
        store.take(handoff(account()))
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        gateway.hold(true)                                         // the message waits for its first answer
        store.post("Water the fern", in: "otto")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(relay.sent.isEmpty)
        store.take(handoff(account(cookie: "short-2")))
        gateway.hold(false)
        await cacheEventually { !relay.sent.isEmpty }
        #expect(relay.sent.map(\.text) == ["Water the fern"])
        #expect(store.readingGateway?.cookies.first?.value == "short-2")
        store.close("otto")
    }

    @Test func aNewSignInStopsAMessageOnItsWayAndKeepsIt() async {
        let store = store()
        store.take(handoff(account()))
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        gateway.hold(true)
        store.post("Water the fern", in: "otto")
        try? await Task.sleep(for: .milliseconds(40))
        store.take(handoff(account(cookie: "short-2", binding: "sign-in-2")))
        gateway.hold(false)
        await cacheEventually { store.messages(in: "otto").last?.delivery == .failed }
        #expect(relay.sent.isEmpty)
        #expect(WatchOutbox.load(defaults).items.map(\.text) == ["Water the fern"])
        store.close("otto")
    }

    @Test func aGatewayBehindCloudflareAccessSaysItIsNotSupportedYet() async {
        var behind = cacheAccount(bots: [])
        behind.cookies = []
        behind.behindAccess = true
        let store = store()
        store.take(handoff(behind))
        #expect(store.appState == .accessOnly)
        #expect(store.appState.notice?.title == "Not supported yet")
        #expect(store.appState.notice?.message == "This gateway uses Cloudflare Access. Use it on your iPhone.")
        try? await Task.sleep(for: .milliseconds(60))
        #expect(gateway.paths.isEmpty)

        var other = cacheAccount(id: "acct-2", url: "https://studio.example.com")
        other.rosterKnown = true
        let both = WatchHandoff(current: other.id, accounts: [other, behind])
        let row = WatchGateways.rows(both, selected: other.id).last
        #expect(row?.enabled == false && row?.note == "Not supported yet")
        #expect(!WatchAllGateways.isAvailable(both))
        store.take(both)
        store.selectGateway(behind.id)
        #expect(store.selectedGateway?.id == other.id)
    }
}

@Suite("Watch: nothing of the first preview stays") struct WatchEarlierSignInTests {
    @Test func itsStoredSignInIsDeletedAndTheNewOneStays() {
        let vault = WatchVault(service: "ai.hermes.hqnative.watch.handoff.test-\(UUID().uuidString)")
        var earlier = vault
        earlier.account = WatchVault.earlierAccount
        defer { vault.clear(); earlier.clear() }
        #expect(vault.account != WatchVault.earlierAccount)
        #expect(earlier.save(handoff(account(cookie: "old"))))
        #expect(vault.load() == nil)                               // never read as a sign-in
        #expect(vault.save(handoff(account())))
        vault.removeEarlier()
        vault.removeEarlier()
        #expect(earlier.load() == nil && earlier.protection == nil)
        #expect(vault.load() == handoff(account()))
    }

    @Test func theCopyAppleKeepsIsNotTaken() throws {
        let data = try handoff(account(cookie: "old")).encoded()
        #expect(WatchHandoffRequest.handoff(in: ["hermesWatchHandoff": data]) == nil)
        #expect(WatchHandoff.contextKey != "hermesWatchHandoff")
    }
}
