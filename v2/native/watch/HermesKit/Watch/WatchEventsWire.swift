import CoreFoundation
import Foundation

// The Hermes HQ plugin's Watch API v1 (`/api/plugins/hermes-hq-push/watch/v1`, plugin 0.9.113+), seen from the watch
// (#1149): what the gateway can do (`capabilities`), a send with a `client_id`, the chat's `state`, and the chat's
// events as a long-poll or a Server-Sent Events stream, so the bot's answer arrives word by word instead of as one
// stored row. Pure: no network, no clock. The transport is `WatchApp/WatchLiveEvents.swift`, the glue
// `LiveWatchConversationSource`. A gateway without the plugin, or a bot this gateway process doesn't own
// (`authority: false`, 503 `authority_unavailable`), keeps the older path: the iPhone relay and reading the chat.

// MARK: Capabilities

/// What `GET /capabilities` allows for one bot. Every flag false (`none`) means: the older path.
nonisolated struct WatchCapabilities: Equatable, Sendable {
    var authority = false
    var send = false
    var steer = false
    var eventsPoll = false
    var eventsSSE = false
    /// 0.9.113: the gateway answers `/watch/asks` and says so in the events (`ask`).
    var approvals = false
    var questions = false
    /// The longest `wait` of a long-poll, and the longest a stream lives (the gateway closes it after that).
    var waitMax = 25.0
    var sseMaxSeconds = 300.0

    static let none = WatchCapabilities()

    /// A send over HTTP: the gateway has a session authority for this bot and takes the message.
    var canSend: Bool { authority && send }
    /// The reply can be followed as events (stream or long-poll).
    var canFollow: Bool { authority && (eventsSSE || eventsPoll) }
    /// Questions and approvals arrive as `ask` events, so they need no polling while the events are followed.
    var asksInEvents: Bool { approvals && questions }
}

nonisolated enum WatchCapabilityAnswer: Equatable, Sendable {
    case supported(WatchCapabilities)
    /// 404 or 501: no such route (an older plugin, or Hermes internals the plugin doesn't know). Remembered.
    case unsupported
    /// No answer, a refusal, or a body that isn't the API's: use the older path now, ask again next time.
    case unavailable
}

// MARK: Events

nonisolated enum WatchEvent: Equatable, Sendable {
    case turnStarted(admission: String?)
    /// Reply text as it streams; the gateway joins adjacent ones.
    case delta(String)
    /// The text before a tool line ends here: the next words are a new bubble.
    case segment
    case interim(String)
    case tool(name: String, done: Bool)
    case status(String)
    /// The turn ended. `text` is the whole reply when the gateway sends it (empty when it already went out as deltas).
    case done(status: String, text: String, admission: String?)
    /// An approval or a question waits or was answered: read `/watch/asks` now.
    case ask
    case error(String)
    /// The watch missed frames: reload the chat (messages and state), then follow from `cursor`.
    case gap(cursor: String?)
}

/// One event with its cursor (`<epoch>:<seq>`, the SSE `id`); nil where the gateway didn't say.
nonisolated struct WatchEventFrame: Equatable, Sendable {
    var id: String?
    var event: WatchEvent
}

nonisolated enum WatchSendOutcome: Equatable, Sendable {
    /// 202: queued or started; `cursor` is the chat's event cursor just before the send.
    case accepted(cursor: String?, admission: String?, status: String)
    /// The gateway has no authority for this bot (503 `authority_unavailable`) or no such route (404 without a chat
    /// refusal, 501): nothing was admitted, send through the iPhone as before.
    case unavailable
    /// The gateway refused this one (a 4xx): nothing was admitted. 401 is `signedOut`.
    case refused(status: Int)
    case signedOut
    /// 5xx, 429 or no answer: it may or may not have been admitted. Ask again with the same `client_id`.
    case retry
}

