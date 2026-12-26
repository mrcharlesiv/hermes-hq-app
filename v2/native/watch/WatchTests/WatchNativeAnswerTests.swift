import Foundation
import Testing
import SwiftUI
@testable import HermesWatch

private actor NativeCapabilityGate {
    var armed = false
    var entered = false
    var released = false
    func arm() { armed = true; entered = false; released = false }
    func release() { released = true }
    func waitIfArmed() async {
        guard armed else { return }
        entered = true
        for _ in 0..<1000 {
            if released { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("capability gate release timed out")
    }
}

@MainActor private struct NativeRelay: WatchRelay { func send(_ message: WatchRelayMessage) async throws {} }
nonisolated private final class NativeGateway: @unchecked Sendable {
    private let lock = NSLock()
    private var authority = true
    private var status = 200
    private var revision = 1
    private var editApproval = false
    private var errorCode: String?
    private var listed = true
    private var relist = false
    private var memo: [String: String]?
    func seedReceipt(_ response: [String: String], preserveInFlightSnapshot: Bool = false) {
        lock.withLock { memo = response; listed = preserveInFlightSnapshot }
    }
    let gate = NativeCapabilityGate()
    func review(edit: Bool = false, error: String? = nil, listed: Bool = true) {
        lock.withLock { editApproval = edit; errorCode = error; self.listed = listed }
    }
    private var log: [URLRequest] = []
    let approval: Bool
    init(approval: Bool = false) { self.approval = approval }
    func configure(authority: Bool = true, status: Int = 200, revision: Int = 1, relist: Bool = false) {
        lock.withLock { self.authority = authority; self.status = status; self.revision = revision; self.relist = relist }
    }
    var posts: [URLRequest] { lock.withLock { log.filter { $0.httpMethod == "POST" } } }
    var calls: [URLRequest] { lock.withLock { log } }
    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            let state = self.lock.withLock { self.log.append(request); return (self.authority, self.status, self.relist, self.revision, self.editApproval, self.errorCode, self.listed) }
            func json(_ object: [String: Any], _ status: Int = 200) -> (Data, Int) {
                ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), status)
            }
            if request.httpMethod == "POST" {
                try? await Task.sleep(for: .milliseconds(50))
                func refusal(_ error: String, _ status: Int) -> (Data, Int) { json(["ok": false, "error": error], status) }
                if state.1 == -1 { throw URLError(.timedOut) }
                if !state.0 { return refusal("authority_unavailable", 503) }
                if state.1 != 200 {
                    let code = state.5 ?? (state.1 == 409 ? "already_answered" : state.1 == 410 ? "ask_gone" : state.1 == 400 ? "invalid_choice" : "internal_error")
                    if !state.2 && ((state.1 == 409 && code == "already_answered") || (state.1 == 410 && code == "ask_gone")) {
                        self.lock.withLock { self.listed = false }
                    }
                    return refusal(code, state.1)
                }
                guard request.url?.path == WatchAsksWire.path + "/ask-a" else { return refusal("ask_gone", 410) }
                guard let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any],
                      body.count == 1, Set(body.keys).isSubset(of: ["answer", "choice", "decision"]) else { return refusal("invalid_params", 400) }
                let response: [String: String]
                let kind: String
                if let answer = body["answer"] {
                    guard let text = answer as? String else { return refusal("invalid_params", 400) }
                    guard text.unicodeScalars.count <= 16_000 else { return refusal("text_too_long", 413) }
                    kind = "question"; response = ["answer": text]
                } else {
                    let decision = body["decision"] as? String
                    guard let choice = body["choice"] as? String ?? (decision == "approve" ? "once" : decision == "deny" ? "deny" : nil),
                          ["once", "session", "always", "deny"].contains(choice) else { return refusal("invalid_choice", 400) }
                    kind = "approval"; response = ["choice": choice]
                }
                let receipt: [String: Any] = ["ok": true, "status": "resolved", "id": "ask-a", "kind": self.approval ? "approval" : "question"]
                return self.lock.withLock {
                    if let memo = self.memo {
                        return memo == response ? json(receipt.merging(["replayed": true]) { _, new in new }) : refusal("already_answered", 409)
                    }
                    guard self.listed else { return refusal("ask_gone", 410) }
                    guard kind == (self.approval ? "approval" : "question") else { return refusal("wrong_kind", 400) }
                    if self.approval, self.editApproval, !["once", "deny"].contains(response["choice"] ?? "") { return refusal("invalid_choice", 400) }
                    self.memo = response; self.listed = false
                    return json(receipt)
                }
            }
            switch request.url?.path {
            case WatchEventsWire.capabilitiesPath:
                await self.gate.waitIfArmed()
                return json(["ok": true, "authority": state.0, "features": ["questions": true, "approvals": true]])
            case WatchAsksWire.path:
                var ask: [String: Any] = ["id": "ask-a", "multi_select": false, "allows_text": true,
                    "kind": self.approval ? "approval" : "question", "question": "Choose a trail", "choices": ["Loop", "Ridge"]]
                if state.3 != 1 { ask["execution_generation"] = state.3 }
                if self.approval {
                    ask = ["id": "ask-a", "kind": "approval", "command": "printf 'demo\\n'", "whole_command": true,
                           "description": "Print a demo", "summary": "printf 'demo\\n'",
                           "choices": state.4 ? ["once", "deny"] : ["once", "session", "always", "deny"], "edit": state.4]
                }
                return json(["ok": true, "session_id": "demo-session", "working": true, "asks": state.6 ? [ask] : []])
            case "/api/auth/me": return json(["user": "demo"])
            default: return json(["messages": [], "session_id": "demo-session", "pagination": ["returned": 0]])
            }
        }
    }
}

