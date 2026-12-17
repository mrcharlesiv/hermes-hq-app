// The GPT-Live conversation (docs/spec/3x-gpt-live.md §4): a pure reducer beside `TalkLoop`. The voice model owns the
// microphone and the speaker; this decides when a delegation becomes a Hermes turn, what of the reply goes back to be
// spoken, and when the conversation ends. It drives the same `TalkLoopState` the standard engine does, so the dock, the
// away pill and the paused / stopped notices are shared. Rules follow
// `HA:apps/desktop/src/app/chat/composer/hooks/use-voice-live-conversation.ts`.

import Foundation

nonisolated enum LiveTalkInput: Sendable, Equatable {
    case start
    /// `session.started`: the voice is listening.
    case sessionReady
    /// The session could not open (the gateway's answer, the microphone, WebRTC).
    case sessionFailed(title: String, message: String, detail: String?)
    case transcript(LiveTranscriptFragment)
    case delegation(id: String)
    /// [grok-live] A delegation that carries its own request (Grok's `ask_agent` argument): the bubble is that text.
    case askAgent(id: String, request: String)
    /// [gateway live] `steer_hermes`: the person changes or adds to what the bot is working on.
    case steerAgent(id: String, message: String)
    /// [gateway live] `cancel_hermes`: the person wants the running task stopped, with nothing in its place.
    case cancelAgent(id: String)
    /// `prompt.submit` was refused before the turn ran.
    case submitFailed
    /// The voice's own audio is playing (or stopped).
    case assistantSpeaking(Bool)
    /// The person spoke over the voice or the vendor cancelled/truncated its active response.
    case bargeIn
    /// The microphone's level, 0…1.
    case level(Double)
    case turnRunning(Bool)
    case reply(SpokenReply?)
    /// The chat's finished replies since the conversation started, oldest first (`ChatVoiceTurns.spokenReplies`).
    case recentReplies([SpokenReply])
    /// The tool the running turn is in (its row's title), or nil.
    case tool(String?)
    case muteToggled
    case setMuted(Bool)
    case sendNow
    case stopOrInterrupt
    case end
    case connection(open: Bool)
    case tick
    case interrupted(TalkPauseCause, detail: String?)
    case questionWaiting(Bool)
    /// The bot asked something that waits for an answer (`VoiceQuestion`); nil: it no longer waits.
    case question(VoiceQuestion?)
    case otherAudio(Bool)
    /// OpenAI said something went wrong; the session goes on.
    case vendorError(String)
    /// The session ended without the phone asking (`session.closed`, or the transport dropped).
    case closed(reason: String, usageSeconds: Double?)
    case finish(TalkEnd)
}

nonisolated enum LiveTalkEffect: Sendable, Equatable {
    /// A Hermes turn: `text` is the bubble and the stored row, `context` rides the model input (`surface: voice-live`).
    case submit(text: String, context: String)
    case stopTurn
    case speak(delegationId: String?, text: String)
    case think(delegationId: String?, text: String)
    case instruct(String)
    /// The live session is ready for the person to speak.
    case connectedChime
    /// What the person said in answer to the bot's question `id`.
    case answerQuestion(id: String, text: String)
    case setMuted(Bool)
    case closeSession
    case haptic(TalkHaptic)
    case ended(TalkEnd)
    /// GPT-Live went away without the person ending it: the conversation goes on with the standard engine.
    case fallBack(reason: String)
    /// [gateway live] The service ended the session at its time limit: the same engine opens a new session in the same
    /// conversation, seeded with the chat.
    case reconnect
}

