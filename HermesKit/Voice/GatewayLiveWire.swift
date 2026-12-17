// The gateway's own live voice engines (docs/spec/3x-talk.md §4.9): Hermes 1.0 runs GPT-Live, Grok Voice and ElevenLabs
// Realtime itself, behind one route, `POST /api/audio/voice-live/session` with an `engine` field, and one status,
// `GET /api/audio/voice-live/status`, that says which engines can start. Grok and ElevenLabs both speak OpenAI's Realtime
// events over a WebSocket that the phone opens with a short-lived secret the gateway minted (`HA:speech/voice/live_engines.py`,
// `grok_live.py`, `elevenlabs_live.py`; the desktop's `realtime-socket-vendors.ts` is the model for `RealtimeVendor`).
// The persona, the `ask_hermes` / `steer_hermes` / `cancel_hermes` hand-off tools and the whole `session_update` come
// from the gateway and are sent as they are. Pure: no audio, no network, no UIKit.

import Foundation

// MARK: The two socket vendors

/// What differs between the vendors that share the Realtime socket (`HA:apps/desktop/src/lib/realtime-socket-vendors.ts`).
nonisolated struct RealtimeVendor: Sendable, Equatable {
    var engine: TalkEngine
    /// Who receives the person's voice: said in the dock and in the settings footer.
    var company: String
    /// The only host the session's address may name: a gateway answer must not point the secret elsewhere.
    var host: String
    /// The microphone's rate the gateway's `session_update` asks for.
    var inputRate: Double
    var outputRate: Double
    /// An empty audio append goes out after this long without sending anything (the server closes an idle socket).
    var keepAlive: TimeInterval?
    /// The server's hard cap: its close at the cap is a normal end of the session, not a lost connection.
    var sessionLimit: TimeInterval?

    static let grok = RealtimeVendor(engine: .grokLive, company: "xAI", host: "api.x.ai", inputRate: 16_000, outputRate: 24_000,
                                     keepAlive: nil, sessionLimit: nil)
    /// `max_duration_seconds` is 600 in the session the gateway builds (`elevenlabs_live.SESSION_MAX_SECONDS`).
    static let elevenLabs = RealtimeVendor(engine: .elevenLabsLive, company: "ElevenLabs", host: "api.elevenlabs.io",
                                           inputRate: 24_000, outputRate: 24_000, keepAlive: 45, sessionLimit: 600)

    static func vendor(for engine: TalkEngine) -> RealtimeVendor? {
        switch engine {
        case .grokLive: .grok
        case .elevenLabsLive: .elevenLabs
        case .standard, .gptLive: nil
        }
    }

    /// The close is the cap, not a drop: within five seconds of it (the server's close lands a little early or late).
    static let limitSlack: TimeInterval = 5
    func endedAtLimit(elapsed: TimeInterval) -> Bool {
        guard let sessionLimit else { return false }
        return elapsed >= sessionLimit - Self.limitSlack
    }

    /// The WebSocket subprotocols that carry the secret.
    func protocols(token: String) -> [String] {
        switch engine {
        case .elevenLabsLive: ["realtime", "openai-insecure-api-key.\(token)"]
        default: ["xai-client-secret.\(token)"]
        }
    }

    /// `wss://` only, no credentials in the address, the vendor's own host, the default port.
    func allows(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil,
              parts.scheme?.lowercased() == "wss", parts.host?.lowercased() == host else { return false }
        if let port = parts.port, port != 443 { return false }
        return true
    }

    /// The client events that make the voice say `text` word for word (`sayEvents`).
    func sayEvents(_ text: String) -> [String] {
        switch engine {
        case .elevenLabsLive:
            // The model acts on operator text only as a `<system>`-tagged user message, and has no forced message.
            [GatewayLiveWire.message(role: "user", text: Self.systemTagged("Say this to the user now, word for word, then stop: \(text)")),
             GatewayLiveWire.responseCreate]
        default:
            [GrokLiveWire.event(["type": "conversation.item.create",
                                 "item": ["type": "force_message", "role": "assistant", "interruptible": true,
                                          "content": [["type": "output_text", "text": .string(text)]]]])]
        }
    }

    /// A quiet note for the model's context, on the channel this vendor's model acts on.
    func noteItem(_ text: String) -> String {
        switch engine {
        case .elevenLabsLive: GatewayLiveWire.message(role: "user", text: Self.systemTagged(text))
        default: GatewayLiveWire.message(role: "system", text: text)
        }
    }

    /// Operator text on the user channel; a copy of the tag inside it is defused so it can't close its own wrapper.
    static func systemTagged(_ text: String) -> String {
        var safe = text.replacingOccurrences(of: "<system>", with: "<system\u{200B}>", options: .caseInsensitive)
        safe = safe.replacingOccurrences(of: "</system>", with: "</system\u{200B}>", options: .caseInsensitive)
        return "<system>\(safe)</system>"
    }
}

