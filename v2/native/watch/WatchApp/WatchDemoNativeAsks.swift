#if DEBUG
import Foundation

/// Invented, opt-in gateway fixture matching a44d160f ask_view, refusals and memo receipts. No command runs.
nonisolated final class WatchDemoNativeAsks: @unchecked Sendable {
    static let shared = WatchDemoNativeAsks()
    private let lock = NSLock()
    private var answered: Set<String> = []
    private var receipts: [String: [String: String]] = [:]
    private var postCount = 0
    var posts: Int { lock.withLock { postCount } }
    private let started = Date()
    static let longPrefix = String(repeating: "Follow the scenic trail past the bridge. ", count: 6)

    func fetch(_ request: URLRequest) -> (Data, Int) {
        let args = ProcessInfo.processInfo.arguments
        func json(_ value: [String: Any], _ status: Int = 200) -> (Data, Int) {
            ((try? JSONSerialization.data(withJSONObject: value)) ?? Data(), status)
        }
        func refusal(_ error: String, _ status: Int) -> (Data, Int) { json(["ok": false, "error": error], status) }
        let path = request.url?.path ?? ""
        let edit = args.contains("-WatchNativeEdit")
        let approval = edit || WatchDemoLiveAsks.cardKind == "approval" || (request.url?.query ?? "").contains("nova")
        let bot = (request.url?.query ?? "").contains("nova") ? "nova" : "scout"
        let session = "demo-" + bot
        let id = args.contains("-WatchAskLongChat") ? "srq-demo:q0" : approval ? "native-approval" : "native-question"
        let offered = edit ? ["once", "deny"] : ["once", "session", "always", "deny"]
        let receipt: [String: Any] = ["ok": true, "status": "resolved", "id": id, "kind": approval ? "approval" : "question"]
        if request.httpMethod == "POST", path.hasPrefix(WatchAsksWire.path + "/") {
            lock.withLock { postCount += 1 }
            if args.contains("-WatchNativeError") { return refusal("already_answered", 409) }
            if args.contains("-WatchNativeRuntimeError") { return refusal("runtime_draining", 409) }
            guard path == WatchAsksWire.path + "/" + id else { return refusal("ask_gone", 410) }
            guard request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/json") == true else { return refusal("unsupported_media_type", 415) }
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
            return lock.withLock {
                if answered.contains(id) {
                    guard let prior = receipts[id] else { return refusal("ask_gone", 410) }
                    return prior == response ? json(receipt.merging(["replayed": true]) { _, new in new }) : refusal("already_answered", 409)
                }
                guard kind == (approval ? "approval" : "question") else { return refusal("wrong_kind", 400) }
                if approval, !offered.contains(response["choice"] ?? "") { return refusal("invalid_choice", 400) }
                answered.insert(id); receipts[id] = response
                return json(receipt)
            }
        }
        switch path {
        case WatchEventsWire.capabilitiesPath:
            // The fake phone resolves through its own channel after the full watch sheet is opened.
            if args.contains("-WatchNativePeer") { lock.withLock { _ = answered.insert(id) } }
            return json(["ok": true, "authority": true, "features": ["questions": true, "approvals": true]])
        case WatchAsksWire.path where args.contains("-WatchAskLongChat"):
            // A compressed chat: the answer carries the chat's own id, not the newest segment's that was asked for.
            let delay = args.firstIndex(of: "-WatchAskAfter").flatMap { args.indices.contains($0 + 1) ? Double(args[$0 + 1]) : nil } ?? 0
            let waiting = Date().timeIntervalSince(started) >= delay && !lock.withLock { answered.contains("srq-demo:q0") }
            let ask: [String: Any] = ["id": "srq-demo:q0", "kind": "question", "question": "Which trail should I plan?",
                                      "choices": ["Loop", "Ridge"], "multi_select": false, "allows_text": true,
                                      "batch": ["index": 1, "of": 1]]
            return json(["ok": true, "session_id": "local-" + bot, "working": true, "asks": waiting && bot == "scout" ? [ask] : []])
        case "/api/sessions/demo-scout/messages" where args.contains("-WatchAskLongChat"):
            var rows: [[String: Any]] = (1...28).map { n in
                ["id": n, "role": n % 2 == 1 ? "user" : "assistant",
                 "content": n % 2 == 1 ? "Walk note \(n): what about the lake side?" : "Note \(n): the lake side is quiet and mostly flat."]
            }
            rows.append(["id": 29, "role": "user", "content": "Ask me which trail, with choices."])
            rows.append(["id": 30, "role": "assistant", "content": "", "tool_calls": [["id": "demo-call", "name": "clarify",
                         "arguments": ["question": "Which trail should I plan?", "choices": ["Loop", "Ridge"]]] as [String: Any]]])
            return json(["session_id": session, "messages": rows,
                         "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": rows.count]])
        case WatchAsksWire.path:
            let options = args.contains("-WatchNativeLong") ? [Self.longPrefix + "ALPHA", Self.longPrefix + "BRAVO"] : ["Loop", "Ridge"]
            var ask: [String: Any] = ["id": id, "kind": "question", "question": "Which trail should I plan?", "choices": options, "multi_select": false, "allows_text": true]
            if approval {
                let command = edit ? "write notes.md" : "printf 'Demo ready\\n'"
                ask = ["id": id, "kind": "approval", "description": edit ? "Edit a demo file" : "Print a demo", "command": command,
                       "summary": command, "whole_command": true, "choices": offered, "edit": edit]
            }
            return json(["ok": true, "session_id": session, "working": true, "asks": lock.withLock { answered.contains(id) } ? [] : [ask]])
        case "/api/auth/me": return json(["user": "demo"])
        default: return json(["session_id": session, "messages": [], "pagination": ["returned": 0]])
        }
    }
}
#endif