nonisolated struct LiveTalkState: Sendable, Equatable {
    /// [grok-live] Which voice runs: Grok takes a delegation's answer whole (one function output), so a reply is passed
    /// on once its turn is over instead of sentence by sentence.
    var engine: TalkEngine = .gptLive
    /// [gateway live] The gateway opened this session (Hermes 1.0+): the bot's reply goes sentence by sentence, as GPT-Live's
    /// does, not as one function output.
    var gateway = false
    var wholeAnswers: Bool { engine == .grokLive && !gateway }
    /// The session was given some of the chat (`LiveVoiceWire.history`): the voice is told that is only its latest part.
    var seeded = false
    /// A closed transport cannot later become ready, even if its readiness callback was already queued.
    var readinessInvalidated = false
    /// The person's words have been heard in this session: until then no delegation becomes a turn.
    var personSpoke = false
    /// The bot's question the voice has asked and the person has not answered yet: what they say next answers it.
    var questionId: String?
    var transcript: [LiveTranscriptFragment] = []
    var assistantSpeaking = false
    /// The delegation Hermes is answering; late replies for an older one are not spoken.
    var delegationId: String?
    /// The reply being spoken and how much of its speech text has gone out.
    var spokenReplyId: String?
    var spokenLength = 0
    /// A reply that was already there when the delegation went out: never spoken.
    var ignoredReplyId: String?
    var lastTool: String?
    /// The newest tool not yet passed on, and when a progress note last went out: one a while into a long turn, then
    /// rarely, as each one is spoken.
    var pendingTool: String?
    var toolNoteAt: TimeInterval?
    /// Everything heard since the last delegation went out (both speakers): the next request is built from it.
    var heard: [LiveTranscriptFragment] = []
    /// The turn was seen running (or answered): idle afterwards means it is over.
    var turnObserved = false
    var submittedAt: TimeInterval = 0
    /// The person's words since their last pause, judged whole for the stop phrase.
    var utterance = ""
    var utteranceAt: TimeInterval?
    /// How much of each reply's speech text has gone to the voice, whichever way it went: a delegation's stream, a turn
    /// the voice did not ask for, or a catch-up of rows the chat only read from history. Owner, 2026-10-28: Hermes
    /// answered the juno and inbox bots' results in the gateway, the phone only read those replies later, and the
    /// voice, never told, kept saying "still waiting". One conversation's replies, so never trimmed (an id dropped
    /// would be said again).
    var passedOn: [String: Int] = [:]
    /// The newest speech texts passed on whole, flattened: a reply read again under another id is not said twice.
    var passedTexts: [String] = []
    /// Replies a catch-up has settled, with the length of their text then: not cleaned for speech again (ten times a
    /// second while anything streams) until that text changes.
    var caughtUp: [String: Int] = [:]
    /// [resume] The newest request handed over and how far its answer got toward the person's ears: a talk ended
    /// before it was heard leaves `unheardRequest` for the next one (`LiveTalkResume`).
    var lastAsked: String?
    var answer: AnswerStage = .none
    /// Rides the first delegation's context, then cleared: the previous talk's answer was never heard.
    var resumeNote: String?
    /// [voice record] Reply message ids handed to the voice, actively being spoken, and fully heard (never includes
    /// replies cut short by barge-in, stop, connection drop, or hang-up before playback finished).
    var pendingSpeakReplyIds: Set<String> = []
    var speakingReplyIds: Set<String> = []
    /// Streaming replies whose already-sent sentences finished playing before the turn ended (promoted to
    /// `heardReplyIds` only if the turn ends with no further unheard text).
    var spokenWhileStreamingIds: Set<String> = []
    var heardReplyIds: Set<String> = []
    /// Most recent batch promoted on `.assistantSpeaking(false)`; moved back to `speakingReplyIds` if playback resumes
    /// after a mid-reply pause without a new handoff, or revoked if barge-in/stop/drop fires immediately after.
    var lastCompletedSpeakIds: Set<String> = []
    var speakingStartedAt: TimeInterval?
    var lastSpeakingEndedAt: TimeInterval?

    enum AnswerStage: Sendable, Equatable { case none, waiting, passed, speaking, heard }

    /// The last request, when the talk ends with its answer not yet out, not yet spoken, or cut off.
    var unheardRequest: String? {
        switch answer {
        case .waiting, .passed, .speaking: lastAsked
        case .none, .heard: nil
        }
    }
}

/// [resume] Owner, 2026-11-18: a talk stopped before its answer was spoken, and the next talk minutes later started
/// cold. The next live talk in the same chat within `window` tells the first request it hands over.
nonisolated struct LiveTalkResume: Sendable, Equatable {
    var request: String
    var endedAt: TimeInterval

    static let window: TimeInterval = 10 * 60
    static let stoppedLine = "(The last reply was stopped before it was spoken; the person is resuming — finish that first.)"

    /// The lines for the first delegation's context, or nil when the earlier talk ended too long ago.
    func note(now: TimeInterval) -> String? {
        guard now >= endedAt, now - endedAt <= Self.window else { return nil }
        let words = String(LiveVoiceWire.collapse(request).prefix(600))
        guard !words.isEmpty else { return nil }
        return "Previous voice chat, User: \(words)\n" + Self.stoppedLine
    }
}

