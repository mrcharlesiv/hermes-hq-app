// When a Talk take ends, as the words say (docs/spec/3x-talk.md §4.1). A fixed quiet window is either dead air after a
// finished question or a cut-off in the middle of a thought; the live words say which. Ported from the desktop's
// `apps/desktop/src/lib/voice-endpointing.ts`, with Polish next to English: a turn that reads as finished ends after the
// short hold (600 ms), one that trails off ("and…", "um", "the", "i…", "ale…", "że…") or that has no words yet waits for the
// long one (up to 1,400 ms). With no live words at all the take ends as it always did, after the fixed 1.25 s.
//
// Pure functions over the words so far; `TalkController` asks for the hold each time the live words change and hands it
// to the capture (`TalkCapturing.setTakeSilence`). Never logs or keeps the words.

import Foundation

/// The language a turn's words are read as. English and Polish have their own words that promise more.
nonisolated enum EndpointLanguage: String, Sendable, Equatable, CaseIterable {
    case english, polish

    /// Polish letters English never uses.
    private static let polishLetters: Set<Unicode.Scalar> = ["ą", "ć", "ę", "ł", "ń", "ó", "ś", "ź", "ż"]
    /// Words that say a sentence is Polish (none is also an English word).
    private static let polishWords: Set<String> = [
        "się", "że", "jest", "nie", "czy", "jak", "ale", "oraz", "który", "która", "które", "żeby", "bo", "mam", "proszę",
        "dzisiaj", "jutro", "wszystko", "dla", "przez", "jeśli", "jeżeli", "teraz", "cześć", "dzięki", "gdzie", "kiedy",
        "dlaczego", "ile", "kto", "pokaż", "sprawdź", "ustaw", "włącz", "wyłącz", "otwórz", "znajdź", "powiedz", "mnie", "mój",
        "moja", "moje", "jego", "jej", "też", "jeszcze", "już", "tylko", "bardzo", "dobrze", "dziękuję", "tak", "więc", "czyli"
    ]
    /// Words that say a sentence is English (none is also a Polish word).
    private static let englishWords: Set<String> = [
        "the", "and", "is", "are", "you", "what", "how", "can", "could", "would", "should", "please", "this", "that", "with",
        "for", "it's", "my", "of", "have", "has", "does", "did", "will", "tell", "show", "set", "turn", "when", "where", "which",
        "who", "why", "me", "your", "about", "from", "then", "but", "or", "not"
    ]

    /// The language of `transcript`: Polish letters or more Polish words than English ones say Polish, the reverse says
    /// English, and a tie (or too little to tell) is the device's first language.
    static func detect(_ transcript: String, preferred: [String] = Locale.preferredLanguages) -> EndpointLanguage {
        let lower = transcript.lowercased()
        if lower.unicodeScalars.contains(where: polishLetters.contains) { return .polish }
        let spoken = TalkEndpointing.words(lower)
        let polish = spoken.filter(polishWords.contains).count
        let english = spoken.filter(englishWords.contains).count
        if polish != english { return polish > english ? .polish : .english }
        return preferred.first?.lowercased().hasPrefix("pl") == true ? .polish : .english
    }
}

nonisolated enum UtteranceShape: Sendable, Equatable {
    case complete, incomplete
}

/// The holds a conversation ends a take with (`voice.endpoint_ms`, `voice.endpoint_max_ms`, `voice.silence_duration`).
nonisolated struct EndpointPrefs: Sendable, Equatable {
    /// A quiet window the person set (`voice.silence_duration` changed from Hermes' default): it wins over the words.
    var fixedMs: Int?
    /// The hold when the words read as finished.
    var endpointMs = TalkEndpointing.defaultEndpointMs
    /// The hold when they trail off.
    var endpointMaxMs = TalkEndpointing.defaultEndpointMaxMs
    /// The window while no words are known (this device or Hermes heard none yet, or nothing hears this take).
    var fallbackMs = TalkConfig.silenceDefaultMs

    init(fixedMs: Int? = nil, endpointMs: Int = TalkEndpointing.defaultEndpointMs, endpointMaxMs: Int = TalkEndpointing.defaultEndpointMaxMs,
         fallbackMs: Int = TalkConfig.silenceDefaultMs) {
        self.fixedMs = fixedMs
        self.endpointMs = endpointMs
        self.endpointMaxMs = endpointMaxMs
        self.fallbackMs = fallbackMs
    }
}