// MARK: Status

/// One engine's row of `GET /api/audio/voice-live/status` → `engines`.
nonisolated struct GatewayEngineStatus: Sendable, Equatable {
    var available: Bool
    var reason: String?
    /// What would pay for it, in the gateway's words (\"SuperGrok sign-in\", \"xAI API key\"); never the credential.
    var source: String?
    var model: String?
    var voice: String?

    init(available: Bool, reason: String? = nil, source: String? = nil, model: String? = nil, voice: String? = nil) {
        self.available = available
        self.reason = reason
        self.source = source
        self.model = model
        self.voice = voice
    }

    init?(json: JSONValue?) {
        guard let json, json.object != nil else { return nil }
        available = json["available"]?.bool ?? false
        reason = json["reason"]?.string
        source = json["source"]?.string
        model = json["model"]?.string
        voice = json["voice"]?.string
    }
}

/// `GET /api/audio/voice-live/status` of a gateway that has the live engines (Hermes 1.0+): the configured mode, the mode the next
/// conversation mounts (`auto` resolved), and each engine's readiness. Non-secret. An older gateway has no `engines`.
nonisolated struct GatewayLiveStatus: Sendable, Equatable {
    static let path = "/api/audio/voice-live/status"
    /// The mode as configured (`auto`, `chained`, `gpt-live`, `grok-live`, `gemini-live`, `elevenlabs-live`).
    var selected: String
    /// The mode the next conversation mounts: `selected`, with `auto` resolved.
    var mode: String
    var engines: [String: GatewayEngineStatus]
    var greeting: Bool

    init(selected: String = "auto", mode: String = "chained", engines: [String: GatewayEngineStatus] = [:], greeting: Bool = false) {
        self.selected = selected
        self.mode = mode
        self.engines = engines
        self.greeting = greeting
    }

    /// Nil unless the answer is `ok` and names its engines: that is how a gateway with its own live route tells itself apart
    /// from one that only has GPT-Live's (a v0.22.5 answer has a top-level `available` and no `engines`).
    init?(json: JSONValue?) {
        guard let json, json["ok"]?.bool == true, let table = json["engines"]?.object else { return nil }
        selected = json["selected"]?.string ?? "auto"
        mode = json["mode"]?.string ?? "chained"
        greeting = json["greeting"]?.bool ?? false
        var engines: [String: GatewayEngineStatus] = [:]
        for (name, value) in table { engines[name] = GatewayEngineStatus(json: value) }
        self.engines = engines
    }

    func status(of engine: TalkEngine) -> GatewayEngineStatus? { engines[engine.rawValue] }

    func canStart(_ engine: TalkEngine) -> Bool { engine.isLive && status(of: engine)?.available == true }

    /// The engines this gateway says can start, in the order the menus list them. Standard is always possible.
    var startable: [TalkEngine] { TalkEngine.liveEngines.filter(canStart) }

    /// What the gateway would start with no choice made on this device: the mode it resolved to, when that is an engine
    /// the phone can run (Gemini Live is not one).
    var gatewayDefault: TalkEngine? {
        let engine = TalkEngine(mode: mode)
        return canStart(engine) ? engine : nil
    }

    /// `auto` is the gateway picking by its own order.
    var isAuto: Bool { selected == "auto" }
}

// MARK: The session

