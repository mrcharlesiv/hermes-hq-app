import Foundation
import Testing
@testable import HermesWatch

// A waiting question in a long (compressed) chat (#1149). The iPhone hands the watch the id of the chat's newest
// segment; the plugin answers with the chat's own id. Made-up names and ids.

nonisolated private final class CompressedGateway: @unchecked Sendable {
    private let lock = NSLock()
    private var own = "local-scout"
    private var approval = false
    private var ok = true
    private var rowSession: String?
    private var twice = false
    private var answered = false
    private var sent: [URLRequest] = []
    var posts: [URLRequest] { lock.withLock { sent } }
    func set(own: String? = nil, approval: Bool? = nil, ok: Bool? = nil, rowSession: String? = nil, twice: Bool? = nil) {
        lock.withLock {
            if let own { self.own = own }
            if let approval { self.approval = approval }
            if let ok { self.ok = ok }
            if let rowSession { self.rowSession = rowSession }
            if let twice { self.twice = twice }
        }
    }

    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            func json(_ value: [String: Any], _ status: Int = 200) throws -> (Data, Int) {
                (try JSONSerialization.data(withJSONObject: value), status)
            }
            let state = self.lock.withLock { (self.own, self.approval, self.ok, self.rowSession, self.twice, self.answered) }
            let id = state.1 ? "producer-approval" : "srq-demo:q0"
            if request.httpMethod == "POST" {
                self.lock.withLock { self.sent.append(request); self.answered = true }
                return try json(["ok": true, "status": "resolved", "id": id, "kind": state.1 ? "approval" : "question"])
            }
            switch request.url?.path {
            case WatchEventsWire.capabilitiesPath:
                return try json(["ok": true, "authority": true, "features": ["questions": true, "approvals": true]])
            case WatchAsksWire.path:
                var row: [String: Any] = state.1
                    ? ["id": id, "kind": "approval", "command": "echo fixture", "description": "Fixture approval",
                       "whole_command": true, "choices": ["once", "deny"]]
                    : ["id": id, "kind": "question", "question": "Which fixture route?", "choices": ["River", "Hill"],
                       "multi_select": false, "allows_text": true, "batch": ["index": 1, "of": 1]]
                if let session = state.3 { row["session_id"] = session }
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let scout = query.contains { $0.name == "bot" && $0.value == "scout" }
                let rows = !scout || state.5 ? [] : state.4 ? [row, row] : [row]
                return try json(["ok": state.2, "session_id": scout ? state.0 : "local-nova", "working": !rows.isEmpty, "asks": rows])
            default:
                return try json(["messages": [], "session_id": "tip-scout", "pagination": ["returned": 0]])
            }
        }
    }
}

@MainActor private struct CompressedRelay: WatchRelay {
    func send(_ message: WatchRelayMessage) async throws {}
}

@Suite("A waiting question in a compressed chat") @MainActor struct WatchAskShowsTests {
    private func source(_ gateway: CompressedGateway) -> LiveWatchConversationSource {
        var account = WatchAccount(id: "studio", label: "Studio", url: "https://hermes.example.com", bearer: "fixture",
                                   bots: [.init(profile: "scout", name: "Scout", session: "tip-scout"),
                                          .init(profile: "nova", name: "Nova", session: "local-nova")])
        account.reviewBinding = "00000000-0000-0000-0000-000000000001"
        let source = LiveWatchConversationSource(account: account, relay: CompressedRelay(), fetch: gateway.fetch)
        source.asksIdle = .seconds(300); source.askInterval = .seconds(300); source.idleRefresh = .seconds(300)
        source.isActive = { true }; source.haptic = { _ in }
        return source
    }
    private func wait(_ condition: () -> Bool) async {
        for _ in 0..<150 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }
    private func card(_ source: LiveWatchConversationSource) async throws -> WatchMessage {
        await source.refreshAsks("scout")
        await wait { source.messages(in: "scout").contains { $0.askID != nil } }
        return try #require(source.messages(in: "scout").first { $0.askID != nil })
    }