nonisolated enum WatchEventsWire {
    static let base = "/api/plugins/hermes-hq-push/watch/v1"
    static let capabilitiesPath = base + "/capabilities"

    static func messagesPath(session: String) -> String { base + "/sessions/\(pathPart(session))/messages" }
    static func statePath(session: String) -> String { base + "/sessions/\(pathPart(session))/state" }
    static func eventsPath(session: String) -> String { base + "/sessions/\(pathPart(session))/events" }

    private static func pathPart(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
    }

    /// `bot` selects the owner without core forwarding `profile` to an isolated plugin host.
    /// `after` and `wait` apply only to the events route.
    static func query(profile: String, after: String? = nil, wait: Int? = nil) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "bot", value: profile)]
        if let after, !after.isEmpty { items.append(URLQueryItem(name: "after", value: after)) }
        if let wait { items.append(URLQueryItem(name: "wait", value: String(wait))) }
        return items
    }

    // MARK: capabilities

    static func capabilities(status: Int, body: Data) -> WatchCapabilityAnswer {
        if status == 404 || status == 501 { return .unsupported }
        guard status == 200, let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              object["ok"] as? Bool == true,
              let authority = object["authority"] as? Bool else { return .unavailable }
        let features = object["features"] as? [String: Any] ?? [:]
        let limits = object["limits"] as? [String: Any] ?? [:]
        func flag(_ key: String) -> Bool { features[key] as? Bool ?? false }
        var caps = WatchCapabilities()
        caps.authority = authority
        caps.send = flag("send")
        caps.steer = flag("steer")
        caps.eventsPoll = flag("events_poll")
        caps.eventsSSE = flag("events_sse")
        caps.approvals = flag("approvals")
        caps.questions = flag("questions")
        if let wait = (limits["wait_max"] as? NSNumber)?.doubleValue, wait > 0 { caps.waitMax = wait }
        if let seconds = (limits["sse_max_seconds"] as? NSNumber)?.doubleValue, seconds > 0 { caps.sseMaxSeconds = seconds }
        // Without a session authority every chat route answers 503: nothing to use.
        if !caps.authority { caps.send = false; caps.steer = false; caps.eventsPoll = false; caps.eventsSSE = false }
        return .supported(caps)
    }

    // MARK: send

    /// 8 to 128 characters from `A-Za-z0-9._:-`: one per message the person sends, reused for every retry of it.
    static func clientID() -> String {
        "watch-" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased().prefix(20)
    }

    static func validClientID(_ id: String) -> Bool {
        (8...128).contains(id.utf8.count) && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._:-".unicodeScalars.contains($0)) }
    }

    /// The text goes in as typed; `mode: queue` is the gateway's own durable queue (the chat's next turn, or now when idle).
    static func sendBody(clientID: String, text: String) -> Data {
        let object: [String: Any] = ["client_id": clientID, "text": text, "mode": "queue", "origin": ["kind": "watch"]]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    static func sendOutcome(status: Int, body: Data) -> WatchSendOutcome {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let error = object?["error"] as? String
        switch status {
        case 200, 202:
            // Queue receipts must prove admission. Terminal/unknown receipts cannot prove that the words arrived.
            guard let object, let ok = object["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
                  let admission = object["admission_id"] as? String,
                  !admission.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let state = object["status"] as? String, ["queued", "started"].contains(state) else { return .retry }
            return .accepted(cursor: object["cursor"] as? String, admission: admission, status: state)
        case 401: return .signedOut
        // Not the API's own refusal: something in front of the gateway doesn't know the watch.
        case 403 where error == nil: return .signedOut
        case 404 where error == "not_found" || error == "profile_not_found": return .refused(status: status)
        case 404, 501: return .unavailable
        case 503 where error == "authority_unavailable": return .unavailable
        case 429, 500...599: return .retry
        default: return .refused(status: status)
        }
    }

    // MARK: state

    struct State: Equatable, Sendable {
        var working: Bool
        var cursor: String?
        var handover: String? = nil
    }

    static func handover(tool: String) -> String? {
        if tool == "browser_ask_user" { return "Check browser on iPhone" }
        if tool == "browser_vault" || tool.hasPrefix("vault.") || tool == "secret" || tool == "sudo"
            || (tool.hasPrefix("device_") && tool != "device_request_result") { return "Check iPhone" }
        return nil
    }

    static func state(status: Int, body: Data) -> State? {
        guard status == 200, let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              object["ok"] as? Bool == true else { return nil }
        let tool = (object["tool"] as? String) ?? (object["tool"] as? [String: Any])?["name"] as? String ?? ""
        return State(working: object["working"] as? Bool ?? false, cursor: object["cursor"] as? String,
                     handover: handover(tool: tool))
    }

    // MARK: events

    /// One event object (`{"seq": 82, "type": "delta", "text": "..."}`). `name` is the SSE `event:` field, used when
    /// the object has no `type`. Types this build doesn't know are nil (skipped, never an error).
    static func event(_ object: [String: Any], name: String? = nil) -> WatchEvent? {
        let type = (object["type"] as? String) ?? name ?? ""
        let text = object["text"] as? String ?? ""
        switch type {
        case "turn.started": return .turnStarted(admission: object["admission_id"] as? String)
        case "delta": return text.isEmpty ? nil : .delta(text)
        case "segment": return .segment
        case "interim": return .interim(text)
        case "tool": return .tool(name: object["name"] as? String ?? "", done: (object["phase"] as? String) == "done")
        case "status": return .status(text)
        case "turn.done":
            return .done(status: object["status"] as? String ?? "complete", text: text, admission: object["admission_id"] as? String)
        case "approval.request", "approval.settled", "question.request", "question.settled": return .ask
        case "error": return .error(object["message"] as? String ?? "")
        case "gap": return .gap(cursor: object["cursor"] as? String)
        default: return nil
        }
    }

    /// The frame of one SSE message: its `data:` is the JSON object, its `id:` the cursor.
    static func frame(_ message: WatchSSEParser.Message) -> WatchEventFrame? {
        guard let data = message.data.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let event = event(object, name: message.event) else { return nil }
        return WatchEventFrame(id: message.id, event: event)
    }

    enum PollAnswer: Equatable, Sendable {
        /// The frames since `after` (maybe none, after the wait) and where to ask next.
        case events(frames: [WatchEventFrame], cursor: String?, superseded: Bool)
        /// An authentication refusal: signed out.
        case signedOut
        /// Consent/ownership refusals and other failures retain their status; 0 when a successful body wasn't the API's.
        case refused(status: Int)
    }

    /// A long-poll's answer. A `snapshot_required` answer is a `gap` frame (the watch reloads the chat). Each frame's id
    /// is `<epoch>:<seq>` (the epoch is the answer cursor's); the last one carries the answer's cursor itself.
    static func poll(status: Int, body: Data) -> PollAnswer {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        // Only an authentication failure proves the saved sign-in expired. A proxy or new policy may return any 403.
        if status == 401 { return .signedOut }
        guard status == 200, let object, object["ok"] as? Bool == true else { return .refused(status: status == 200 ? 0 : status) }
        let cursor = object["cursor"] as? String
        let epoch = cursor.flatMap { c in c.lastIndex(of: ":").map { String(c[..<$0]) } }
        var frames: [WatchEventFrame] = []
        for case let item as [String: Any] in object["events"] as? [Any] ?? [] {
            guard let event = event(item) else { continue }
            let id = (item["seq"] as? NSNumber).flatMap { seq in epoch.map { "\($0):\(seq.intValue)" } }
            frames.append(WatchEventFrame(id: id, event: event))
        }
        if object["snapshot_required"] as? Bool == true {
            // Current plugins already include a gap event; older ones may only set the envelope flag.
            if !frames.contains(where: { if case .gap = $0.event { true } else { false } }) {
                frames.append(WatchEventFrame(id: nil, event: .gap(cursor: cursor)))
            }
        } else if let cursor, !frames.isEmpty {
            frames[frames.count - 1].id = cursor
        }
        return .events(frames: frames, cursor: cursor, superseded: object["superseded"] as? Bool == true)
    }
}

// MARK: Server-Sent Events

/// The SSE text format, fed bytes as they arrive in any pieces (a line may be cut anywhere, also inside a multi-byte
/// character). Lines end with LF, CRLF or CR; an empty line sends the event; a line starting with `:` is a comment (the
/// gateway's `: ping` every 15 s, and `: cursor <epoch:seq>` first); several `data:` lines join with a newline.
nonisolated struct WatchSSEParser: Sendable {
    struct Message: Equatable, Sendable {
        var id: String?
        var event: String?
        var data: String
    }

    enum Item: Equatable, Sendable {
        case message(Message)
        /// A comment line, without the colon: the stream is alive.
        case comment(String)
        /// `retry: <ms>`: how long to wait before reconnecting.
        case retry(Int)
    }

    private var buffer = Data()
    private var event: String?
    private var data: [String] = []
    private var sawData = false
    /// The last `id:` seen (it stays for the next events, as in the SSE standard): what a reconnect sends.
    private(set) var lastEventID: String?
    private var started = false

    init() {}

    mutating func feed(_ chunk: Data) -> [Item] {
        buffer.append(chunk)
        var items: [Item] = []
        while let line = nextLine() { handle(line, into: &items) }
        return items
    }

    /// The next complete line off the buffer; nil when it holds only part of one. A CR at the very end waits for the
    /// byte after it (CRLF is one terminator).
    private mutating func nextLine() -> String? {
        guard let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) else { return nil }
        let terminator = buffer[index]
        var end = index + 1
        if terminator == 0x0D {
            if end >= buffer.endIndex { return nil }
            if buffer[end] == 0x0A { end += 1 }
        }
        let line = String(decoding: buffer[buffer.startIndex..<index], as: UTF8.self)
        buffer.removeSubrange(buffer.startIndex..<end)
        return line
    }

    private mutating func handle(_ rawLine: String, into items: inout [Item]) {
        var line = rawLine
        if !started { started = true; if line.hasPrefix("\u{FEFF}") { line.removeFirst() } }
        if line.isEmpty {
            if sawData { items.append(.message(Message(id: lastEventID, event: event, data: data.joined(separator: "\n")))) }
            event = nil; data = []; sawData = false
            return
        }
        if line.hasPrefix(":") {
            var comment = String(line.dropFirst())
            if comment.hasPrefix(" ") { comment.removeFirst() }
            items.append(.comment(comment))
            return
        }
        let name: String, value: String
        if let colon = line.firstIndex(of: ":") {
            name = String(line[..<colon])
            var rest = String(line[line.index(after: colon)...])
            if rest.hasPrefix(" ") { rest.removeFirst() }
            value = rest
        } else {
            name = line; value = ""
        }
        switch name {
        case "event": event = value
        case "data": data.append(value); sawData = true
        case "id": if !value.contains("\u{0}") { lastEventID = value }
        case "retry": if let ms = Int(value) { items.append(.retry(ms)) }
        default: break
        }
    }
}

