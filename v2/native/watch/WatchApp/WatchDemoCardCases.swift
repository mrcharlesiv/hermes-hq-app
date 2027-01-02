#if DEBUG
import Foundation

/// DEBUG `-WatchCardCase <name>` (with `-WatchDemoScreen liveQuestion|liveQuestionSheet|liveApproval|liveApprovalSheet
/// -WatchNativeAnswers`): one kind of question or approval card on a made-up gateway that answers in the plugin's own
/// format, as deployed (0dbf200) and with `batch`, `jobs` and `approval_kind` (b9574ce). Nothing leaves the watch and
/// no command runs. `-WatchCardDraft <words>` puts the person's own words on the request screen, read back, as after
/// a dictation; `-WatchCardPicks <n>` ticks the first n choices of a several-choices question.
///
/// Questions (Scout): choice, open, several, batch, long, stored, storedLive, answered, secret, refused.
/// Approvals (Nova): command, once, longCommand, jobs, jobsNamed, schedule, scheduleCut, edit, beside, two.
/// Both: sending, unknown, elsewhere, notSent.
nonisolated final class WatchDemoCardCases: @unchecked Sendable {
    static let shared = WatchDemoCardCases()

    static var name: String? { argument("-WatchCardCase") }
    static var draft: String? { argument("-WatchCardDraft") }
    static var picks: Int { argument("-WatchCardPicks").flatMap(Int.init) ?? 0 }

    private static func argument(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), args.indices.contains(index + 1) else { return nil }
        return args[index + 1]
    }

    private let lock = NSLock()
    private var answered: [String] = []
    private var lost = false
    private var listedAt: Date?
    private static let request = "srq-0123456789ab"

    /// `sending`: the answer never comes back. `unknown`: the connection drops with the answer on its way and stays
    /// down, so nothing settles it.
    func hold(_ request: URLRequest) async throws {
        guard let name = Self.name else { return }
        let post = request.httpMethod == "POST" && (request.url?.path ?? "").hasPrefix(WatchAsksWire.path + "/")
        if name == "sending", post { try await Task.sleep(for: .seconds(600)) }
        if name == "unknown" {
            if post {
                lock.withLock { lost = true }
                try await Task.sleep(for: .milliseconds(600))
            }
            if lock.withLock({ lost }) { throw URLError(.networkConnectionLost) }
        }
        // `notSent`: twelve seconds after the watch first saw the request the gateway stops saying what it can do, so
        // a decision made then never leaves the watch.
        if name == "notSent", request.url?.path == WatchEventsWire.capabilitiesPath,
           let since = lock.withLock({ listedAt }), Date().timeIntervalSince(since) > 12 {
            throw URLError(.notConnectedToInternet)
        }
    }

    private static var batch: [[String: Any]] { [
        ["id": request + ":q0", "kind": "question", "question": "Which trail should I plan?",
         "choices": ["The shorter loop (Recommended)", "The ridge path"], "multi_select": false, "allows_text": true,
         "batch": ["index": 1, "of": 3]],
        ["id": request + ":q1", "kind": "question", "question": "Which days could you walk?",
         "choices": ["Friday (Recommended)", "Saturday", "Sunday"], "multi_select": true, "allows_text": true,
         "batch": ["index": 2, "of": 3]],
        ["id": request + ":q2", "kind": "question", "question": "Anything the group should bring?", "choices": [String](),
         "multi_select": false, "allows_text": true, "batch": ["index": 3, "of": 3]]] }

    private static func question(_ id: String, _ text: String, _ choices: [String], several: Bool = false) -> [String: Any] {
        ["id": id, "kind": "question", "question": text, "choices": choices, "multi_select": several, "allows_text": true]
    }

    private static func approval(_ command: String, _ description: String, _ choices: [String], whole: Bool = true,
                                 edit: Bool = false) -> [String: Any] {
        ["id": "demo-approval", "kind": "approval", "command": command, "whole_command": whole, "description": description,
         "summary": String(command.prefix(80)), "choices": choices, "edit": edit]
    }

    private static let jobsText = "Schedule these 2 jobs:\n1. Trail weather, every day at 07:00\n2. Pack list, Fridays at 18:00\nYou asked for a weekend plan."

    /// The rows `GET /watch/asks` lists for the case, before anything was answered.
    private static func rows(_ name: String, approvals: Bool) -> [[String: Any]] {
        if approvals {
            switch name {
            case "once": return [approval("osascript -e 'return \"save\"'", "AppleScript that may save or send", ["once", "deny"])]
            case "longCommand":
                let long = "printf '%s\\n' " + (1...400).map { "'trail note \($0)'" }.joined(separator: " ")
                return [approval(String(long.prefix(8_000)), "Print the trail notes", ["deny"], whole: false)]
            case "jobs":
                return [approval("<cronjob_manage> (schedule \"Trail weather\")", jobsText, ["once", "deny"])]
            case "jobsNamed":
                var row = approval("<cronjob_manage> (schedule \"Trail weather\")", jobsText, ["deny"])
                row["approval_kind"] = "schedule"
                row["jobs"] = [["index": 1, "name": "Trail weather"], ["index": 2, "name": "Pack list"]]
                return [row]
            case "schedule":
                var row = approval("<cronjob_manage> (schedule \"Trail weather\")",
                                   "Schedule Trail weather, every day at 07:00\nYou asked for a weekend plan.", ["once", "deny"])
                row["approval_kind"] = "schedule"
                return [row]
            case "edit": return [approval("write notes.md", "Edit the trail notes", ["once", "deny"], edit: true)]
            // One job whose text reaches the gateway's cut (1,000 characters, no mark): it may be cut.
            case "scheduleCut":
                let task = String(repeating: "Check the trail weather and the bus times, then write a short note. ", count: 16)
                var row = approval("<cronjob_manage> (schedule \"Trail weather\")",
                                   String(("Schedule Trail weather, every day at 07:00\n" + task).prefix(1_000)), ["once", "session", "always", "deny"])
                row["approval_kind"] = "schedule"
                return [row]
            // An approval and a question waiting in one chat: two cards, each with its own answers.
            case "beside":
                return [approval("cd /tmp/demo && rm -rf ./build && make build", "Recursive delete in the project folder",
                                 ["once", "session", "always", "deny"]),
                        question("demo-beside", "Keep the old build log?", ["Yes", "No"])]
            // The same command asked for twice: two requests, two cards.
            case "two":
                var second = approval("cd /tmp/demo && rm -rf ./build && make build", "Recursive delete in the project folder",
                                      ["once", "session", "always", "deny"])
                second["id"] = "demo-approval-2"
                return [approval("cd /tmp/demo && rm -rf ./build && make build", "Recursive delete in the project folder",
                                 ["once", "session", "always", "deny"]), second]
            default:
                return [approval("cd /tmp/demo && rm -rf ./build && make build", "Recursive delete in the project folder",
                                 ["once", "session", "always", "deny"])]
            }
        }
        switch name {
        case "open": return [question("demo-open", "What should the note to the group say?", [])]
        case "several": return [question("demo-several", "Which days could you walk?", ["Friday", "Saturday", "Sunday"], several: true)]
        case "batch": return [batch[0]]
        case "long":
            return [question("demo-long", String(repeating: "Please choose the trail carefully. ", count: 40), ["Loop", "Ridge"])]
        case "storedLive": return [question("demo-choice", "Which trail should I plan?", ["The shorter loop", "The ridge path"])]
        // The same words asked a second time: the first is answered in the history, the second waits.
        case "twice": return [question("demo-twice", "Go on with the next trail?", ["Yes", "No"])]
        // A kind of card this build does not know.
        case "odd": return [["id": "demo-odd", "kind": "poll"]]
        case "stored", "answered", "secret", "refused": return []
        default: return [question("demo-choice", "Which trail should I plan?", ["The shorter loop", "The ridge path"])]
        }
    }

    private static func call(_ id: String, _ arguments: [String: Any]) -> [String: Any] {
        let text = String(decoding: (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data(), as: UTF8.self)
        return ["id": id, "type": "function", "function": ["name": "clarify", "arguments": text]]
    }

    /// The chat's stored rows for the case.
    private static func history(_ name: String, approvals: Bool) -> [[String: Any]] {
        if approvals {
            return [["id": 1, "role": "user", "content": "Clean the build folder and build again."],
                    ["id": 2, "role": "assistant", "content": "I'll clear the old build first."]]
        }
        let start: [[String: Any]] = [["id": 1, "role": "user", "content": "Plan a quiet walk for the weekend."]]
        let one: [String: Any] = ["questions": [["question": "Which trail should I plan?", "choices": ["The shorter loop", "The ridge path"]]]]
        switch name {
        case "stored", "storedLive", "sending", "unknown", "elsewhere":
            return start + [["id": 2, "role": "assistant", "content": "Happy to. One thing first.", "tool_calls": [call("call-1", one)]]]
        case "answered":
            let three: [String: Any] = ["questions": [["question": "Which days could you walk?"], ["question": "Anything the group should bring?"]]]
            return start + [
                ["id": 2, "role": "assistant", "content": "Happy to. One thing first.", "tool_calls": [call("call-1", one)]],
                ["id": 3, "role": "tool", "tool_call_id": "call-1",
                 "content": #"{"responses": [{"question": "Which trail should I plan?", "status": "answered", "user_response": "The ridge path"}]}"#],
                ["id": 4, "role": "assistant", "content": "The ridge path it is.", "tool_calls": [call("call-2", three)]],
                ["id": 5, "role": "tool", "tool_call_id": "call-2",
                 "content": #"{"responses": [{"status": "answered", "user_response": ["Friday", "Sunday"]}, {"status": "answered", "user_response": "Water and a map"}]}"#],
                ["id": 6, "role": "assistant", "content": "Planned: the ridge path on Friday and Sunday."]]
        case "twice":
            let again: [String: Any] = ["questions": [["question": "Go on with the next trail?", "choices": ["Yes", "No"]]]]
            return start + [
                ["id": 2, "role": "assistant", "content": "The loop is planned.", "tool_calls": [call("call-1", again)]],
                ["id": 3, "role": "tool", "tool_call_id": "call-1",
                 "content": #"{"responses": [{"question": "Go on with the next trail?", "status": "answered", "user_response": "Yes"}], "outcome": "submitted"}"#],
                ["id": 4, "role": "assistant", "content": "The ridge is planned too.", "tool_calls": [call("call-2", again)]]]
        case "secret":
            return start + [
                ["id": 2, "role": "assistant", "content": "The gate is locked.", "tool_calls": [call("call-1", ["question": "What is the gate code?"])]],
                ["id": 3, "role": "tool", "tool_call_id": "call-1", "content": #"{"user_response": "2468"}"#],
                ["id": 4, "role": "assistant", "content": "Thanks, the gate is open."]]
        default:
            return start + [["id": 2, "role": "assistant", "content": "Happy to. Two trails start near you."]]
        }
    }

    func fetch(_ request: URLRequest) -> (Data, Int)? {
        guard let name = Self.name else { return nil }
        func json(_ value: [String: Any], _ status: Int = 200) -> (Data, Int) {
            ((try? JSONSerialization.data(withJSONObject: value)) ?? Data(), status)
        }
        let path = request.url?.path ?? ""
        let approvals = (request.url?.query ?? "").contains("nova") || path.contains("demo-nova")
        let session = approvals ? "demo-nova" : "demo-scout"
        let done = lock.withLock { answered }
        var waiting = Self.rows(name, approvals: approvals).filter { !done.contains($0["id"] as? String ?? "") }
        if name == "batch", !approvals {
            waiting = Self.batch.first { !done.contains($0["id"] as? String ?? "") }.map { [$0] } ?? []
        }
        // `elsewhere`: answered or decided on another device ten seconds after the watch first saw it. `notSent` notes
        // the same moment (`hold`).
        if name == "elsewhere" || name == "notSent", path == WatchAsksWire.path {
            let since = lock.withLock { () -> Date in
                if listedAt == nil { listedAt = Date() }
                return listedAt ?? Date()
            }
            if name == "elsewhere", Date().timeIntervalSince(since) > 10 { waiting = [] }
        }
        if request.httpMethod == "POST", path.hasPrefix(WatchAsksWire.path + "/") {
            let id = String(path.dropFirst((WatchAsksWire.path + "/").count))
            guard let row = waiting.first(where: { $0["id"] as? String == id }) else { return json(["ok": false, "error": "ask_gone"], 410) }
            let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
            if let choice = body["choice"] as? String {
                guard (row["choices"] as? [String] ?? []).contains(choice) else { return json(["ok": false, "error": "invalid_choice"], 400) }
                // Hermes refuses an allow of a card of jobs that names none (the server as deployed).
                if name == "jobs", choice != "deny" { return json(["ok": false, "error": "invalid_params"], 400) }
                // `refused` (approvals): the gateway's clear no to a decision.
                if name == "refused" { return json(["ok": false, "error": "invalid_params"], 400) }
            }
            lock.withLock { answered.append(id) }
            return json(["ok": true, "status": "resolved", "id": id, "kind": row["kind"] as? String ?? ""])
        }
        switch path {
        case WatchEventsWire.capabilitiesPath:
            return json(["ok": true, "authority": true, "features": ["questions": true, "approvals": true]])
        case WatchAsksWire.path:
            if name == "refused", !approvals { return json(["ok": false, "error": "feature_unavailable"], 501) }
            return json(["ok": true, "session_id": session, "working": name != "answered" && name != "secret", "asks": waiting])
        case "/api/auth/me": return json(["user": "demo"])
        default:
            guard path.hasSuffix("/messages") else { return json(["detail": "Not Found"], 404) }
            let rows = Self.history(name, approvals: approvals)
            return json(["session_id": session, "messages": rows,
                         "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": rows.count]])
        }
    }
}
#endif
