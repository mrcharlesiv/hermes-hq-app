#if DEBUG
import Foundation

/// DEBUG `-WatchDemoScreen liveQuestion|liveQuestionSheet|liveApproval|liveApprovalSheet`: the live source
/// (`LiveWatchConversationSource`) on a made-up gateway that answers in the Hermes HQ plugin's own format
/// (`GET /api/plugins/hermes-hq-push/watch/asks`, v2/docs/watch.md). Scout's chat waits on a question, Nova's on a
/// command approval; `…Sheet` opens its exact review snapshot full screen. Two pending rows exercise card binding.
/// No request leaves this fixture; decision POSTs are refused. `-WatchAskReplacementAfter <seconds>` replaces the
/// displayed generation while the sheet is open, without substituting a new request under the person's finger.
nonisolated enum WatchDemoLiveAsks {
    static let handoff = WatchHandoff(current: "demo-live", accounts: [
        WatchAccount(id: "demo-live", label: "Demo", url: "https://demo.example.com", bearer: "demo-token",
                     bots: [WatchRosterBot(profile: "scout", name: "Scout", session: "demo-scout"),
                            WatchRosterBot(profile: "nova", name: "Nova", session: "demo-nova")], rosterKnown: true)
    ])

    /// `GET /watch/asks` for Scout's chat: a question with three answers and room for the person's own.
    static let question = #"""
    {"ok": true, "session_id": "demo-scout", "working": true, "asks": [
      {"id": "c-demo-trail", "kind": "question", "question": "Which trail should I plan for?",
       "choices": ["The shorter loop by the lake", "The ridge path with the view", "Whichever is less muddy"],
       "multi_select": false, "allows_text": true, "timeout_s": 600, "execution_generation": 1},
      {"id": "c-demo-time", "kind": "question", "question": "When should the walk start?",
       "choices": ["Morning", "Afternoon"], "multi_select": false, "allows_text": false, "execution_generation": 1}]}
    """#

    /// `GET /watch/asks` for Nova's chat: a command approval with all four of Hermes's choices.
    static let approval = #"""
    {"ok": true, "session_id": "demo-nova", "working": true, "asks": [
      {"id": "req-demo-build", "kind": "approval", "command": "cd /tmp/demo && rm -rf ./build && make build",
       "whole_command": true, "description": "Recursive delete in the project folder",
       "summary": "cd /tmp/demo && rm -rf ./build && make build", "choices": ["once", "session", "always", "deny"],
       "edit": false, "execution_generation": 1},
      {"id": "req-demo-second", "kind": "approval", "command": "printf 'Second request\\n'",
       "whole_command": true, "description": "Second approval: print a summary", "choices": ["once", "deny"],
       "edit": false, "execution_generation": 1}]}
    """#

    private static func page(_ rows: [(String, String)], session: String) -> Data {
        let messages = rows.enumerated().map { index, row in ["id": index + 1, "role": row.0, "content": row.1] as [String: Any] }
        return (try? JSONSerialization.data(withJSONObject: [
            "session_id": session, "messages": messages,
            "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": messages.count]])) ?? Data()
    }

    private static let readStarted = Date()

    private static func listing(question isQuestion: Bool) -> String {
        let original = isQuestion ? question : approval
        let args = ProcessInfo.processInfo.arguments
        guard let flag = args.firstIndex(of: "-WatchAskReplacementAfter"), args.indices.contains(flag + 1),
              let delay = Double(args[flag + 1]), Date().timeIntervalSince(readStarted) >= delay else { return original }
        // Same immutable ID, a different generation and content: the open sheet must close, not substitute it.
        return original.replacingOccurrences(of: "\"execution_generation\": 1", with: "\"execution_generation\": 2")
            .replacingOccurrences(of: "Which trail should I plan for?", with: "This is a replacement question.")
            .replacingOccurrences(of: "Second approval: print a summary", with: "This is a replacement approval.")
    }

    static let fetch: LiveWatchConversationSource.Fetch = { request in
        try await WatchDemoCardCases.shared.hold(request)
        if let answer = WatchDemoCardCases.shared.fetch(request) { return answer }
        if ProcessInfo.processInfo.arguments.contains("-WatchNativeAnswers") { return WatchDemoNativeAsks.shared.fetch(request) }
        if let fixture = cardFixture(request) { return fixture }
        let path = request.url?.path ?? ""
        let query = request.url?.query ?? ""
        if request.httpMethod == "POST", path.hasPrefix(WatchAsksWire.path + "/") {
            return (Data(#"{"ok":false,"error":"review_only"}"#.utf8), 405)
        }
        switch path {
        case "/api/auth/me":
            return (Data(#"{"user": "me"}"#.utf8), 200)
        case WatchAsksWire.path:
            if ProcessInfo.processInfo.arguments.contains("-WatchVoiceCapSwitch") {
                return (Data(#"{"ok":true,"working":false,"asks":[]}"#.utf8), 200)
            }
            return (Data(listing(question: query.contains("demo-scout")).utf8), 200)
        case "/api/sessions/demo-scout/messages":
            return (page([("user", "Plan a quiet afternoon walk for Saturday."),
                          ("assistant", "Happy to. Two trails start near you.")], session: "demo-scout"), 200)
        case "/api/sessions/demo-nova/messages":
            return (page([("user", "Clean the build folder and build again."),
                          ("assistant", "I'll clear the old build first.")], session: "demo-nova"), 200)
        default:
            return (Data(#"{"detail": "Not Found"}"#.utf8), 404)
        }
    }

    /// DEBUG fixture matrix: production wire and renderer, invented arguments only.
    static var cardKind: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-WatchCardKind"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    private static func cardFixture(_ request: URLRequest) -> (Data, Int)? {
        guard let kind = cardKind else { return nil }
        let path = request.url?.path ?? ""
        if request.httpMethod != "GET" { return (Data(), 405) }
        func data(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
        if path == WatchAsksWire.path {
            var asks: [[String: Any]] = []
            if ["question", "approval", "private", "unknownAsk", "multiple"].contains(kind) {
                asks = [["id": "fixture-a", "kind": kind == "multiple" ? "question" : kind,
                         "question": "Synthetic question", "command": "echo fixture", "choices": ["once", "deny"]]]
                if kind == "multiple" { asks.append(["id": "fixture-b", "kind": "future", "question": "Not for display"]) }
            }
            return (data(["ok": true, "working": false, "asks": asks]), kind == "absentPlugin" ? 404 : 200)
        }
        guard path.hasSuffix("/messages") else { return nil }
        var rows: [[String: Any]] = []
        let nonHistory = ["question", "approval", "private", "unknownAsk", "multiple", "empty", "phoneHint", "staleHint", "absentPlugin", "browserHint", "deviceHint"]
        if !nonHistory.contains(kind) {
            let args: [String: Any] = ["app": "Mail", "body": "Invented private preview", "products": [["title": "Trail pack", "price": 25, "currency": "USD"]],
                                       "flights": [["origin": "AAA", "destination": "BBB", "price": 90, "currency": "USD"]],
                                       "hotels": [["name": "Example Inn", "price": 60, "currency": "USD"]]]
            var call: [String: Any] = ["id": "fixture-call", "name": kind, "arguments": args]
            if kind == "malformed" { call["name"] = "show_products"; call["arguments"] = "{" }
            if kind == "typedUnknown" { call["display_kind"] = "future_card" }
            if kind == "held" || kind == "failed" { call["name"] = "tasks_offer"; call["state"] = kind }
            rows = [["id": 1, "role": "assistant", "content": "", "tool_calls": [call]]]
            if kind == "plugin_card" { rows[0]["display_kind"] = "plugin_card"; rows[0]["tool_calls"] = [] }
            if WatchCards.cards(inRow: rows[0]).isEmpty {
                rows.append(["id": 2, "role": "assistant", "content": "Routine step folded."])
            }
        }
        return (data(["session_id": "demo-scout", "messages": rows, "pagination": ["returned": rows.count]]), 200)
    }

    @MainActor static func store(defaults: UserDefaults) -> WatchStore {
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .bots, defaults: defaults,
                               live: { account in
                                   let source = LiveWatchConversationSource(account: account, relay: WatchDemoRelay(), fetch: fetch)
                                   if cardKind == "browserHint" || cardKind == "deviceHint" {
                                       Task { @MainActor in
                                           try? await Task.sleep(for: .seconds(1))
                                           source.handoverHint = WatchEventsWire.handover(tool: cardKind == "browserHint" ? "browser_ask_user" : "device_location")
                                           source.rebuildBots(); source.changed()
                                       }
                                   }
                                   return source
                               },
                               faces: WatchDemoGateways.face)
        if ProcessInfo.processInfo.arguments.contains("-WatchVoiceCapSwitch") {
            var fixture = handoff
            var other = fixture.accounts[0]
            other.id = "demo-second"
            other.label = "Second gateway"
            other.url = "https://second.example.com"
            fixture.accounts.append(other)
            store.take(fixture)
        } else {
            var fixture = handoff
            if WatchDemoCardCases.name != nil || ProcessInfo.processInfo.arguments.contains("-WatchAskLongChat") {
                fixture.accounts[0].reviewBinding = "00000000-0000-0000-0000-000000000001"
            }
            if cardKind != nil {
                fixture.accounts[0].cardHandoffVersion = 3
                fixture.accounts[0].reviewBinding = "00000000-0000-0000-0000-000000000001"
                if cardKind == "phoneHint" || cardKind == "staleHint" {
                    fixture.accounts[0].bots[0].attention = true
                    fixture.accounts[0].bots[0].attentionSession = "demo-scout"
                    fixture.accounts[0].bots[0].attentionObservedAt = Date().timeIntervalSince1970 - (cardKind == "staleHint" ? 3600 : 0)
                }
            }
            store.take(fixture)
        }
        return store
    }
}

/// A shortened, synthetic cap for simulator owner-switch checks. No microphone or transcription service.
@MainActor struct WatchDemoCappedEngine: WatchDictationEngine {
    func events() -> AsyncStream<WatchDictationEvent> {
        AsyncStream { continuation in
            let task = Task {
                try? await Task.sleep(for: .seconds(2))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    func transcribe() async throws -> String { "Keep this draft on its original gateway." }
}

/// Sends nowhere (the live-asks demo has no iPhone).
@MainActor struct WatchDemoRelay: WatchRelay {
    func send(_ message: WatchRelayMessage) async throws {}
}
#endif
