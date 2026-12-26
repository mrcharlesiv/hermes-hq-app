import Foundation
import Testing
@testable import HermesWatch

// Synthetic shared prompts only. A shared prompt is not a Desktop server-request projection.
private let session = "20260101_090000_aa0001"
private let asksPath = WatchAsksWire.path
private let questionJSON = #"{"ok":true,"working":true,"asks":[{"id":"q-a","kind":"question","question":"Choose a trail","choices":["Loop","Ridge"],"allows_text":false}]}"#
private let approvalJSON = #"{"ok":true,"working":true,"asks":[{"id":"a-a","kind":"approval","command":"echo sample","description":"Print a sample","choices":["once","session","always","deny"],"whole_command":true}]}"#
private let emptyJSON = #"{"ok":true,"working":false,"asks":[]}"#

nonisolated private final class AsksGateway: @unchecked Sendable {
    struct Call { var method: String; var path: String; var query: String }
    private let lock = NSLock()
    private var routes: [String: (Data, Int)] = [:]
    private var log: [Call] = []
    func set(_ method: String, _ path: String, _ body: String, _ status: Int = 200) {
        lock.withLock { routes[method + " " + path] = (Data(body.utf8), status) }
    }
    var calls: [Call] { lock.withLock { log } }
    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            let method = request.httpMethod ?? "GET", path = request.url?.path ?? ""
            let answer = self.lock.withLock {
                self.log.append(Call(method: method, path: path, query: request.url?.query ?? ""))
                return self.routes[method + " " + path] ?? (Data(), 404)
            }
            if answer.1 == -1 { throw URLError(.timedOut) }
            return answer
        }
    }
}
@MainActor private final class Taps { var all: [WatchAskHaptic] = [] }
@MainActor private struct StubAsksRelay: WatchRelay { func send(_ message: WatchRelayMessage) async throws {} }
@MainActor private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}
@MainActor private func liveSource(_ gateway: AsksGateway, taps: Taps = Taps(), fetchOverride: LiveWatchConversationSource.Fetch? = nil) -> LiveWatchConversationSource {
    gateway.set("GET", "/api/auth/me", #"{"user":"me"}"#)
    gateway.set("GET", "/api/sessions/\(session)/messages", #"{"session_id":"\#(session)","messages":[],"pagination":{"limit":30,"offset":0,"order":"latest","returned":0}}"#)
    let account = WatchAccount(id: "acct-1", label: "Studio", url: "https://hermes.example.com", bearer: "demo-token",
                               bots: [.init(profile: "otto", name: "Otto", session: session)])
    let source = LiveWatchConversationSource(account: account, relay: StubAsksRelay(), fetch: fetchOverride ?? gateway.fetch)
    source.askInterval = .milliseconds(20)
    source.asksIdle = .seconds(30)
    source.idleRefresh = .seconds(30)
    source.isActive = { true }
    source.haptic = { taps.all.append($0) }
    return source
}

@Suite("Watch asks wire") struct WatchAsksWireTests {
    @Test func questionAndApprovalDecodeForReview() throws {
        guard case .asks(let questions, let working) = WatchAsksWire.listing(status: 200, body: Data(questionJSON.utf8)),
              case .asks(let approvals, _) = WatchAsksWire.listing(status: 200, body: Data(approvalJSON.utf8)) else {
            Issue.record("not a list"); return
        }
        #expect(working)
        let question = try #require(questions.first).message()
        #expect(question.askID == "q-a" && question.asksQuestion)
        #expect(question.question?.options == ["Loop", "Ridge"])
        let approval = try #require(approvals.first).message()
        #expect(approval.approval && approval.command == "echo sample")
        #expect(approval.approvalChoices == [.runOnce, .allowForChat, .alwaysAllow, .reject])
    }

    @Test func emptyUnsupportedAndMalformedAreDistinct() {
        #expect(WatchAsksWire.listing(status: 200, body: Data(emptyJSON.utf8)) == .asks([], working: false))
        #expect(WatchAsksWire.listing(status: 404, body: Data()) == .unsupported)
        #expect(WatchAsksWire.listing(status: 501, body: Data()) == .unsupported)
        #expect(WatchAsksWire.listing(status: 500, body: Data()) == .unavailable)
        #expect(WatchAsksWire.listing(status: 200, body: Data("[]".utf8)) == .unavailable)
        #expect(WatchAsksWire.discovery(status: 200, body: Data(emptyJSON.utf8)).contains("state=listed working=false"))
        #expect(WatchAsksWire.discovery(status: 404, body: Data()).contains("hidden=unsupported_route"))
        #expect(WatchAsksWire.discovery(status: 200, body: Data("[]".utf8)).contains("hidden=malformed"))
        #expect(WatchAsksWire.discovery(status: 503, body: Data()).contains("hidden=http_error"))
        #expect(WatchAsksWire.listing(status: 404, body: Data(#"{"ok":false,"error":"not_found"}"#.utf8)) == .unavailable)
    }

    @Test func unsupportedKindsAndMalformedRowsAreHiddenWithoutLeakingTheirText() {
        let body = Data(#"{"asks":[{"id":"x","kind":"secret","question":"private payload"},{"kind":"question","question":"no id"},{"id":"a","kind":"approval","choices":["unknown"]},{"id":"q","kind":"question","question":"Choose","choices":[]}]}"#.utf8)
        guard case .asks(let asks, _) = WatchAsksWire.listing(status: 200, body: body) else { Issue.record("not a list"); return }
        #expect(asks.count == 4)
        #expect(asks[0].text == "Review on iPhone")
        let trace = WatchAsksWire.discovery(status: 200, body: body)
        #expect(trace.contains("count=4") && trace.contains("hidden_unsupported_or_malformed=2"))
        #expect(trace.contains("srq=not_covered") && !trace.contains("private payload") && !trace.contains("secret"))
    }

    @Test(arguments: [nil, 0, 200, 400, 401, 409, 410, 500, 502, 503, 504] as [Int?])
    func noDecisionOutcomeAuthorizesAutomaticRetry(_ status: Int?) {
        #expect(!WatchAsksWire.worthRetrying(status: status))
    }

    @Test func storedAskToActIsExplicitReviewNotAPromptOrReadyReply() throws {
        let cards = WatchCards.cards(forCall: ["name": "ask_to_act", "args": ["title": "Review a plan", "body": "Example details"]])
        let card = try #require(cards.first)
        #expect(cards.count == 1 && card.kind == .unsupported)
        #expect(card.title == "Decision · Review on iPhone")
    }

    @Test @MainActor func attentionSurvivesReadCloseAndUnsupportedThenSettlesOnlyOnFreshSnapshot() async {
        let gateway = AsksGateway()
        gateway.set("GET", asksPath, questionJSON)
        let source = liveSource(gateway)
        source.open("otto")
        await eventually { source.messages(in: "otto").contains { $0.askID == "q-a" } }
        source.markRead("otto")
        #expect(source.bots.first?.attention == true)
        #expect(source.bots.first?.unread == 0)
        source.close("otto")
        #expect(source.bots.first?.attention == true)
        gateway.set("GET", asksPath, "", 404)
        source.open("otto")
        await source.refreshAsks("otto")
        #expect(source.messages(in: "otto").first(where: { $0.askID == "q-a" })?.reviewStale == true)
        #expect(source.bots.first?.attention == true)
        source.close("otto")
        gateway.set("GET", asksPath, emptyJSON)
        source.open("otto")
        await eventually { !source.messages(in: "otto").contains { $0.askID != nil } }
        #expect(source.bots.first?.attention == false)
        #expect(gateway.calls.allSatisfy { $0.method == "GET" })
        source.close("otto")
    }

    @Test @MainActor func exactPhoneHintWithZeroBubblesIsChatOnlyAndAgeIsPreserved() async {
        let bot = WatchRosterBot(profile: "otto", name: "Otto", session: session, attention: true,
                                 attentionSession: session, attentionObservedAt: 1)
        let account = WatchAccount(id: "account-a", label: "Demo", url: "https://example.com", bearer: "fixture", bots: [bot])
        let source = LiveWatchConversationSource(account: account, relay: StubAsksRelay(), fetch: { _ in (Data(), 404) })
        source.open("otto")
        // Nothing is said before the chat's own reading has come back: it may be a question with its own card.
        #expect(!source.messages(in: "otto").contains { $0.id == "attention-phone" })
        await eventually { source.messages(in: "otto").contains { $0.id == "attention-phone" } }
        let hint = source.messages(in: "otto").first { $0.id == "attention-phone" }
        #expect(hint?.text == "Check on iPhone")
        #expect(hint?.askID == nil && hint?.cards.isEmpty == true)
        #expect(source.bots.first?.attention == true)
        source.markRead("otto")
        #expect(source.bots.first?.attention == true)
        source.close("otto")
    }

    @Test @MainActor func freshPhoneHintHasAShortTitleAndNoAnswerAuthority() async {
        let bot = WatchRosterBot(profile: "otto", name: "Otto", session: session, attention: true,
                                 attentionSession: session, attentionObservedAt: Date().timeIntervalSince1970)
        let account = WatchAccount(id: "account-a", label: "Demo", url: "https://example.com", bearer: "fixture", bots: [bot])
        let source = LiveWatchConversationSource(account: account, relay: StubAsksRelay(), fetch: { _ in (Data(), 404) })
        source.open("otto")
        defer { source.close("otto") }
        await eventually { source.messages(in: "otto").contains { $0.id == "attention-phone" } }
        let hint = source.messages(in: "otto").first { $0.id == "attention-phone" }
        #expect(hint?.text == "Waiting for you")
        #expect(hint?.askID == nil && hint?.cards.isEmpty == true)
    }

    @Test func sharedPromptsDoNotEstablishDesktopSRQCoverage() {
        let body = Data(#"{"ok":true,"working":true,"open_requests":[{"method":"clarify","id":"srq-example"}],"asks":[]}"#.utf8)
        #expect(WatchAsksWire.listing(status: 200, body: body) == .asks([], working: true))
        #expect(WatchAsksWire.discovery(status: 200, body: body).contains("srq=not_covered"))
    }
}

private actor AskReadGate {
    private var first = true
    private var held: CheckedContinuation<Void, Never>?
    var isHolding: Bool { held != nil }
    func pauseFirst() async {
        guard first else { return }
        first = false
        await withCheckedContinuation { held = $0 }
    }
    func resume() { held?.resume(); held = nil }
}

@MainActor private struct CappedDraftEngine: WatchDictationEngine {
    func events() -> AsyncStream<WatchDictationEvent> { AsyncStream { $0.finish() } }
    func transcribe() async throws -> String { "A local voice draft" }
}

@MainActor private final class RecordingAsksRelay: WatchRelay {
    var messages: [WatchRelayMessage] = []
    func send(_ message: WatchRelayMessage) async throws { messages.append(message) }
}

@Suite("Watch live asks") @MainActor struct LiveWatchAsksTests {
    @Test func nilSessionRefusalKeepsVoiceDraft() async throws {
        let gateway = AsksGateway()
        let source = liveSource(gateway)
        var account = source.account
        account.bots[0].session = nil
        source.update(account: account)
        let defaults = try #require(UserDefaults(suiteName: "watch-no-session-\(UUID().uuidString)"))
        let store = WatchStore(source: source, defaults: defaults)
        let owner = store.voiceOwner(in: "otto")
        let dictation = WatchDictation()
        dictation.start(engine: CappedDraftEngine(), autoSend: false, dispatching: { await store.sendDraft($0, in: "otto", owner: owner) })
        await eventually { dictation.phase == .review }
        dictation.finish()
        await eventually { dictation.draftNotice != nil }
        #expect(dictation.phase == .review && dictation.draft == "A local voice draft")
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    @Test func pendingQuestionDuringPreSendReadRestoresVoiceDraft() async throws {
        let gateway = AsksGateway(), gate = AskReadGate(), relay = RecordingAsksRelay()
        let initial = liveSource(gateway)
        gateway.set("GET", asksPath, emptyJSON)
        let fetch = gateway.fetch
        let source = LiveWatchConversationSource(account: initial.account, relay: relay, fetch: { request in
            if request.url?.path.hasSuffix("/messages") == true { await gate.pauseFirst() }
            return try await fetch(request)
        })
        source.stream.enabled = false
        let defaults = try #require(UserDefaults(suiteName: "watch-preflight-draft-\(UUID().uuidString)"))
        let store = WatchStore(source: source, defaults: defaults)
        defer { store.close("otto") }
        let owner = store.voiceOwner(in: "otto")
        let dictation = WatchDictation()
        dictation.start(engine: CappedDraftEngine(), autoSend: false, dispatching: { await store.sendDraft($0, in: "otto", owner: owner) })
        await eventually { dictation.phase == .review }
        dictation.finish()
        for _ in 0..<200 { if await gate.isHolding { break }; try await Task.sleep(for: .milliseconds(10)) }
        store.open("otto")
        gateway.set("GET", asksPath, questionJSON)
        await source.refreshAsks("otto")
        await gate.resume()
        await eventually { !dictation.dispatching }
        #expect(dictation.phase == .review && dictation.draft == "A local voice draft")
        #expect(dictation.draftNotice != nil)
        #expect(relay.messages.isEmpty)
    }

    @Test func transcriptionRefusesChangedLoginWithoutUploading() async throws {
        let gateway = AsksGateway(), source = liveSource(AsksGateway())
        let bound = LiveWatchConversationSource(account: source.account, relay: RecordingAsksRelay(), fetch: gateway.fetch)
        let owner = bound.account
        var fresh = owner
        fresh.bearer = "different-demo-token"
        bound.update(account: fresh)
        do {
            _ = try await bound.transcribe(Data([1, 2]), mime: "audio/m4a", in: "otto", admittedAccount: owner)
            Issue.record("changed login accepted an audio upload")
        } catch { #expect(error as? WatchDictationFailure == .signInExpired) }
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    // Protects: nothing made for the old sign-in is sent under the new one. The chat itself stays (same person).
    @Test func aRenewedSignInKeepsTheChatAndNeverTakesWordsMadeForTheOldOne() throws {
        let gateway = AsksGateway()
        let source = liveSource(gateway)
        let defaults = try #require(UserDefaults(suiteName: "watch-owner-state-\(UUID().uuidString)"))
        let store = WatchStore(source: source, defaults: defaults)
        store.open("otto")
        defer { store.close("otto") }
        let owner = store.voiceOwner(in: "otto")
        var fresh = source.account
        fresh.bearer = "another-demo-token"
        source.update(account: fresh)
        #expect(!store.ownerChanged(in: "otto"))
        #expect(!store.send("Made before the renewal", in: "otto", owner: owner))
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    @Test func loginReplacementBetweenLocalAdmissionAndTaskStartNeverRelaysToNewOwner() async throws {
        let gateway = AsksGateway()
        gateway.set("GET", asksPath, emptyJSON)
        let initial = liveSource(gateway), relay = RecordingAsksRelay()
        let source = LiveWatchConversationSource(account: initial.account, relay: relay, fetch: gateway.fetch)
        source.stream.enabled = false
        let name = "watch-voice-admission-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WatchStore(source: source, defaults: defaults)
        store.open("otto")
        defer { store.close("otto") }
        await eventually { gateway.calls.contains { $0.path == asksPath } }
        let owner = store.voiceOwner(in: "otto")
        #expect(store.send("An admitted draft", in: "otto", owner: owner))
        var replacement = source.account
        replacement.bearer = "replacement-login"
        replacement.reviewBinding = UUID().uuidString
        source.update(account: replacement) // no suspension before the queued send task starts
        try await Task.sleep(for: .milliseconds(100))
        #expect(relay.messages.isEmpty)
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    @Test func refreshHintDuringHeldReadIsCoalescedAndOldReadCannotRestoreCards() async throws {
        let gateway = AsksGateway(), gate = AskReadGate()
        gateway.set("GET", asksPath, questionJSON)
        let base = gateway.fetch
        let source = liveSource(gateway, fetchOverride: { request in
            let answer = try await base(request)
            if request.url?.path == WatchAsksWire.path { await gate.pauseFirst() }
            return answer
        })
        source.open("otto")
        defer { source.close("otto") }
        for _ in 0..<200 {
            if await gate.isHolding { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.isHolding)
        gateway.set("GET", asksPath, approvalJSON)
        await source.refreshAsks("otto") // SSE hint while the earlier GET is still held
        #expect(gateway.calls.filter { $0.path == asksPath }.count == 1, "no concurrent GET to reverse")
        await gate.resume()
        await eventually { source.messages(in: "otto").contains { $0.askID == "a-a" } }
        #expect(!source.messages(in: "otto").contains { $0.askID == "q-a" })
        #expect(gateway.calls.filter { $0.path == asksPath }.count >= 2, "hint is not dropped")
    }

    @Test func loginBindingChangeFencesLateReadEvenWithSameProfileAndSession() async throws {
        let gateway = AsksGateway(), gate = AskReadGate()
        gateway.set("GET", asksPath, questionJSON)
        let base = gateway.fetch
        let source = liveSource(gateway, fetchOverride: { request in
            let answer = try await base(request)
            if request.url?.path == WatchAsksWire.path { await gate.pauseFirst() }
            return answer
        })
        source.open("otto")
        defer { source.close("otto") }
        for _ in 0..<200 {
            if await gate.isHolding { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        gateway.set("GET", asksPath, approvalJSON)
        var fresh = source.account
        fresh.reviewBinding = UUID().uuidString
        source.update(account: fresh)
        await eventually { source.messages(in: "otto").contains { $0.askID == "a-a" } }
        await gate.resume()
        try await Task.sleep(for: .milliseconds(50))
        #expect(!source.messages(in: "otto").contains { $0.askID == "q-a" })
    }

    @Test(arguments: [false, true]) func cappedDraftSurvivesGatewaySwitchOrNewQuestion(_ switchGateway: Bool) async throws {
        let gateway = AsksGateway()
        gateway.set("GET", asksPath, emptyJSON)
        let source = liveSource(gateway)
        var other = source.account
        other.id = "acct-2"
        other.url = "https://second.example.com"
        other.reviewBinding = UUID().uuidString
        other.rosterKnown = true
        let name = "watch-voice-owner-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WatchStore(source: source, defaults: defaults,
            handoff: WatchHandoff(current: source.account.id, accounts: [source.account, other]),
            live: { LiveWatchConversationSource(account: $0, relay: StubAsksRelay(), fetch: gateway.fetch) })
        store.open("otto")
        defer { store.close("otto"); source.close("otto") }
        await eventually { gateway.calls.contains { $0.path == asksPath } }
        let owner = store.voiceOwner(in: "otto")
        let dictation = WatchDictation()
        dictation.start(engine: CappedDraftEngine(), autoSend: false, admitting: { store.send($0, in: "otto", owner: owner) })
        await eventually { dictation.phase == .review }
        #expect(dictation.draft == "A local voice draft")
        if switchGateway {
            store.selectGateway(other.id)
            #expect(store.readingGateway?.id == other.id)
        } else {
            gateway.set("GET", asksPath, questionJSON)
            await source.refreshAsks("otto")
            #expect(store.state(in: "otto") == .awaitingAnswer)
        }
        dictation.finish()
        #expect(dictation.phase == .review && dictation.draft == "A local voice draft")
        #expect(dictation.draftNotice != nil)
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    @Test func lateReadFromPreviousOpenCannotReplaceCurrentCards() async throws {
        let gateway = AsksGateway(), gate = AskReadGate()
        gateway.set("GET", asksPath, questionJSON)
        let base = gateway.fetch
        let source = liveSource(gateway, fetchOverride: { request in
            let answer = try await base(request)
            if request.url?.path == WatchAsksWire.path { await gate.pauseFirst() }
            return answer
        })
        source.open("otto")
        for _ in 0..<200 {
            if await gate.isHolding { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gate.isHolding)
        source.close("otto")
        gateway.set("GET", asksPath, approvalJSON)
        source.open("otto")
        defer { source.close("otto") }
        await eventually { source.messages(in: "otto").contains { $0.askID == "a-a" } }
        await gate.resume()
        try await Task.sleep(for: .milliseconds(60))
        #expect(source.messages(in: "otto").contains { $0.askID == "a-a" })
        #expect(!source.messages(in: "otto").contains { $0.askID == "q-a" })
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    @Test func replacementGenerationAndRemovalRevokeTheExactSnapshot() async throws {
        let gateway = AsksGateway()
        gateway.set("GET", asksPath, questionJSON)
        let source = liveSource(gateway)
        source.open("otto")
        defer { source.close("otto") }
        await eventually { source.messages(in: "otto").contains { $0.askID == "q-a" } }
        let owner = WatchOpenTarget(gateway: "owner", profile: "otto", session: session, row: nil)
        let original = try #require(source.messages(in: "otto").first { $0.askID == "q-a" })
        let snapshot = WatchRequestPresentation(message: original, owner: owner)
        await source.refreshAsks("otto")
        #expect(snapshot.matches(source.messages(in: "otto"), owner: owner))
        gateway.set("GET", asksPath, questionJSON.replacingOccurrences(of: "\"kind\":\"question\"", with: "\"kind\":\"question\",\"execution_generation\":2"))
        await source.refreshAsks("otto")
        let replacement = try #require(source.messages(in: "otto").first { $0.askID == "q-a" })
        #expect(replacement.askGeneration == 2)
        #expect(replacement.askIncarnation != original.askIncarnation)
        #expect(!snapshot.matches(source.messages(in: "otto"), owner: owner))
        gateway.set("GET", asksPath, emptyJSON)
        await source.refreshAsks("otto")
        gateway.set("GET", asksPath, questionJSON)
        await source.refreshAsks("otto")
        #expect(source.messages(in: "otto").first { $0.askID == "q-a" }?.askIncarnation != original.askIncarnation)
    }

    // These replace the old rearming / automatic retry expectations. No answer response, including a purported
    // success or lost ACK, may make an unbound direct card actionable.
    @Test(arguments: [-1, 200, 409, 410, 500, 502, 503, 504])
    func unboundQuestionsAndEveryApprovalChoiceNeverPostOrCelebrate(_ postStatus: Int) async throws {
        let gateway = AsksGateway(), taps = Taps()
        gateway.set("GET", asksPath, questionJSON)
        gateway.set("POST", asksPath + "/q-a", #"{"ok":true,"status":"resolved","id":"q-a","kind":"question"}"#, postStatus)
        let source = liveSource(gateway, taps: taps)
        source.open("otto")
        defer { source.close("otto") }
        await eventually { source.messages(in: "otto").contains { $0.askID == "q-a" } }
        let card = try #require(source.messages(in: "otto").first { $0.askID == "q-a" })
        #expect(!source.answer("Ridge", toQuestion: card.id, in: "otto"))
        #expect(!source.answer("Loop", toQuestion: card.id, in: "otto"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(source.messages(in: "otto").contains(card))
        #expect(source.messages(in: "otto").first { $0.id == card.id }?.question?.answer == nil)
        gateway.set("GET", asksPath, approvalJSON)
        await source.refreshAsks("otto")
        for choice in WatchApprovalChoice.allCases { source.approve(choice.receiptName, in: "otto") }
        try await Task.sleep(for: .milliseconds(50))
        #expect(source.messages(in: "otto").contains { $0.approval })
        #expect(!gateway.calls.contains { $0.method == "POST" })
        #expect(!taps.all.contains(.sent) && !taps.all.contains(.failed))
        let read = try #require(gateway.calls.first { $0.path == asksPath })
        #expect(read.query.contains("session=\(session)") && read.query.contains("bot=otto") && !read.query.contains("profile="))
    }

    @Test func failureDoesNotRearmOrFabricateSettlement() async throws {
        let gateway = AsksGateway(), taps = Taps()
        gateway.set("GET", asksPath, questionJSON)
        let source = liveSource(gateway, taps: taps)
        source.open("otto")
        defer { source.close("otto") }
        await eventually { source.messages(in: "otto").contains { $0.askID == "q-a" } }
        let before = source.messages(in: "otto")
        gateway.set("GET", asksPath, "", 503)
        await source.refreshAsks("otto")
        let after = source.messages(in: "otto")
        #expect(after.map(\.id) == before.map(\.id))
        #expect(after.first(where: { $0.askID == "q-a" })?.reviewStale == true)
        #expect(after.first(where: { $0.askID == "q-a" })?.question?.answer == nil)
        #expect(taps.all.isEmpty)
        #expect(!source.answer("Ridge", toQuestion: "ask-q-a", in: "otto"))
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    @Test func omissionRemovesCardWithoutClaimingLocalSuccess() async {
        let gateway = AsksGateway(), taps = Taps()
        gateway.set("GET", asksPath, questionJSON)
        let source = liveSource(gateway, taps: taps)
        source.open("otto")
        defer { source.close("otto") }
        await eventually { source.messages(in: "otto").contains { $0.askID == "q-a" } }
        gateway.set("GET", asksPath, emptyJSON)
        await source.refreshAsks("otto")
        #expect(!source.messages(in: "otto").contains { $0.askID != nil })
        #expect(taps.all.isEmpty)
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }

    // A missing route is believed for minutes, not for ever (the gateway may be updated meanwhile): nothing is read in a
    // loop, and coming to the front asks exactly once more.
    @Test func anOlderPluginIsNotPolledAndIsAskedOnceMoreWhenTheAppComesToTheFront() async throws {
        let gateway = AsksGateway()
        let source = liveSource(gateway)
        source.open("otto")
        defer { source.close("otto") }
        await eventually { gateway.calls.contains { $0.path == asksPath } }
        try await Task.sleep(for: .milliseconds(150))
        let reads = gateway.calls.filter { $0.path == asksPath }.count
        try await Task.sleep(for: .milliseconds(150))
        #expect(gateway.calls.filter { $0.path == asksPath }.count == reads)
        source.resumed()
        try await Task.sleep(for: .milliseconds(150))
        #expect(gateway.calls.filter { $0.path == asksPath }.count == reads + 1)
        try await Task.sleep(for: .milliseconds(150))
        #expect(gateway.calls.filter { $0.path == asksPath }.count == reads + 1)
        #expect(source.messages(in: "otto").isEmpty)
    }

    @Test func storeLegacyAdaptersRemainReviewOnly() async throws {
        let gateway = AsksGateway()
        gateway.set("GET", asksPath, approvalJSON)
        let source = liveSource(gateway)
        let name = "watch-asks-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WatchStore(source: source, defaults: defaults)
        store.open("otto")
        defer { store.close("otto") }
        await eventually { store.pendingApproval(in: "otto") != nil }
        #expect(store.state(in: "otto") == .awaitingApproval)
        for choice in WatchApprovalChoice.allCases { store.approve(choice, in: "otto") }
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.pendingApproval(in: "otto")?.askID == "a-a")
        #expect(!gateway.calls.contains { $0.method == "POST" })
    }
}

@Suite("Watch request presentation binding") @MainActor struct WatchRequestPresentationTests {
    private let owner = WatchOpenTarget(gateway: "owner-a", profile: "otto", session: "chat-a", row: nil)

    @Test(arguments: ["quick tap", "accessibility activation"]) func renderedFallbackIsOneShotAndRevisionBound(_ input: String) {
        let message = WatchMessage(id: "ask-a", isUser: false, text: "Run?", approval: true, command: "echo sample", askID: "a")
        let rendered = WatchRequestPresentation(message: message, owner: owner)
        var touch = WatchRequestTouch()
        let accepted = touch.activate(current: rendered, renderedRevision: 7, currentRevision: 7)
        let duplicate = touch.activate(current: rendered, renderedRevision: 7, currentRevision: 7)
        #expect(accepted?.cardKey == rendered.cardKey && duplicate == nil, "\(input) uses the rendered card once")
        var stale = WatchRequestTouch()
        let refused = stale.activate(current: rendered, renderedRevision: 7, currentRevision: 8)
        #expect(refused == nil)
    }

    @Test func pressReleaseReplacementMissingSnapshotAndDoubleActivationFailClosed() {
        let first = WatchMessage(id: "ask-a", isUser: false, text: "Run?", approval: true, command: "echo A", askID: "a", askIncarnation: "incarnation-a")
        var replacement = first
        replacement.askIncarnation = "incarnation-b"
        let original = WatchRequestPresentation(message: first, owner: owner)
        let fresh = WatchRequestPresentation(message: replacement, owner: owner)
        var touch = WatchRequestTouch()
        let missing = touch.activate(current: original)
        #expect(missing == nil)
        touch.press(original)
        let changed = touch.activate(current: fresh)
        #expect(changed == nil)
        touch.press(original)
        let accepted = touch.activate(current: original)
        let duplicate = touch.activate(current: original)
        #expect(accepted?.message == first && duplicate == nil)
        #expect(original.cardKey != fresh.cardKey)
    }

    @Test func secondApprovalAndFirstQuestionFreezeTheTappedItem() {
        let a = WatchMessage(id: "ask-a", isUser: false, text: "A", approval: true, command: "echo A", askID: "a")
        let b = WatchMessage(id: "ask-b", isUser: false, text: "B", approval: true, command: "echo B", askID: "b")
        let first = WatchMessage(id: "ask-q1", isUser: false, text: "First?", question: .init(options: ["Yes"]), askID: "q1")
        let last = WatchMessage(id: "ask-q2", isUser: false, text: "Last?", question: .init(options: ["No"]), askID: "q2")
        let approval = WatchRequestPresentation(message: b, owner: owner)
        let question = WatchRequestPresentation(message: first, owner: owner)
        #expect(approval.message == b && question.message == first)
        #expect(approval.matches([a, b, first, last], owner: owner))
        #expect(question.matches([a, b, first, last], owner: owner))
        #expect(!approval.matches([a, first, last], owner: owner))
        #expect(!question.matches([a, b, last], owner: owner))
    }

    @Test func replacementSameIDChangedCommandOrChoicesAndOtherOwnerInvalidate() {
        let a = WatchMessage(id: "ask-a", isUser: false, text: "Run?", approval: true, command: "echo A", askID: "a")
        var b = a
        b.command = "echo B"
        let snapshot = WatchRequestPresentation(message: a, owner: owner)
        #expect(!snapshot.matches([b], owner: owner))
        #expect(snapshot.digest != WatchRequestPresentation(message: b, owner: owner).digest)
        var other = owner
        other.gateway = "owner-b"
        #expect(!snapshot.matches([a], owner: other))
        var question = WatchMessage(id: "ask-q", isUser: false, text: "Choose?", question: .init(options: ["A", "B"]), askID: "q")
        let frozen = WatchRequestPresentation(message: question, owner: owner)
        question.question = .init(options: ["B", "A"])
        #expect(!frozen.matches([question], owner: owner))
    }
}