// MARK: The reply, as the events tell it

/// One turn's answer as it grows: finished segments (a tool line ended each) and the one being written. Pure: events in,
/// what changed out. Only this send's turn is followed when its `admission_id` is known (an earlier turn's frames in the
/// replay are skipped); a gap makes the words after it untrusted until the turn ends, and the stored chat has the answer.
nonisolated struct WatchReplyTurn: Sendable {
    enum Effect: Equatable, Sendable {
        case none
        /// The current segment's text changed.
        case text
        /// A tool line ended a segment: its bubble is final.
        case segmentEnded
        case ask
        case done(status: String)
        case gap(cursor: String?)
    }

    let admission: String?
    private(set) var following: Bool
    private(set) var finished: [String] = []
    private(set) var current = ""
    /// A gap lost some words: the text of this turn is no longer shown from the events.
    private(set) var distrust = false
    /// Whether any text arrived (the turn did something worth keeping on screen).
    var hasText: Bool { !finished.isEmpty || !current.isEmpty }
    /// Finished segments and the one being written, for the bubbles.
    var segments: [String] { current.isEmpty ? finished : finished + [current] }

    init(admission: String?) {
        self.admission = admission
        following = admission == nil
    }

    mutating func apply(_ event: WatchEvent) -> Effect {
        switch event {
        case .turnStarted(let id):
            if let admission { following = (id == admission) } else { following = true }
            return .none
        case .delta, .segment:
            // Live prose is not a transcript. Only projected, persisted history supplies words.
            return .none
        case .done(let status, _, let id):
            if let admission {
                guard id == admission || (id == nil && following) else { return .none }
            } else if !following { return .none }
            following = false
            return .done(status: status)
        case .ask:
            return .ask
        case .gap(let cursor):
            distrust = true
            return .gap(cursor: cursor)
        case .interim, .tool, .status, .error:
            return .none
        }
    }
}