/// `POST /api/audio/voice-live/session` for a socket engine: the secret, the socket's address, the setup to send as it is, the
/// greeting. The setup carries the persona and the hand-off tools; the secret does not lock it for Grok, so it is sent verbatim.
nonisolated struct GatewayLiveSession: Sendable, Equatable {
    var engine: TalkEngine
    var token: String
    var url: URL
    /// The `session.update` event as JSON text.
    var sessionUpdate: String
    /// The line the voice says once the call connects; empty when the gateway's `voice.greeting` is off.
    var greeting: String
    var model: String?
    var voice: String?
    var expiresAt: Double?

    /// Nil when the answer holds no secret, an address that is not the vendor's, or no `session.update`.
    init?(json: JSONValue?, engine: TalkEngine) {
        guard let json, json["ok"]?.bool != false, let vendor = RealtimeVendor.vendor(for: engine),
              let token = json["token"]?.string, !token.isEmpty,
              let raw = json["url"]?.string, let url = URL(string: raw), vendor.allows(url),
              let update = json["session_update"], update["type"]?.string == "session.update",
              let encoded = try? update.encoded() else { return nil }
        self.engine = engine
        self.token = token
        self.url = url
        sessionUpdate = String(decoding: encoded, as: UTF8.self)
        greeting = (json["greeting"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        model = json["model"]?.string
        voice = json["voice"]?.string
        expiresAt = json["expires_at"]?.double
    }
}

nonisolated enum GatewayLiveWire {
    static let statusPath = GatewayLiveStatus.path
    static let sessionPath = "/api/audio/voice-live/session"
    /// Minting is one request to the vendor; the gateway allows 15 s for it.
    static let sessionTimeout: TimeInterval = 45
    static let openTimeout: TimeInterval = 15
    static let setupTimeout: TimeInterval = 5
    /// The first reply to what the person said is the server's; anything of ours waits this long for it.
    static let userTurnSettle: Int = 1_500
    /// A response we asked for that the server never acknowledges must not hold the one response slot.
    static let responseAck: Int = 2_500
    /// A hand-off call whose response has said less than this many words gets a turn to restate the task.
    static let spokenAckMinWords = 2
    static let sessionLimitReason = "session_limit"

    /// The session POST's body: the engine, and for GPT-Live the offer byte for byte; a socket engine gets the chat's seed as
    /// text turns (its `session_update` carries them as data in the instructions).
    static func sessionBody(engine: TalkEngine, sdp: String? = nil, history: JSONValue) -> Data {
        var fields: [String: JSONValue] = ["engine": .string(engine.rawValue)]
        if let sdp { fields["sdp"] = .string(sdp) }
        if case .array(let items) = history, !items.isEmpty { fields["history"] = history }
        return (try? JSONValue.object(fields).encoded()) ?? Data()
    }

    /// The gateway's refusal in words: `detail` as text, or the structured `{kind, message}` of a vendor that rejected the key.
    static func refusal(from data: Data) -> String? {
        guard let json = try? JSONValue.parse(data) else { return nil }
        if let text = json["detail"]?.string ?? json["error"]?.string, !text.isEmpty { return text }
        if let text = json["detail"]?["message"]?.string, !text.isEmpty { return text }
        return nil
    }

    // MARK: Sent

    static let responseCreate = #"{"type":"response.create"}"#

    static func message(role: String, text: String) -> String {
        GrokLiveWire.event(["type": "conversation.item.create",
                            "item": ["type": "message", "role": .string(role),
                                     "content": [["type": "input_text", "text": .string(text)]]]])
    }

    /// The function call's answer: at once, the hand-off is under way (`{"status": "working"}`), the result comes later as speech.
    static func toolOutput(callId: String, _ fields: [String: JSONValue]) -> String {
        let output = String(decoding: (try? JSONValue.object(fields).encoded()) ?? Data(), as: UTF8.self)
        return GrokLiveWire.event(["type": "conversation.item.create",
                                   "item": ["type": "function_call_output", "call_id": .string(callId), "output": .string(output)]])
    }

    static let keepAlive = #"{"type":"input_audio_buffer.append","audio":""}"#

    // MARK: The hand-off tools (`speech.voice.live_policy.LIVE_TOOLS`)

    enum Tool: String, Sendable, CaseIterable {
        case ask = "ask_hermes", steer = "steer_hermes", cancel = "cancel_hermes"
        /// The argument that carries the person's words; cancel has none.
        var argument: String? { self == .ask ? "request" : self == .steer ? "message" : nil }
        /// What the function's own output says.
        var status: String { self == .ask ? "working" : self == .steer ? "steered" : "cancelled" }
    }

    static func argument(_ tool: Tool, in arguments: String) -> String? {
        guard let key = tool.argument, let json = try? JSONValue.parse(Data(arguments.utf8)), let text = json[key]?.string else { return nil }
        let words = LiveVoiceWire.collapse(text)
        return words.isEmpty ? nil : words
    }
}

// MARK: Who speaks next

/// One response runs at a time on a Realtime socket (xAI refuses a second), the person's own answer goes first, and what the
/// phone wants said (the bot's sentences, the greeting, a hand-off's restatement) waits its turn
/// (`HA:apps/desktop/src/lib/realtime-socket-turns.ts`, the part this app needs).
nonisolated struct GatewayTurns: Sendable, Equatable {
    enum Slot: Sendable, Equatable { case free, requested, active }
    var slot = Slot.free
    var requestedAt = 0
    /// Texts to say, in order; the person speaking cuts the queue.
    var queue: [String] = []
    /// A `response.create` to send once the slot is free (a restatement, `Send Now`).
    var pendingCreate: String?
    var userSpeaking = false
    /// The server's answer to the person has until here to start; our own turns wait for it.
    var settleUntil = 0
    /// What the response in progress has said so far, to see whether the voice restated a hand-off by itself.
    var responseText = ""

    var responseWords: Int { responseText.split(whereSeparator: { $0.isWhitespace }).count }
}
