// The acknowledgement filler (docs/spec/3x-talk.md §4.10): after the person sends a spoken turn, if nothing has started to
// sound ~700 ms later, one short pre-made line ("Mhm, chwilę.") plays in the bot's own voice, so a slow first word doesn't feel
// like a dead line. At most once per turn, never when the reply's audio is already running, off with one switch. The Hermes
// desktop does the same (`HA:apps/desktop/src/lib/voice-acknowledgement.ts`, `voice-ack-cache.ts`). Pure: timing and choice
// only; the clips are rendered by the gateway's speech route and played by the controller.

import Foundation

nonisolated enum AckLanguage: String, Sendable, CaseIterable {
    case polish = "pl", english = "en"

    /// The language of what the person said: Polish letters or a common Polish word say Polish, anything else English; with
    /// nothing to go on (a take that came back empty) the phone's own language.
    static func of(_ text: String, device: String = Locale.current.language.languageCode?.identifier ?? "en") -> AckLanguage {
        let lower = text.lowercased()
        if lower.contains(where: { "ąćęłńóśźż".contains($0) }) { return .polish }
        let words = Set(lower.split(whereSeparator: { !$0.isLetter }).map(String.init))
        if !words.isDisjoint(with: polishWords) { return .polish }
        if words.isEmpty { return device == "pl" ? .polish : .english }
        return .english
    }

    /// Short words that are Polish and not English, for text without a Polish letter ("zrob to dla mnie").
    private static let polishWords: Set<String> = ["jak", "czy", "nie", "tak", "dla", "mnie", "mi", "to", "jest", "sie", "się", "co", "jaki",
                                                    "prosze", "proszę", "dzieki", "dzięki", "napisz", "zrob", "zrób", "sprawdz", "sprawdź",
                                                    "pokaz", "pokaż", "daj", "powiedz", "mozesz", "możesz", "chce", "chcę", "dzien", "dobry"]
}

nonisolated enum AckLines {
    /// Short, neutral, no promise of an answer; each takes about a second to say. Kept to a few so they can be rendered once a
    /// conversation (three small speech requests, only when the filler is on).
    static func lines(_ language: AckLanguage) -> [String] {
        switch language {
        case .polish: ["Mhm, chwilę.", "Już patrzę.", "Moment, sprawdzam."]
        case .english: ["Mhm, one moment.", "Let me check.", "On it."]
        }
    }
}

/// One conversation's filler: when to play, and never twice in a turn.
nonisolated struct AckFiller: Sendable, Equatable {
    /// The pause that has to pass with no sound before the line plays.
    static let delay: TimeInterval = 0.7

    private(set) var armedAt: TimeInterval?
    private(set) var turn = 0
    private var playedTurn = -1
    private var lastLine = -1
    private(set) var language = AckLanguage.english
    var enabled: Bool

    init(enabled: Bool = true) { self.enabled = enabled }

    /// A spoken turn was sent at `now`. Arms the filler for this turn.
    mutating func sent(text: String, at now: TimeInterval, device: String = Locale.current.language.languageCode?.identifier ?? "en") {
        turn += 1
        armedAt = enabled ? now : nil
        language = .of(text, device: device)
    }

    /// Sound started (the reply, a live voice, the person's barge-in) or the turn ended: nothing more to fill.
    mutating func cancel() { armedAt = nil }

    /// Whether the line plays now: armed, the delay is over, no sound yet, not played in this turn. Playing it uses the turn up.
    mutating func due(at now: TimeInterval, soundStarted: Bool) -> Bool {
        guard let armedAt, now - armedAt >= Self.delay - 0.001 else { return false }
        return fire(soundStarted: soundStarted)
    }

    /// The delay has been waited out by the caller's own timer: the same rules, without the clock.
    mutating func fire(soundStarted: Bool) -> Bool {
        guard enabled, armedAt != nil, !soundStarted, playedTurn != turn else { return false }
        playedTurn = turn
        armedAt = nil
        return true
    }

    /// The line to play, avoiding the one just used.
    mutating func pick(from count: Int) -> Int {
        guard count > 0 else { return 0 }
        lastLine = (lastLine + 1) % count
        return lastLine
    }
}

/// The rendered lines of a conversation, in the bot's voice: a handful of small clips, kept for the conversation only.
@MainActor final class AckClips {
    private var clips: [AckLanguage: [SpeechClip]] = [:]
    private var rendering: Set<AckLanguage> = []
    var render: @MainActor (String) async throws -> SpeechClip

    init(render: @escaping @MainActor (String) async throws -> SpeechClip) { self.render = render }

    func clips(for language: AckLanguage) -> [SpeechClip] { clips[language] ?? [] }

    /// Renders a language's lines once; a line that fails is skipped (the filler just has fewer, or none).
    func prepare(_ language: AckLanguage) async {
        guard clips[language] == nil, !rendering.contains(language) else { return }
        rendering.insert(language)
        defer { rendering.remove(language) }
        var made: [SpeechClip] = []
        for line in AckLines.lines(language) {
            guard !Task.isCancelled else { return }
            if let clip = try? await render(line), !clip.data.isEmpty { made.append(clip) }
        }
        clips[language] = made
    }
}
