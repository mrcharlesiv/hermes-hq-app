// What a gateway-opened socket session does with each event (docs/spec/3x-talk.md §4.9). The HQ add-on's Grok session answers
// `ask_agent` with the bot's whole answer as the function's output; the gateway's engines work the other way round, as the
// Hermes desktop does: the three hand-off tools (`ask_hermes`, `steer_hermes`, `cancel_hermes`) answer at once with a status,
// and the bot's reply is said afterwards in the vendor's own way (`RealtimeVendor.sayEvents`), one sentence a response, since a
// socket runs one response at a time. Same bookkeeping struct as the add-on's session (`GrokLiveCalls`); the transport feeds it.

import Foundation

nonisolated extension GrokLiveCalls {
    mutating func gatewayReceive(_ event: GrokServerEvent, ms: Int) -> [GrokAction] {
        switch event {
        case .sessionCreated, .other, .ping:
            return []
        case .sessionUpdated:
            guard !ready else { return [] }
            ready = true
            return [.event(.started(sessionId: nil))]
        case .inputTranscript(let item, let text, let final):
            return hear(item: item, text: text, final: final, ms: ms)
        case .outputTranscript(let text):
            guard !text.isEmpty else { return [] }
            turns.responseText += text
            return [.event(.transcript(LiveTranscriptFragment(speaker: .assistant, text: text, startMs: ms, endMs: ms)))]
        case .audio(let data):
            return [.play(data)]
        case .speechStarted:
            personSpoke = true
            turns.userSpeaking = true
            // The person's turn comes first: what was waiting to be said is cut, as the voice is.
            turns.queue.removeAll()
            turns.pendingCreate = nil
            var actions: [GrokAction] = [.flushPlayback]
            if responseInFlight { actions.append(.send(GrokLiveWire.responseCancel)) }
            return actions
        case .speechStopped:
            turns.userSpeaking = false
            turns.settleUntil = ms + GatewayLiveWire.userTurnSettle
            return []
        case .responseCreated:
            responseInFlight = true
            turns.slot = .active
            turns.responseText = ""
            turns.settleUntil = 0   // the server's answer to the person has started
            return []
        case .responseDone:
            responseInFlight = false
            turns.slot = .free
            return pump(ms: ms)
        case .functionCall(let id, let name, let arguments):
            return gatewayCall(id: id, name: name, arguments: arguments, ms: ms)
        case .error(let message, _):
            return [.event(.error(message: message))]
        }
    }

    /// One hand-off call. The output is the status at once; the work and its words come later.
    private mutating func gatewayCall(id: String, name: String, arguments: String, ms: Int) -> [GrokAction] {
        guard let tool = GatewayLiveWire.Tool(rawValue: name) else {
            return [.send(GatewayLiveWire.toolOutput(callId: id, ["error": .string("Unknown tool: \(name)")]))]
        }
        // Nothing is handed to the bot before the person has said a word (a voice seeded with the chat took its last request
        // for a new one).
        guard personSpoke else {
            turns.pendingCreate = GrokLiveWire.responseWithoutTools
            return [.send(GatewayLiveWire.toolOutput(callId: id, ["status": "not_sent", "note": .string(GrokLiveWire.nobodyAskedNote)]))]
                + pump(ms: ms)
        }
        var actions: [GrokAction] = [.send(GatewayLiveWire.toolOutput(callId: id, ["status": .string(tool.status)]))]
        // The model often calls the tool without a word: it gets a turn to restate the task (\"I'll grab the top three.\") or to
        // confirm the change. One that already said it gets no second turn: with nothing left to say it narrated the status.
        if turns.responseWords < GatewayLiveWire.spokenAckMinWords { turns.pendingCreate = GatewayLiveWire.responseCreate }
        let words = GatewayLiveWire.argument(tool, in: arguments) ?? ""
        switch tool {
        case .ask: actions.append(.event(.askAgent(callId: id, request: words)))
        case .steer: actions.append(.event(.steerAgent(callId: id, message: words)))
        case .cancel: actions.append(.event(.cancelAgent(callId: id)))
        }
        return actions + pump(ms: ms)
    }

    /// The next thing to say, when the one response slot is free and the person is not talking or about to be answered.
    mutating func pump(ms: Int) -> [GrokAction] {
        guard let vendor, turns.slot == .free, !turns.userSpeaking, ms >= turns.settleUntil else { return [] }
        if !turns.queue.isEmpty {
            let text = turns.queue.removeFirst()
            turns.slot = .requested
            turns.requestedAt = ms
            return vendor.sayEvents(text).map { .send($0) }
        }
        if let create = turns.pendingCreate {
            turns.pendingCreate = nil
            turns.slot = .requested
            turns.requestedAt = ms
            return [.send(create)]
        }
        return []
    }

    /// Time passing: a response nobody acknowledged frees the slot, and the person's answer window runs out.
    mutating func tick(ms: Int) -> [GrokAction] {
        guard vendor != nil else { return [] }
        if turns.slot == .requested, ms - turns.requestedAt >= GatewayLiveWire.responseAck { turns.slot = .free }
        return pump(ms: ms)
    }

    /// The bot's words, or a line of ours (`LiveTalkEffect.speak`): said in turn.
    mutating func gatewaySpeak(_ text: String, ms: Int) -> [GrokAction] {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return [] }
        turns.queue.append(words)
        return pump(ms: ms)
    }

    /// The call connected and the microphone runs: the voice says the gateway's greeting once.
    mutating func greet(ms: Int) -> [GrokAction] {
        guard vendor != nil, !greeted, !greeting.isEmpty else { return [] }
        greeted = true
        return gatewaySpeak(greeting, ms: ms)
    }

    /// Progress notes and "ended without words" go in as quiet context; they never make the voice speak.
    mutating func gatewayThink(_ text: String) -> [GrokAction] {
        guard let vendor, !LiveVoiceWire.collapse(text).isEmpty else { return [] }
        return [.send(vendor.noteItem(text))]
    }

    /// Send Now asks for a response, Interrupt cancels one; the persona and the chat's note ride the gateway's own session.
    mutating func gatewayInstruct(_ text: String, ms: Int) -> [GrokAction] {
        switch text {
        case LiveVoiceWire.quietWhileWorking, LiveVoiceWire.chatNote:
            return []
        case LiveVoiceWire.stopTalking:
            turns.queue.removeAll()
            return [.flushPlayback, .send(GrokLiveWire.responseCancel)]
        default:
            turns.pendingCreate = GrokLiveWire.responseCreate(instructions: text)
            return pump(ms: ms)
        }
    }
}
