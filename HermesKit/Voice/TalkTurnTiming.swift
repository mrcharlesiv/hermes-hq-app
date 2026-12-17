// How long each step of a Talk turn takes, from the end of what the person said to the first sound of the answer
// (docs/spec/3x-talk.md §4.5, issue #729). Like the desktop's Voice Chat timing it keeps only the moments and the
// gaps between them, never a word of what was said or answered.
//
// One turn is timed at a time: it starts when a take ends with speech and is written once, when the answer becomes
// audible (or when the turn is dropped). A step that did not happen in a turn (no live words, no speech stream) is
// left out of the line.
//
//   talk timing: speech_end 0 · transcribe_start +4 · transcript_ready +912 · prompt_sent +930 · first_delta +2210 ·
//                first_sentence +2480 · tts_request +2490 · first_audio +3105 · playback +3118 (ms)
//
// `AppLog` gets the summary as a note, and every moment as a detailed (trace) line the moment it happens.

import Foundation
import QuartzCore

nonisolated enum TalkTurnMark: String, CaseIterable, Sendable {
    /// The take ended (quiet after speech, Send Now or the longest take).
    case speechEnd = "speech_end"
    /// The recording (or the live words' last sound) was handed to the network.
    case transcribeStart = "transcribe_start"
    /// The whole recording is on the gateway (live words: Hermes was told the take ended).
    case uploadDone = "upload_done"
    /// The words of the turn are known.
    case transcriptReady = "transcript_ready"
    /// `prompt.submit` went out.
    case promptSent = "prompt_sent"
    /// The first piece of the reply's text arrived.
    case firstDelta = "first_delta"
    /// The speech session was given its first text (and the spoken reply's first sentence can be cut from it).
    case firstSentence = "first_sentence"
    /// The speech socket was open and the first text frame went out on it.
    case ttsRequest = "tts_request"
    /// The first audio bytes came back.
    case firstAudio = "first_audio"
    /// The first audio was handed to the speaker.
    case playback = "playback"
}

nonisolated struct TalkTurnTiming: Sendable, Equatable {
    private(set) var marks: [TalkTurnMark: Double] = [:]
    /// Extra facts worth a number: how long the speech socket took to open, whether it was prepared at send.
    private(set) var facts: [String: String] = [:]

    var isFinished: Bool { marks[.playback] != nil }

    /// The first time a moment happens counts; a later one of the same kind is ignored.
    @discardableResult
    mutating func mark(_ mark: TalkTurnMark, at time: Double) -> Bool {
        guard marks[mark] == nil else { return false }
        marks[mark] = time
        return true
    }

    mutating func note(_ key: String, _ value: String) { facts[key] = value }

    /// Milliseconds from the turn's start (the end of speech) to `mark`.
    func ms(_ mark: TalkTurnMark) -> Int? {
        guard let start = marks[.speechEnd], let at = marks[mark] else { return nil }
        return Int(((at - start) * 1000).rounded())
    }

    /// Milliseconds between two moments, nil when either is missing.
    func gap(_ from: TalkTurnMark, _ to: TalkTurnMark) -> Int? {
        guard let a = marks[from], let b = marks[to] else { return nil }
        return Int(((b - a) * 1000).rounded())
    }

    /// The one line the log keeps: every moment that happened, in order, as milliseconds since the end of speech.
    var line: String {
        var parts: [String] = []
        for mark in TalkTurnMark.allCases {
            guard let at = ms(mark) else { continue }
            parts.append(mark == .speechEnd ? "\(mark.rawValue) 0" : "\(mark.rawValue) +\(at)")
        }
        var text = "talk timing: " + parts.joined(separator: " · ") + " (ms)"
        if let gap = gap(.firstDelta, .playback) { text += " · text to sound \(gap)"  }
        for key in facts.keys.sorted() { text += " · \(key) \(facts[key] ?? "")" }
        return text
    }
}

/// The turn being timed. Every moment is marked from the main actor.
@MainActor enum TalkTiming {
    private(set) static var current: TalkTurnTiming?
    /// The last turn's timing, kept for tests and Voice Diagnostics.
    private(set) static var last: TalkTurnTiming?
    /// The time source (tests set it).
    static var now: () -> Double = { CACurrentMediaTime() }

    /// A turn starts: the take ended.
    static func begin() {
        if current != nil { drop("next turn began") }
        current = TalkTurnTiming()
        current?.mark(.speechEnd, at: now())
    }

    /// Marks `mark` in the turn being timed (nothing is timed: nothing happens).
    static func mark(_ mark: TalkTurnMark, at time: Double? = nil) {
        guard var turn = current else { return }
        let at = time ?? now()
        guard turn.mark(mark, at: at) else { return }
        current = turn
        if let ms = turn.ms(mark) { AppLog.trace("talk", "timing \(mark.rawValue) +\(ms) ms") }
        if mark == .playback { finish() }
    }

    static func note(_ key: String, _ value: String) {
        current?.note(key, value)
    }

    /// The turn's timing is written and the next one can begin.
    static func finish() {
        guard let turn = current else { return }
        current = nil
        last = turn
        AppLog.note("talk", turn.line)
    }

    /// The turn ended without sound (stopped, failed, nothing to say): what happened so far is written once.
    static func drop(_ why: String) {
        guard var turn = current, turn.marks.count > 1 else { current = nil; return }
        turn.note("ended", why)
        current = nil
        last = turn
        AppLog.note("talk", turn.line)
    }

    static func reset() {
        current = nil
        last = nil
        now = { CACurrentMediaTime() }
    }
}
