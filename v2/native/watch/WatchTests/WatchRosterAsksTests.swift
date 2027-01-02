import Foundation
import Testing
@testable import HermesWatch

@Suite("Roster asks discovery") @MainActor struct WatchRosterAsksTests {
    private func account() -> WatchAccount {
        WatchAccount(id: "studio", label: "Studio", url: "https://hermes.example.com", bearer: "fixture",
                     bots: [.init(profile: "otto", name: "Otto", session: "local-otto"),
                            .init(profile: "ivy", name: "Ivy", session: "local-ivy")])
    }
    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<100 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }
    @Test func launchFetchesEveryBotWithoutOpeningChat() async {
        let gateway = RosterAsksGateway()
        let source = LiveWatchConversationSource(account: account(), relay: RosterAsksRelay(), fetch: gateway.fetch)
        source.isActive = { true }
        source.start(changed: {}, failed: { _ in })
        defer { source.stopRosterAsks() }
        await wait { Set(gateway.calls) == ["otto", "ivy"] }
        #expect(Set(gateway.calls) == ["otto", "ivy"])
        #expect(source.openConversation == nil)
    }
    @Test(arguments: ["approval", "question"]) func phoneHintImmediatelyFetchesAndShowsApprovalOnClosedBot(kind: String) async {
        let gateway = RosterAsksGateway()
        gateway.kind = kind
        let source = LiveWatchConversationSource(account: account(), relay: RosterAsksRelay(), fetch: gateway.fetch)
        source.isActive = { true }
        source.start(changed: {}, failed: { _ in })
        defer { source.stopRosterAsks() }
        await wait { gateway.calls.count >= 2 }
        gateway.pending = true
        let link = WatchLink()
        link.onAsksAttention = { source.resumed() }
        let nonce = UUID().uuidString
        link.takeAsksHint(nonce)
        await wait { source.bots.contains { $0.id == "ivy" && $0.pendingApprovals == 1 } }
        #expect(source.bots.first { $0.id == "ivy" }?.pendingApprovals == 1)
        #expect(source.bots.first { $0.id == "otto" }?.pendingApprovals == 0)
        source.open("ivy")
        #expect(source.messages(in: "ivy").contains { $0.askID == "producer-approval" })
        gateway.pending = false // the phone denied it; no watch answer
        source.resumed()
        await wait { !source.messages(in: "ivy").contains { $0.askID == "producer-approval" } }
        #expect(!source.messages(in: "ivy").contains { $0.askID == "producer-approval" })
        #expect(source.bots.first { $0.id == "ivy" }?.pendingApprovals == 0)
        #expect(gateway.posts == 0)
        source.close("ivy")
    }
    @Test func closedSnapshotCannotMintAnAnswerGrant() async throws {
        let gateway = RosterAsksGateway()
        var owner = account(); owner.reviewBinding = "test-binding"
        gateway.pending = true
        let source = LiveWatchConversationSource(account: owner, relay: RosterAcceptedRelay(), fetch: gateway.fetch)
        source.isActive = { true }
        source.start(changed: {}, failed: { _ in })
        defer { source.stopRosterAsks() }
        await wait { source.bots.contains { $0.id == "ivy" && $0.pendingApprovals == 1 } }
        source.open("ivy")
        let stale = try #require(source.messages(in: "ivy").first { $0.askID != nil })
        #expect(stale.reviewStale == true)
        #expect(source.nativeAskGrant(for: stale, in: "ivy") == nil)
        source.close("ivy")
        owner.reviewBinding = "another-binding"
        source.update(account: owner)
        #expect(source.bots.allSatisfy { $0.pendingApprovals == 0 })
        #expect(gateway.posts == 0)
    }

    @Test func discoveryRejectsCrossSessionAndDuplicateRows() {
        let wrong = Data(#"{"session_id":"local-ivy","asks":[{"id":"a","session_id":"local-otto"}]}"#.utf8)
        let duplicate = Data(#"{"session_id":"local-ivy","asks":[{"id":"a"},{"id":"a"}]}"#.utf8)
        #expect(!WatchAsksWire.matchesSession(wrong, session: "local-ivy"))
        #expect(!WatchAsksWire.matchesSession(duplicate, session: "local-ivy"))
        #expect(!WatchAsksWire.matchesSession(wrong, session: "local-otto"))
    }

    @Test func failureBackoffIsPerBotAndHintsDoNotBypassIt() async {
        var schedule = WatchAsksSchedule()
        #expect(schedule.due(at: 0))
        schedule.failed(at: 0)
        #expect(!schedule.due(at: 1, hint: true))
        #expect(schedule.due(at: 2, hint: true))
        schedule.failed(at: 2)
        #expect(!schedule.due(at: 5, hint: true))
        #expect(schedule.due(at: 6))
        schedule.succeeded(at: 6, interval: 8)
        #expect(!schedule.due(at: 7))
        #expect(schedule.due(at: 7, hint: true))
        #expect(WatchAsksSchedule().due(at: 1))
        schedule.refuse(at: 100)
        #expect(!schedule.due(at: 101, hint: true))
    }
}

@MainActor private final class RosterAsksRelay: WatchRelay {
    func send(_ message: WatchRelayMessage) async throws {}
}
nonisolated private final class RosterAsksGateway: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var waiting = false
    private var writes = 0
    var kind = "approval"
    var pending: Bool { get { lock.withLock { waiting } } set { lock.withLock { waiting = newValue } } }
    var calls: [String] { lock.withLock { log } }
    var posts: Int { lock.withLock { writes } }
    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let bot = query.first { $0.name == "bot" }?.value ?? ""
            if request.httpMethod == "POST" { self.lock.withLock { self.writes += 1 } }
            guard request.url?.path == WatchAsksWire.path else { return (Data(#"{"messages":[]}"#.utf8), 200) }
            let pending = self.lock.withLock { self.log.append(bot); return self.waiting }
            let item: [String: Any] = self.kind == "approval"
                ? ["id": "producer-approval", "kind": "approval", "command": "echo fixture", "description": "Fixture approval", "whole_command": true, "choices": ["once", "deny"]]
                : ["id": "producer-approval", "kind": "question", "question": "Which fixture route?", "choices": ["River", "Hill"], "allows_text": false]
            let rows: [[String: Any]] = pending && bot == "ivy" ? [item] : []
            return (try JSONSerialization.data(withJSONObject: ["ok": true, "session_id": "local-" + bot, "working": !rows.isEmpty, "asks": rows]), 200)
        }
    }
}