@Suite("Bound native watch answers") @MainActor struct WatchNativeAnswerTests {
    private func source(_ gateway: NativeGateway) -> LiveWatchConversationSource {
        var account = WatchAccount(id: "account-a", label: "Demo", url: "https://example.com", bearer: "demo-token",
                                   bots: [.init(profile: "otto", name: "Otto", session: "demo-session")])
        account.reviewBinding = "00000000-0000-0000-0000-000000000001"
        let source = LiveWatchConversationSource(account: account, relay: NativeRelay(), fetch: gateway.fetch)
        source.asksIdle = .seconds(300); source.askInterval = .seconds(300); source.idleRefresh = .seconds(300)
        source.isActive = { true }; source.haptic = { _ in }
        source.open("otto")
        return source
    }
    private func grant(_ source: LiveWatchConversationSource) async throws -> WatchNativeAskGrant {
        await source.refreshAsks("otto")
        for _ in 0..<200 {
            if let message = source.messages(in: "otto").first(where: { $0.askID == "ask-a" }),
               let grant = source.nativeAskGrant(for: message, in: "otto") { return grant }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "missing-native-grant", code: 1)
    }
    @Test(arguments: ["Loop", "Ridge"])
    func questionButtonsPostExactOwnerSessionBotAndID(_ choice: String) async throws {
        let gateway = NativeGateway(), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source)
        #expect(await source.authorizeNativeAsk(target))
        #expect(await source.answerNativeAsk(target, answer: choice) == .answered)
        let request = try #require(gateway.posts.first)
        #expect(gateway.posts.count == 1)
        #expect(request.url?.path == WatchAsksWire.path + "/ask-a")
        let query = URLComponents(url: try #require(request.url), resolvingAgainstBaseURL: false)?.queryItems ?? []
        #expect(query.contains(URLQueryItem(name: "session", value: "demo-session")))
        #expect(query.contains(URLQueryItem(name: "bot", value: "otto")))
        #expect(!query.contains { $0.name == "profile" })
        #expect((try JSONSerialization.jsonObject(with: #require(request.httpBody))) as? [String: String] == ["answer": choice])
        #expect(!source.messages(in: "otto").contains { $0.askID == "ask-a" })
        #expect(gateway.calls.filter { $0.url?.path == WatchEventsWire.capabilitiesPath }.allSatisfy { $0.url?.query == "bot=otto" })
    }
    @Test(arguments: [WatchApprovalChoice.runOnce, .alwaysAllow, .reject])
    func boundApprovalsPostOnlyTheOfferedDecision(_ choice: WatchApprovalChoice) async throws {
        let gateway = NativeGateway(approval: true), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source)
        #expect(await source.answerNativeAsk(target, answer: choice.receiptName) == .answered)
        let body = try JSONSerialization.jsonObject(with: #require(gateway.posts.first?.httpBody)) as? [String: String]
        #expect(body == ["choice": choice == .runOnce ? "once" : choice == .alwaysAllow ? "always" : "deny"])
    }
    @Test func ownerChangeAndRoundTripRevokeDisplayedGrant() async throws {
        let gateway = NativeGateway(), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source), original = source.account
        var other = original; other.reviewBinding = "00000000-0000-0000-0000-000000000002"
        source.update(account: other)
        #expect(await source.answerNativeAsk(target, answer: "Loop") == .unavailable)
        source.update(account: original)
        #expect(await source.answerNativeAsk(target, answer: "Loop") == .unavailable)
        #expect(gateway.posts.isEmpty)
    }
    @Test func authorityFlipAndCustomTextNeverPost() async throws {
        let gateway = NativeGateway(), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source)
        #expect(await source.authorizeNativeAsk(target))
        #expect(await source.answerNativeAsk(target, answer: "arbitrary keyboard answer") == .unavailable)
        gateway.configure(authority: false)
        #expect(await source.answerNativeAsk(target, answer: "Loop") == .unavailable)
        #expect(gateway.posts.isEmpty)
    }
    @Test(arguments: [409, 410, 500, -1])
    func settlementAndErrorsNeverRetryOrClaimOwnSuccess(_ status: Int) async throws {
        let gateway = NativeGateway(), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source)
        gateway.configure(status: status, relist: true) // explicit delayed-snapshot regression, not the normal plugin shape
        let result = await source.answerNativeAsk(target, answer: "Loop")
        #expect(result == ((status == 409 || status == 410) ? .settledElsewhere : .unavailable))
        #expect(await source.answerNativeAsk(target, answer: "Ridge") == result)
        #expect(gateway.posts.count == 1)
        // A snapshot can still list the ID. What the gateway said was answered (409) is never rearmed. What it called
        // gone, or an answer whose fate was unknown, and a reading that left after that still lists: nothing arrived,
        // the question waits and the person may answer it again. The watch sends nothing by itself.
        await source.refreshAsks("otto")
        let relisted = try #require(source.messages(in: "otto").first { $0.askID == "ask-a" })
        #expect((source.nativeAskGrant(for: relisted, in: "otto") == nil) == (status == 409))
        #expect(gateway.posts.count == 1)
    }
    @Test func doubleTapIsSingleFlight() async throws {
        let gateway = NativeGateway(), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source)
        let first = Task { await source.answerNativeAsk(target, answer: "Loop") }
        let second = Task { await source.answerNativeAsk(target, answer: "Ridge") }
        let results = await [first.value, second.value]
        #expect(results.filter { $0 == .answered }.count == 1)
        #expect(gateway.posts.count == 1)
    }
    @Test func changedWireGenerationRevokesTheSnapshot() async throws {
        let gateway = NativeGateway(), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source)
        gateway.configure(revision: 2); await source.refreshAsks("otto")
        #expect(await source.answerNativeAsk(target, answer: "Loop") == .unavailable)
        #expect(gateway.posts.isEmpty)
    }
    @Test func legacyProvenanceNeverIssuesAGrant() async throws {
        let gateway = NativeGateway()
        let source = source(gateway); defer { source.close("otto") }
        await source.refreshAsks("otto")
        let legacy = try #require(WatchAsksWire.ask(["id": "ask-a", "kind": "question", "question": "Choose", "choices": ["Loop"]]))
        let message = legacy.message() // a legacy projection has no admitted HTTP incarnation
        #expect(source.nativeAskGrant(for: message, in: "otto") == nil)
        source.approve("Approved once", in: "otto")
        #expect(!source.answer("Loop", toQuestion: message.id, in: "otto"))
        #expect(gateway.posts.isEmpty)
    }
}