nonisolated enum LiveTalkLoop {
    /// An accepted delegation may sit this long before "idle and no reply" reads as a finished turn.
    static let submitSettleGrace: TimeInterval = 15
    /// Quiet after the person's last words before the utterance is judged as a whole ("stop" ends the chat; "stop the
    /// container" is a request).
    static let utteranceSettle: TimeInterval = 1.5
    /// A progress note waits this long into a turn, and this long after the last one.
    static let toolNoteAfter: TimeInterval = 20
    static let toolNoteEvery: TimeInterval = 45
    /// `heard` is bounded; a request is never this long.
    static let heardKeep = 400
    /// `delegationId` for a turn the voice did not ask for (a bot's message, a finished background job, a schedule):
    /// its answer is spoken too (with no delegation), and the wait is not counted as silence. Owner, build 407: the
    /// conversation paused on silence while a reply to the inbox bot's message sat unspoken.
    static let otherTurn = ""
    /// `passedTexts` is bounded.
    static let passedTextsKeep = 12
    /// A reply this long found inside one already said is a copy of it; a shorter one ("Done.") may just be the same words.
    static let copyWithin = 40

    static func reduce(_ state: inout TalkLoopState, _ live: inout LiveTalkState, _ input: LiveTalkInput, now: TimeInterval) -> [LiveTalkEffect] {
        guard !state.ended else { return [] }
        var effects: [LiveTalkEffect] = []
        let before = state.status

        func refreshStatus() {
            let next: TalkStatus
            if !state.micReady {
                next = .idle
            } else if live.assistantSpeaking {
                next = .speaking
            } else if live.delegationId != nil {
                next = .thinking
            } else {
                next = .listening
            }
            if next != state.status { state.problem = nil }
            state.status = next
        }
        func end(_ reason: TalkEnd) {
            state.ended = true
            live.delegationId = nil
            effects.append(.closeSession)
            effects.append(.ended(reason))
        }
        func setMuted(_ muted: Bool, auto: Bool) {
            guard state.muted != muted else { state.autoMuted = muted && auto && state.autoMuted; return }
            state.muted = muted
            state.autoMuted = muted && auto
            state.silence.reset(now: now)
            state.silenceState = .ok
            effects.append(.setMuted(muted))
        }
        func clearDelegation() {
            live.delegationId = nil
            refreshStatus()
        }
        /// Note how much of a reply has gone to the voice.
        func passed(_ id: String, upTo length: Int, of spoken: String) {
            let before = live.passedOn[id]
            guard before.map({ length > $0 }) ?? true else { return }
            live.passedOn[id] = length
            if length >= spoken.count, !spoken.isEmpty {
                live.passedTexts.append(flat(spoken))
                if live.passedTexts.count > passedTextsKeep { live.passedTexts.removeFirst(live.passedTexts.count - passedTextsKeep) }
            }
        }
        /// Replies the chat holds that nothing has passed on: a turn the phone never saw running (Hermes answering a bot's
        /// message, a background job's report, in the gateway), one under a "Message from" row (never the newest reply),
        /// or a delegation's answer that came after the delegation was let go. Said whole, as general session context.
        func catchUp(_ replies: [SpokenReply]) {
            for reply in replies where !reply.pending && live.caughtUp[reply.messageId] != reply.text.count {
                // The newest reply is the feed's while a delegation (or a turn the voice did not ask for) is open, unless
                // it was there before that went out (the feed never says it).
                if live.delegationId != nil, reply.messageId == state.lastReply?.messageId, reply.messageId != live.ignoredReplyId { continue }
                live.caughtUp[reply.messageId] = reply.text.count
                let spoken = speech(reply)
                let done = live.passedOn[reply.messageId] ?? 0
                guard done < spoken.count else { continue }
                let words = flat(spoken)
                if done == 0, live.passedTexts.contains(where: { $0 == words || (words.count >= copyWithin && $0.contains(words)) }) {
                    live.passedOn[reply.messageId] = spoken.count
                    continue
                }
                let rest = String(Array(spoken)[done...])
                effects.append(.speak(delegationId: nil, text: rest))
                passed(reply.messageId, upTo: spoken.count, of: spoken)
                live.heardReplyIds.remove(reply.messageId)
                live.lastCompletedSpeakIds.remove(reply.messageId)
                // Always enter `pendingSpeakReplyIds` so filler already playing never marks a freshly handed reply heard.
                if live.assistantSpeaking && live.speakingReplyIds.contains(reply.messageId) {
                    live.speakingReplyIds.insert(reply.messageId)
                } else {
                    live.pendingSpeakReplyIds.insert(reply.messageId)
                }
            }
        }

        /// Pass the reply on: whole sentences while it streams, the rest once the turn is over.
        func feed() {
            guard let delegation = live.delegationId, let reply = state.lastReply, reply.messageId != live.ignoredReplyId else { return }
            let id = delegation == otherTurn ? nil : delegation
            live.turnObserved = true
            let spoken = speech(reply)
            let characters = Array(spoken)
            if live.spokenReplyId != reply.messageId {
                live.spokenReplyId = reply.messageId
                live.spokenLength = 0
            }
            // What went out another way (a catch-up while this reply was not the newest) is not said again.
            live.spokenLength = max(live.spokenLength, min(live.passedOn[reply.messageId] ?? 0, characters.count))
            defer { passed(reply.messageId, upTo: live.spokenLength, of: spoken) }
            if reply.pending || state.turnRunning {
                if live.wholeAnswers { return }   // [grok-live] one answer, once the turn is over
                // The last ". " before the end: everything up to it is a finished sentence.
                var cut = live.spokenLength
                if characters.count >= 3 {
                    var index = characters.count - 3
                    while index >= live.spokenLength {
                        if characters[index] == ".", characters[index + 1] == " " { cut = index + 1; break }
                        index -= 1
                    }
                }
                if cut > live.spokenLength {
                    effects.append(.speak(delegationId: id, text: String(characters[live.spokenLength..<cut])))
                    live.spokenLength = cut
                    live.heardReplyIds.remove(reply.messageId)
                    live.spokenWhileStreamingIds.remove(reply.messageId)
                    live.lastCompletedSpeakIds.remove(reply.messageId)
                    if live.assistantSpeaking && live.speakingReplyIds.contains(reply.messageId) {
                        live.speakingReplyIds.insert(reply.messageId)
                    } else {
                        live.pendingSpeakReplyIds.insert(reply.messageId)
                    }
                }
                return
            }
            let fresh = characters.count > live.spokenLength
            if fresh {
                effects.append(.speak(delegationId: id, text: String(characters[live.spokenLength...])))
                live.spokenLength = characters.count
            }
            // [resume] The answer is out; heard once the voice has actually finished playing every sentence of it.
            if !characters.isEmpty {
                if fresh {
                    live.heardReplyIds.remove(reply.messageId)
                    live.spokenWhileStreamingIds.remove(reply.messageId)
                    live.lastCompletedSpeakIds.remove(reply.messageId)
                    if live.assistantSpeaking && live.speakingReplyIds.contains(reply.messageId) {
                        live.speakingReplyIds.insert(reply.messageId)
                        if id != nil, live.answer == .waiting { live.answer = .speaking }
                    } else {
                        live.pendingSpeakReplyIds.insert(reply.messageId)
                        if id != nil, live.answer == .waiting { live.answer = .passed }
                    }
                } else if live.speakingReplyIds.contains(reply.messageId) {
                    if id != nil, live.answer == .waiting { live.answer = .speaking }
                } else if live.pendingSpeakReplyIds.contains(reply.messageId) {
                    if id != nil, live.answer == .waiting { live.answer = .passed }
                } else if live.spokenWhileStreamingIds.remove(reply.messageId) != nil {
                    live.heardReplyIds.insert(reply.messageId)
                    if id != nil, live.answer == .waiting { live.answer = .heard }
                } else if live.heardReplyIds.contains(reply.messageId) {
                    if id != nil, live.answer == .waiting { live.answer = .heard }
                }
            }
            clearDelegation()
        }
        /// A progress note for the newest tool, when one is due.
        func noteTool() {
            guard let id = live.delegationId, id != otherTurn, let tool = live.pendingTool, now - live.submittedAt >= toolNoteAfter,
                  live.toolNoteAt.map({ now - $0 >= toolNoteEvery }) ?? true else { return }
            live.pendingTool = nil
            live.toolNoteAt = now
            effects.append(.think(delegationId: id, text: LiveVoiceWire.toolNote(tool)))
        }
        /// An idle chat after the grace with nothing spoken: the turn ended without words (tools only, an error, Stop).
        func settleIfQuiet() {
            guard let id = live.delegationId, !state.turnRunning,
                  live.turnObserved || now - live.submittedAt > submitSettleGrace else { return }
            if live.spokenLength == 0, id != otherTurn {
                effects.append(.think(delegationId: id, text: LiveVoiceWire.noSpokenResult))
                if live.answer == .waiting { live.answer = .none }   // nothing to hear
            }
            clearDelegation()
        }

        /// A delegation becomes a turn: `asked` is the request when the voice said it (Grok's tool argument), else
        /// everything the person said since the last one.
        func delegate(_ id: String, asked: String?) {
            let (lastTurn, exchange) = LiveVoiceWire.delegationPrompt(LiveVoiceWire.contextWindow(live.transcript))
            var context = exchange
            let request = asked.map(LiveVoiceWire.collapse) ?? LiveVoiceWire.spokenRequest(live.heard)
            let prompt = request.isEmpty ? lastTurn : request
            live.heard = []
            // The voice answers a bare "stop" itself and rarely delegates it; when it does, it ends the chat.
            if !prompt.isEmpty, TalkStopWord.isStop(prompt, config: state.stopPhrases) { end(.said); return }
            guard !prompt.isEmpty else { effects.append(.think(delegationId: id, text: LiveVoiceWire.noSpokenResult)); return }
            // The bot is waiting on a question the voice asked: these words answer it, in the turn that is running.
            if let question = live.questionId {
                live.questionId = nil
                live.delegationId = id
                live.submittedAt = now
                effects.append(.answerQuestion(id: question, text: prompt))
                refreshStatus()
                return
            }
            // A newer request supersedes the one still running: the answer spoken is for what was asked last. The chat
            // steers it into the running reply (or stops that reply when it can't), so the work done so far is kept
            // (owner, 2026-10-28: one thought split into two requests 3 s apart, and the second stopped the first's
            // searches). What the voice had begun saying of the reply so far is not caught up later.
            // What the voice had begun saying of the reply so far is not caught up later, and was never fully heard.
            // If a steered turn's sealed first reply had 100% of its speech text played before this steer arrived,
            // preserve that heard status so the steered turn can fold cleanly once the follow-up finishes.
            var sealedFullyHeardId: String?
            if state.turnRunning, let prev = state.lastReply,
               live.spokenWhileStreamingIds.contains(prev.messageId),
               (live.passedOn[prev.messageId] ?? 0) >= speech(prev).count {
                live.heardReplyIds.insert(prev.messageId)
                sealedFullyHeardId = prev.messageId
            }
            // Moving on to a new delegation cuts off any previous reply that was still waiting to start or mid-speech.
            live.pendingSpeakReplyIds.removeAll()
            live.speakingReplyIds.removeAll()
            live.spokenWhileStreamingIds.removeAll()
            live.lastCompletedSpeakIds.removeAll()
            if state.turnRunning, let id = state.lastReply?.messageId, live.passedOn[id] != nil {
                live.passedOn[id] = .max
                if id != sealedFullyHeardId { live.heardReplyIds.remove(id) }
            }
            live.delegationId = id
            live.spokenReplyId = nil
            live.spokenLength = 0
            live.lastTool = nil
            live.pendingTool = nil
            live.toolNoteAt = nil
            live.turnObserved = false
            live.submittedAt = now
            live.ignoredReplyId = state.lastReply?.messageId
            live.lastAsked = prompt
            live.answer = .waiting
            if let note = live.resumeNote {
                live.resumeNote = nil
                context = context.isEmpty ? note : note + "\n" + context
            }
            effects.append(.submit(text: prompt, context: context))
            refreshStatus()
        }

        switch input {
        case .start:
            state.started = true
            state.silence.reset(now: now)

        case .sessionReady:
            guard state.started, !state.micReady, !live.readinessInvalidated else { break }
            state.micReady = true
            state.listened = true
            state.silence.reset(now: now)
            effects.append(.instruct(LiveVoiceWire.quietWhileWorking))
            if live.seeded { effects.append(.instruct(LiveVoiceWire.chatNote)) }
            if state.muted { effects.append(.setMuted(true)) }
            effects.append(.connectedChime)
            refreshStatus()

        case .sessionFailed(let title, let message, let detail):
            end(.stopped(title: title, message: message, detail: detail))

        case .transcript(let fragment):
            live.transcript.append(fragment)
            if live.transcript.count > LiveVoiceWire.transcriptKeep.limit {
                live.transcript.removeFirst(live.transcript.count - LiveVoiceWire.transcriptKeep.trimTo)
            }
            live.heard.append(fragment)
            if live.heard.count > heardKeep { live.heard.removeFirst(live.heard.count - heardKeep) }
            guard fragment.speaker == .user else { break }
            if !LiveVoiceWire.collapse(fragment.text).isEmpty {
                live.personSpoke = true
                // Belt-and-suspenders barge-in for vendors that don't emit `speech_started`: user words arriving
                // well into active playback (>= 0.8s after speech started, ruling out delayed transcripts of the
                // earlier question) mean the person talked over the voice.
                if live.assistantSpeaking, !live.speakingReplyIds.isEmpty,
                   let startedAt = live.speakingStartedAt, now - startedAt >= 0.8 {
                    if live.answer == .speaking { live.answer = .passed }
                    live.pendingSpeakReplyIds.removeAll()
                    live.speakingReplyIds.removeAll()
                    live.spokenWhileStreamingIds.removeAll()
                    live.lastCompletedSpeakIds.removeAll()
                }
            }
            state.silence.reset(now: now)
            state.silenceState = .ok
            live.utterance += fragment.text
            live.utteranceAt = now

        case .delegation(let id):
            // Nothing is handed to the bot before the person has said a word (see `GrokLiveCalls`'s same rule).
            guard live.personSpoke else {
                effects.append(.think(delegationId: id, text: LiveVoiceWire.nobodyAsked))
                break
            }
            delegate(id, asked: nil)

        case .askAgent(let id, let request):
            delegate(id, asked: request)

        case .steerAgent(let id, let message):
            // The chat steers a request made while its reply runs into that reply (`sendDelegated`); with none running it
            // is a request of its own, so the person's change is never lost.
            delegate(id, asked: message)

        case .cancelAgent:
            // `stopOrInterrupt` without the "stop talking": the voice confirms the cancel in its own words.
            let interrupting = live.assistantSpeaking || !live.speakingReplyIds.isEmpty || !live.pendingSpeakReplyIds.isEmpty
                || state.turnRunning
            if live.answer == .speaking { live.answer = .passed }
            live.pendingSpeakReplyIds.removeAll()
            live.speakingReplyIds.removeAll()
            live.spokenWhileStreamingIds.removeAll()
            live.lastCompletedSpeakIds.removeAll()
            if state.turnRunning { effects.append(.stopTurn) }
            if live.delegationId != nil {
                live.ignoredReplyId = state.lastReply?.messageId
                clearDelegation()
            }
            if interrupting, let id = state.lastReply?.messageId, live.passedOn[id] != nil {
                live.passedOn[id] = .max
                live.heardReplyIds.remove(id)
            }

        case .submitFailed:
            guard let id = live.delegationId, id != otherTurn else { break }
            effects.append(.speak(delegationId: id, text: LiveVoiceWire.couldNotReach))
            effects.append(.haptic(.error))
            clearDelegation()

        case .assistantSpeaking(let speaking):
            live.assistantSpeaking = speaking
            if speaking {
                live.speakingStartedAt = now
                if !live.pendingSpeakReplyIds.isEmpty {
                    live.speakingReplyIds.formUnion(live.pendingSpeakReplyIds)
                    live.pendingSpeakReplyIds.removeAll()
                    live.lastCompletedSpeakIds.removeAll()
                } else if !live.lastCompletedSpeakIds.isEmpty {
                    // The voice resumed after a pause longer than the silence hangover without any new handoff:
                    // move the just-completed batch back to speaking so hanging up during the rest keeps it visible.
                    live.heardReplyIds.subtract(live.lastCompletedSpeakIds)
                    live.speakingReplyIds.formUnion(live.lastCompletedSpeakIds)
                    live.lastCompletedSpeakIds.removeAll()
                    if live.answer == .heard { live.answer = .speaking }
                }
                if live.answer == .passed { live.answer = .speaking }
            } else {
                live.speakingStartedAt = nil
                live.lastSpeakingEndedAt = now
                if !live.speakingReplyIds.isEmpty {
                    let streamingId: String? = (live.delegationId != nil && (state.turnRunning || state.lastReply?.pending == true))
                        ? live.spokenReplyId : nil
                    var completed: Set<String> = []
                    for id in live.speakingReplyIds {
                        if id == streamingId {
                            live.spokenWhileStreamingIds.insert(id)
                        } else {
                            live.heardReplyIds.insert(id)
                            completed.insert(id)
                        }
                    }
                    if !completed.isEmpty { live.lastCompletedSpeakIds = completed }
                    live.speakingReplyIds.removeAll()
                }
                if live.answer == .speaking { live.answer = .heard }
            }
            refreshStatus()

        case .bargeIn:
            if live.answer == .speaking { live.answer = .passed }
            if live.assistantSpeaking || !live.speakingReplyIds.isEmpty || !live.pendingSpeakReplyIds.isEmpty {
                live.pendingSpeakReplyIds.removeAll()
                live.speakingReplyIds.removeAll()
                live.spokenWhileStreamingIds.removeAll()
                live.lastCompletedSpeakIds.removeAll()
            } else if let endedAt = live.lastSpeakingEndedAt, now - endedAt <= 1.0, !live.lastCompletedSpeakIds.isEmpty {
                live.heardReplyIds.subtract(live.lastCompletedSpeakIds)
                live.lastCompletedSpeakIds.removeAll()
                if live.answer == .heard { live.answer = .passed }
            }

        case .level(let level):
            state.silence.observe(status: state.status, level: level, muted: state.muted, now: now)
            if level >= TalkClock.speechLevel { state.silenceState = .ok }

        case .turnRunning(let running):
            let started = running && !state.turnRunning
            state.turnRunning = running
            if started, live.delegationId == nil {
                live.delegationId = otherTurn
                live.spokenReplyId = nil
                live.spokenLength = 0
                live.lastTool = nil
                live.pendingTool = nil
                live.toolNoteAt = nil
                live.submittedAt = now
                live.ignoredReplyId = state.lastReply?.messageId
                refreshStatus()
            }
            if running, live.delegationId != nil { live.turnObserved = true }
            guard !running else { break }
            feed()
            settleIfQuiet()

        case .reply(let reply):
            state.lastReply = reply
            feed()

        case .recentReplies(let replies):
            guard state.micReady else { break }
            catchUp(replies)

        case .tool(let tool):
            guard let id = live.delegationId, let tool, tool != live.lastTool else { break }
            live.lastTool = tool
            live.pendingTool = tool
            noteTool()

        case .muteToggled:
            setMuted(!state.muted, auto: false)

        case .setMuted(let muted):
            setMuted(muted, auto: false)

        case .sendNow:
            guard state.micReady, !state.muted else { break }
            effects.append(.instruct(LiveVoiceWire.respondNow))

        case .stopOrInterrupt:
            // An answer cut off while spoken was not heard (the voice going quiet next is not its end).
            let interruptingActiveSpeech = live.assistantSpeaking || !live.speakingReplyIds.isEmpty
                || !live.pendingSpeakReplyIds.isEmpty || state.turnRunning
            if live.answer == .speaking { live.answer = .passed }
            live.pendingSpeakReplyIds.removeAll()
            live.speakingReplyIds.removeAll()
            live.spokenWhileStreamingIds.removeAll()
            live.lastCompletedSpeakIds.removeAll()
            if state.turnRunning { effects.append(.stopTurn) }
            if live.assistantSpeaking { effects.append(.instruct(LiveVoiceWire.stopTalking)) }
            if live.delegationId != nil {
                live.ignoredReplyId = state.lastReply?.messageId
                clearDelegation()
            }
            // What the voice was cut off saying is not caught up later (never revoke an earlier finished turn).
            if interruptingActiveSpeech, let id = state.lastReply?.messageId, live.passedOn[id] != nil {
                live.passedOn[id] = .max
                live.heardReplyIds.remove(id)
            }

        case .end:
            end(.user)

        case .connection(let open):
            state.connectionOpen = open

        case .tick:
            if let at = live.utteranceAt, now - at >= utteranceSettle {
                let words = live.utterance
                live.utterance = ""
                live.utteranceAt = nil
                if TalkStopWord.isStop(words, config: state.stopPhrases) {
                    // Saying "stop" mid-answer cuts audio off right before the utterance settles: revoke any batch
                    // that went quiet during this utterance so the cut-off answer stays readable.
                    if let endedAt = live.lastSpeakingEndedAt, now - endedAt <= utteranceSettle + 1.0 {
                        live.heardReplyIds.subtract(live.lastCompletedSpeakIds)
                        live.lastCompletedSpeakIds.removeAll()
                    }
                    end(.said)
                    break
                }
            }
            noteTool()
            settleIfQuiet()
            state.silence.observe(status: state.status, level: 0, muted: state.muted, now: now)
            let silence = state.silence.state(status: state.status, muted: state.muted, now: now)
            state.silenceState = silence
            // Idle time is billed: a long silence ends the session as the standard engine pauses.
            if silence == .pause { end(.paused(.silence, detail: nil)) }

        case .interrupted(let cause, let detail):
            end(.paused(cause, detail: detail))

        case .question(let question):
            guard let question else { live.questionId = nil; break }
            guard question.id != live.questionId else { break }
            live.questionId = question.id
            if state.muted, state.autoMuted { setMuted(false, auto: false) }
            let open = live.delegationId.flatMap { $0 == otherTurn ? nil : $0 }
            effects.append(.speak(delegationId: open, text: question.spoken))

        case .questionWaiting(let waiting):
            if waiting {
                // A question the voice has asked is answered by voice: the microphone stays open.
                if !state.muted, live.questionId == nil { setMuted(true, auto: true) }
            } else if state.muted, state.autoMuted {
                setMuted(false, auto: false)
            }

        case .otherAudio(let playing):
            if playing {
                if state.muted { state.autoMuted = false } else { setMuted(true, auto: false) }
            }

        case .vendorError(let message):
            effects.append(.haptic(.warning))
            state.problem = TalkDockState.problemLine(live.engine.title, reason: message)
            state.problemDetail = TalkDockState.problemDetail(live.engine.title, reason: message, detail: nil)

        case .closed(let reason, _):
            // Not the person's doing (their end is recorded first, and nothing comes after it): carry on without it.
            // Audio often decays to quiet right before a drop arrives, so revoke any reply that just ended.
            if let endedAt = live.lastSpeakingEndedAt, now - endedAt <= 3.0 {
                live.heardReplyIds.subtract(live.lastCompletedSpeakIds)
            }
            live.pendingSpeakReplyIds.removeAll()
            live.speakingReplyIds.removeAll()
            live.spokenWhileStreamingIds.removeAll()
            live.lastCompletedSpeakIds.removeAll()
            live.readinessInvalidated = true
            live.delegationId = nil
            // The service's own time limit is not a failure: the conversation goes on with a new session of the same engine.
            effects.append(reason == GatewayLiveWire.sessionLimitReason && live.gateway ? .reconnect : .fallBack(reason: reason))

        case .finish(let reason):
            end(reason)
        }

        if before != state.status, state.status == .thinking || state.status == .speaking { state.silenceState = .ok }
        return effects
    }
}

nonisolated extension LiveVoiceWire {
    /// Interrupt while the voice speaks: there is no "cancel" event in client delegation, so it is told.
    static let stopTalking = "The user interrupted. Stop speaking now and listen."
}

nonisolated extension LiveTalkLoop {
    /// What of a reply the voice is given: its words cleaned for speech, nothing for the bot's way of saying nothing.
    static func speech(_ reply: SpokenReply) -> String {
        Hydration.isSilentWords(reply.text) ? "" : SpeechText.sanitizeForSpeech(reply.text)
    }

    static func flat(_ text: String) -> String { LiveVoiceWire.collapse(text).lowercased() }
}