/// How a streaming answer is cut for drawing: the part that is Markdown now (whole paragraphs, parsed rarely) and the
/// tail after it, drawn as plain text so no delta makes the bubble parse Markdown again.
nonisolated enum WatchStreamText {
    /// `committed` is how much of `text` was Markdown at the last advance (in characters); it only grows, and only when
    /// `advance` (time passed, or the segment or the turn ended). With `final` all of it is Markdown. A cut is made after
    /// a blank line outside a code fence, so a paragraph or a block is never split in two.
    static func split(_ text: String, committed: Int, advance: Bool, final: Bool) -> (stable: String, tail: String, committed: Int) {
        if final { return (text, "", text.count) }
        var count = min(committed, text.count)
        if advance { count = max(count, cut(text)) }
        let index = text.index(text.startIndex, offsetBy: count)
        return (String(text[..<index]), String(text[index...]), count)
    }

    /// The length (in characters) up to and including the last blank line that follows text and is outside a ``` fence;
    /// 0 if none. Only complete lines count (the last, unfinished one is the tail).
    static func cut(_ text: String) -> Int {
        var lines = text.components(separatedBy: "\n")
        lines.removeLast()
        var fenced = false, previousText = false
        var position = 0, best = 0
        for line in lines {
            position += line.count + 1
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") { fenced.toggle() }
            let blank = trimmed.isEmpty
            if blank && !fenced && previousText { best = position }
            previousText = !blank
        }
        return best
    }
}