nonisolated enum TalkEndpointing {
    static let defaultEndpointMs = 600
    static let defaultEndpointMaxMs = 1_400

    // MARK: Words that promise more

    /// The desktop's list (`TRAILING_INCOMPLETE`): conjunctions, fillers, articles, prepositions and possessives never end a
    /// thought.
    static let englishTrailing: Set<String> = [
        "a", "about", "actually", "after", "ah", "an", "and", "as", "at", "because", "before", "but", "by", "cause", "er", "erm",
        "for", "from", "hmm", "if", "in", "into", "is", "like", "mm", "my", "of", "on", "or", "our", "so", "than", "that", "the",
        "their", "then", "to", "uh", "um", "unless", "until", "was", "what", "when", "where", "which", "while", "with", "your"
    ]

    /// Polish: conjunctions, fillers, prepositions, relative and possessive words that a sentence never stops on.
    static let polishTrailing: Set<String> = [
        // conjunctions and linking words
        "i", "a", "albo", "ale", "czy", "że", "żeby", "aby", "bo", "ponieważ", "gdyż", "oraz", "lub", "czyli", "więc", "jeśli",
        "jeżeli", "gdy", "kiedy", "jak", "jako", "niż", "choć", "chociaż", "zanim", "dopóki", "podczas", "natomiast", "zatem",
        // relative and question words that open a clause
        "który", "która", "które", "którego", "której", "którym", "którą", "których", "gdzie", "kto", "czyj", "dlaczego",
        // fillers
        "no", "to", "yy", "yyy", "yyyy", "ee", "eee", "eeee", "hmm", "mm", "mhm", "znaczy", "jakby",
        // prepositions
        "w", "we", "z", "ze", "na", "do", "od", "o", "u", "po", "za", "przez", "przy", "dla", "bez", "pod", "nad", "przed",
        "między", "obok", "wśród", "wobec", "według", "około", "przeciw",
        // possessives and demonstratives
        "mój", "moja", "moje", "mojego", "mojej", "twój", "twoja", "twoje", "jego", "jej", "ich", "nasz", "nasza", "nasze", "wasz",
        "ten", "ta", "te", "tego", "tej", "tych", "tym", "taki", "taka", "takie"
    ]

    /// Opening words of a question or a command: such an utterance is usually whole once the speaker pauses, even when the
    /// live words have no punctuation yet (the desktop's `COMPLETE_OPENERS`).
    static let englishOpeners: Set<String> = [
        "are", "call", "can", "check", "could", "did", "do", "does", "find", "give", "how", "is", "open", "play", "read", "remind",
        "search", "send", "set", "should", "show", "start", "tell", "turn", "was", "what", "when", "where", "which", "who", "why",
        "will", "would"
    ]

    static let polishOpeners: Set<String> = [
        "czy", "jak", "co", "gdzie", "kiedy", "dlaczego", "ile", "który", "która", "które", "kto", "jaki", "jaka", "jakie",
        "pokaż", "sprawdź", "ustaw", "włącz", "wyłącz", "otwórz", "zamknij", "znajdź", "wyszukaj", "przypomnij", "powiedz", "daj",
        "podaj", "uruchom", "wyślij", "zadzwoń", "odtwórz", "zagraj", "przeczytaj", "zrób", "dodaj", "usuń", "przełącz", "zacznij",
        "zatrzymaj", "napisz", "stwórz", "utwórz", "wyświetl", "przejdź", "zapisz", "opowiedz", "wytłumacz", "wyjaśnij"
    ]

    static func trailing(_ language: EndpointLanguage) -> Set<String> {
        language == .polish ? polishTrailing : englishTrailing
    }

    static func openers(_ language: EndpointLanguage) -> Set<String> {
        language == .polish ? polishOpeners : englishOpeners
    }

    // MARK: Reading the words

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are literals of this file; one that did not compile would be a programming error.
        (try? NSRegularExpression(pattern: pattern)) ?? NSRegularExpression()
    }
    private static let sentenceEnd = regex("[.!?。！？][\"'”’)\\]]*$")
    private static let continuation = regex("[,;:\\-–—…]$")
    private static let possessive = regex("[’']s\\b")
    private static let wordCharacters: CharacterSet = {
        var set = CharacterSet.letters
        set.formUnion(.decimalDigits)
        set.insert(charactersIn: "'")
        return set
    }()

    /// The lower-case words of `text`, without punctuation or a possessive's "'s".
    static func words(_ text: String) -> [String] {
        let lower = text.lowercased()
        let stripped = possessive.stringByReplacingMatches(in: lower, range: NSRange(location: 0, length: (lower as NSString).length), withTemplate: "")
        return stripped.components(separatedBy: wordCharacters.inverted).filter { !$0.isEmpty }
    }

    private static func matches(_ expression: NSRegularExpression, _ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    /// Whether the words so far read as a finished turn. A bare stop phrase is incomplete on purpose: "Stop. Actually, …"
    /// must not end at the full stop.
    static func shape(of transcript: String, language: EndpointLanguage? = nil, isStopPhrase: (String) -> Bool = { _ in false }) -> UtteranceShape {
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let spoken = words(text)
        guard let first = spoken.first, let last = spoken.last, !isStopPhrase(text), !matches(continuation, text) else { return .incomplete }
        let language = language ?? EndpointLanguage.detect(text)
        if trailing(language).contains(last) { return .incomplete }
        return matches(sentenceEnd, text) || openers(language).contains(first) ? .complete : .incomplete
    }

    /// The quiet (ms) that ends the take, given the words heard so far.
    static func holdMs(_ transcript: String, prefs: EndpointPrefs, language: EndpointLanguage? = nil,
                       isStopPhrase: (String) -> Bool = { _ in false }) -> Int {
        if let fixed = prefs.fixedMs { return fixed }
        guard !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return prefs.fallbackMs }
        switch shape(of: transcript, language: language, isStopPhrase: isStopPhrase) {
        case .complete: return prefs.endpointMs
        case .incomplete: return max(prefs.endpointMs, prefs.endpointMaxMs)
        }
    }
}