extension WatchNativeAnswerTests {
    @Test(arguments: ["replace", "signOut", "removeHandoff"])
    func reviewB1SuspendedFinalCapabilityRevokesOutgoingSource(_ transition: String) async throws {
        let gateway = NativeGateway(), old = source(gateway)
        let defaults = UserDefaults(suiteName: "native-owner-" + UUID().uuidString)!
        let store = WatchStore(source: old, defaults: defaults, live: { account in
            LiveWatchConversationSource(account: account, relay: NativeRelay(), fetch: gateway.fetch)
        })
        store.open("otto")
        defer { old.close("otto"); store.take(nil) }
        let target = try await grant(old)
        await gateway.gate.arm()
        let decision = Task { await store.answerNativeAsk(target, answer: "Loop") }
        for _ in 0..<200 {
            if await gateway.gate.entered { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await gateway.gate.entered)
        if transition == "replace" {
            var other = old.account; other.id = "account-b"; other.url = "https://other.example.com"
            store.take(WatchHandoff(current: other.id, accounts: [other]))
        } else if transition == "signOut" { store.failed(.signInExpired) }
        else { store.take(nil) }
        await gateway.gate.release()
        #expect(await decision.value == .unavailable)
        #expect(gateway.posts.isEmpty, "The retired owner must not POST after its capability GET resumes")
    }

    @Test func reviewB2EditApprovalIsNeverNative() async throws {
        let gateway = NativeGateway(approval: true); gateway.review(edit: true)
        let live = source(gateway); defer { live.close("otto") }
        await live.refreshAsks("otto")
        for _ in 0..<200 where live.messages(in: "otto").first(where: { $0.askID != nil }) == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        let message = try #require(live.messages(in: "otto").first { $0.askID != nil })
        #expect(live.nativeAskGrant(for: message, in: "otto") == nil)
        #expect(gateway.posts.isEmpty)
    }

    @Test func reviewB3LongChoiceRendersFullDistinctTail() throws {
        let prefix = String(repeating: "Follow the scenic trail past the bridge. ", count: 6)
        func image(_ tail: String) throws -> CGImage {
            let renderer = ImageRenderer(content: WatchSheetButton(title: prefix + tail, action: {})
                .frame(width: 142).background(Color.black).environment(\.colorScheme, .dark))
            renderer.scale = 2
            return try #require(renderer.cgImage)
        }
        let a = try image("ALPHA"), b = try image("BRAVO")
        #expect(a.height > 160, "Choice must expand beyond a single-line capsule")
        #expect(a.dataProvider?.data != b.dataProvider?.data, "The two fully rendered endings must be distinguishable")
    }

    @Test func reviewE1PeerSnapshotRemovalIsSettledNotChanged() async throws {
        let gateway = NativeGateway(), live = source(gateway)
        defer { live.close("otto") }
        let target = try await grant(live)
        gateway.review(listed: false)
        await live.refreshAsks("otto")
        #expect(await live.answerNativeAsk(target, answer: "Loop") == .settledElsewhere)
        #expect(gateway.posts.isEmpty)
    }

    @Test(arguments: [(409, "runtime_not_ready"), (409, "runtime_draining"), (409, "stale_generation"), (410, "not_found"), (400, "invalid_choice")])
    func reviewS1OnlyExactSettlementCodesSettle(_ failure: (Int, String)) async throws {
        let gateway = NativeGateway(), live = source(gateway)
        defer { live.close("otto") }
        let target = try await grant(live)
        gateway.configure(status: failure.0); gateway.review(error: failure.1)
        // Nothing settles. A clear no from the gateway (400) is said as one ("nothing was done"); the rest is unknown.
        // Either way the request is spent here and never sent again.
        #expect(await live.answerNativeAsk(target, answer: "Loop") == (failure.0 == 400 ? .refused : .unavailable))
        #expect(await live.answerNativeAsk(target, answer: "Loop") == .unavailable)
        #expect(gateway.posts.count == 1)
    }

    @Test func reviewS2FixtureRejectsRealPluginRefusalsAndReplays() async throws {
        let gateway = NativeGateway(approval: true)
        func post(_ body: [String: String]) async throws -> (Data, Int) {
            var request = URLRequest(url: URL(string: "https://example.com" + WatchAsksWire.path + "/ask-a?session=demo-session&bot=otto")!)
            request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            return try await gateway.fetch(request)
        }
        #expect(try await post(["choice": "sometimes"]).1 == 400)
        #expect(try await post(["answer": "yes"]).1 == 400)
        _ = try await post(["choice": "once"])
        let replay = try await post(["choice": "once"])
        #expect(replay.1 == 200)
        #expect((try JSONSerialization.jsonObject(with: replay.0) as? [String: Any])?["replayed"] as? Bool == true)
    }

    @Test func reviewS3RequestAndAttentionWordsNeverBecomeRosterPreview() {
        let ordinary = WatchMessage(id: "row-1", isUser: false, text: "A normal reply")
        let question = WatchMessage(id: "ask-private", isUser: false, text: "Invented confidential choice", askID: "ask-private")
        let hint = WatchMessage(id: "attention-phone", isUser: false, text: "Waiting for you")
        #expect(WatchPreview.line(of: [ordinary, question, hint]) == "A normal reply")
        #expect(WatchPreview.line(of: [question]) == nil)
    }

    @Test func reviewS2ReplayedReceiptDoesNotCauseAnotherClientEffect() async throws {
        let gateway = NativeGateway(), live = source(gateway)
        defer { live.close("otto") }
        let target = try await grant(live)
        gateway.seedReceipt(["answer": "Loop"], preserveInFlightSnapshot: true) // GET captured before the first delivery; POST sees its memo
        #expect(await live.answerNativeAsk(target, answer: "Loop") == .answered)
        #expect(await live.answerNativeAsk(target, answer: "Loop") == .unavailable)
        #expect(gateway.posts.count == 1)
    }

    @Test func reviewS2BotSwitchWithOpenSheetRevokesOldDecision() async throws {
        let gateway = NativeGateway(), live = source(gateway)
        defer { live.close("otto"); live.close("ivy") }
        let target = try await grant(live)
        live.close("otto"); live.open("ivy")
        #expect(await live.answerNativeAsk(target, answer: "Loop") == .unavailable)
        #expect(gateway.posts.isEmpty)
    }
}
