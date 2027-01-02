import Foundation
import Testing
@testable import HermesWatch

/// "Signed Out" has one button: it asks the iPhone again, and tries the sign-in it has when nothing new comes.
@Suite("Watch signed out: Try Again") @MainActor struct WatchSignedOutTests {
    private nonisolated final class Gateway: @unchecked Sendable {
        private let lock = NSLock()
        private var refusing = true
        private var checks = 0
        var accepts: Bool {
            get { lock.withLock { !refusing } }
            set { lock.withLock { refusing = !newValue } }
        }
        var signInChecks: Int { lock.withLock { checks } }
        func answer(_ request: URLRequest) -> (Data, Int) {
            lock.withLock {
                if request.url?.path == "/api/auth/me" { checks += 1 }
                return refusing ? (Data(#"{"detail":"Not authenticated"}"#.utf8), 401) : (Data("{}".utf8), 200)
            }
        }
    }
    private final class Relay: WatchRelay {
        func send(_ message: WatchRelayMessage) async throws {}
    }
    private func handoff(cookie: String = "made-up") -> WatchHandoff {
        WatchHandoff(current: "a", accounts: [WatchAccount(
            id: "a", label: "Studio", url: "https://studio.example.com",
            cookies: [WatchCookie(name: "hermes_session_at", value: cookie, domain: "studio.example.com", path: "/")],
            bots: [WatchRosterBot(profile: "otto", name: "Otto", session: "local-chat")])])
    }
    private func signedOutStore(_ gateway: Gateway) -> WatchStore {
        let defaults = UserDefaults(suiteName: "WatchSignedOutTests-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
            LiveWatchConversationSource(account: account, relay: Relay(), fetch: { gateway.answer($0) })
        })
        store.take(handoff())
        store.failed(.signInExpired)
        return store
    }
    private func wait(for condition: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func theNoticeHasTryAgain() {
        #expect(WatchAppState.signInExpired.notice?.action == .tryAgain)
    }

    @Test func theSameSignInIsTriedAgainAndBringsTheBotsBack() async throws {
        let gateway = Gateway()
        let store = signedOutStore(gateway)
        var asks = 0
        store.askPhone = { asks += 1; try? await Task.sleep(for: .milliseconds(50)) }   // the same handoff: nothing new
        gateway.accepts = true
        store.tryAgain()
        #expect(store.retryPhase == .trying)
        store.tryAgain()   // a second tap while asking does nothing
        try await wait { store.appState == .bots }
        #expect(store.appState == .bots)
        #expect(store.retryPhase == .idle)
        #expect(asks == 1)
        #expect(gateway.signInChecks == 1)
    }

    @Test func aGatewayThatStillRefusesLeavesTheScreenAndAsksOnce() async throws {
        let gateway = Gateway()
        let store = signedOutStore(gateway)
        var asks = 0
        store.askPhone = { asks += 1 }
        store.tryAgain()
        try await wait { store.retryPhase == .idle }
        try await Task.sleep(for: .milliseconds(200))
        #expect(store.appState == .signInExpired)
        #expect(asks == 1)
        #expect(gateway.signInChecks == 1)
    }

    @Test func aNewSignInFromTheIPhoneTakesOver() async throws {
        let gateway = Gateway()
        let store = signedOutStore(gateway)
        let renewed = handoff(cookie: "renewed")
        store.askPhone = { [weak store] in gateway.accepts = true; store?.take(renewed) }
        store.tryAgain()
        try await wait { store.appState == .bots }
        #expect(store.appState == .bots)
        #expect(store.retryPhase == .idle)
        #expect(store.readingGateway?.cookies.first?.value == "renewed")
    }
}