    @Test(arguments: [false, true]) func theOwnIdAnswerCanBeAnsweredForTheTipAsked(approval: Bool) async throws {
        let gateway = CompressedGateway()
        gateway.set(approval: approval)
        let source = source(gateway)
        source.open("scout")
        defer { source.close("scout") }
        let message = try await card(source)
        await wait { source.nativeAskGrant(for: message, in: "scout") != nil }
        let grant = try #require(source.nativeAskGrant(for: message, in: "scout"))
        #expect(grant.session == "tip-scout")
        #expect(await source.answerNativeAsk(grant, answer: approval ? WatchApprovalChoice.runOnce.receiptName : "River") == .answered)
        let post = try #require(gateway.posts.first)
        #expect(gateway.posts.count == 1)
        #expect(post.url?.path == WatchAsksWire.path + "/" + (approval ? "producer-approval" : "srq-demo:q0"))
        let query = URLComponents(url: post.url!, resolvingAgainstBaseURL: false)?.queryItems
        #expect(query == WatchAsksWire.query(session: "tip-scout", bot: "scout"))
    }

    @Test func theClosedChatOfTheBotShowsItsBadge() async {
        let gateway = CompressedGateway()
        let source = source(gateway)
        source.start(changed: {}, failed: { _ in })
        defer { source.stopRosterAsks() }
        await wait { source.bots.contains { $0.id == "scout" && $0.pendingApprovals == 1 } }
        #expect(source.bots.first { $0.id == "scout" }?.pendingApprovals == 1)
        #expect(source.bots.first { $0.id == "nova" }?.pendingApprovals == 0)
    }

    @Test(arguments: ["duplicate", "row", "notOk", "badID"])
    func anInconsistentAnswerWithAnotherIdCannotBeAnswered(_ fault: String) async throws {
        let gateway = CompressedGateway()
        switch fault {
        case "duplicate": gateway.set(twice: true)
        case "row": gateway.set(rowSession: "local-other")
        case "notOk": gateway.set(ok: false)
        default: gateway.set(own: "not a session")
        }
        let source = source(gateway)
        source.open("scout")
        defer { source.close("scout") }
        let message = try await card(source)
        #expect(source.nativeAskGrant(for: message, in: "scout") == nil)
    }

    @Test func aLaterOtherOwnIdIsAChangedChat() async throws {
        let gateway = CompressedGateway()
        let source = source(gateway)
        source.open("scout")
        defer { source.close("scout") }
        let message = try await card(source)
        await wait { source.nativeAskGrant(for: message, in: "scout") != nil }
        let grant = try #require(source.nativeAskGrant(for: message, in: "scout"))
        gateway.set(own: "local-other")
        await source.refreshAsks("scout")
        #expect(source.nativeAskState(grant) == .changed)
        #expect(await source.answerNativeAsk(grant, answer: "River") == .unavailable)
        #expect(gateway.posts.isEmpty)
    }

    @Test func aWaitingCardIsDrawnAfterTheLastMessage() {
        let messages = [WatchMessage(id: "1", isUser: true, text: "Plan a walk."),
                        WatchMessage(id: "2", isUser: false, text: "Which one?"),
                        WatchMessage(id: "ask-a", isUser: false, text: "Which?", question: .init(options: ["River"]), askID: "a"),
                        WatchMessage(id: "attention-phone", isUser: false, text: "Waiting for you")]
        #expect(WatchChatView.transcriptOrder(messages).map(\.id) == ["1", "2", "ask-a", "attention-phone"])
        // The source may hand a waiting row in before a later message: it still ends the transcript.
        #expect(WatchChatView.transcriptOrder([messages[2], messages[0], messages[1]]).map(\.id) == ["1", "2", "ask-a"])
    }
}
