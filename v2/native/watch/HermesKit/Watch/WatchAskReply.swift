import Foundation

/// What the person answered on the watch, before it becomes the body of `POST /watch/asks/{id}`.
/// Each case names where the words came from, so own words can never be sent as a picked choice or the reverse.
nonisolated enum WatchAskReply: Equatable, Sendable {
    /// One of the choices the question lists, exactly as listed.
    case option(String)
    /// The person's own words, typed or dictated and then confirmed.
    case ownWords(String)
    /// Several of the choices a multi-select question lists.
    case picks([String])
    /// One of the decisions an approval offers.
    case decision(WatchApprovalChoice)

    /// The plugin's limit for an answer in the person's own words (`ASK_TEXT_MAX`).
    static let ownWordsMax = 16_000

    /// The answer as the chat shows it once the gateway confirmed it (several picks as the history lists them; a
    /// decision as the approval's card says it).
    func words(for ask: WatchAsk) -> String? {
        switch (self, ask.kind) {
        case (.decision(let choice), .approval): return WatchApprovalWords.decided(choice)
        case (.decision, _): return nil
        case (.option(let option), _): return option
        case (.ownWords(let words), _): return words.trimmingCharacters(in: .whitespacesAndNewlines)
        case (.picks(let picks), .question(let options, _)): return options.filter(picks.contains).joined(separator: ", ")
        default: return nil
        }
    }

    /// The exact body for `ask`, or nil when `ask` does not take this reply. Nothing is corrected or guessed:
    /// a choice that is not listed, an empty text or a decision the gateway did not offer gives nil.
    func body(for ask: WatchAsk) -> [String: String]? {
        guard ask.limit == nil else { return nil }
        switch (self, ask.kind) {
        case (.option(let option), .question(let options, _)):
            guard !ask.multiSelect, options.contains(option) else { return nil }
            return ["answer": option]
        case (.ownWords(let words), .question(_, let allowsCustom)):
            let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
            // An empty answer is the gateway's "skip"; the watch never skips for the person.
            guard allowsCustom, !text.isEmpty, text.unicodeScalars.count <= Self.ownWordsMax else { return nil }
            return ["answer": text]
        case (.picks(let picks), .question(let options, _)):
            guard ask.multiSelect, !picks.isEmpty, Set(picks).count == picks.count,
                  picks.allSatisfy(options.contains) else { return nil }
            // The iPhone's form for several picks: a JSON array of the choices, in the order the question lists them.
            let ordered = options.filter(picks.contains)
            guard let data = try? JSONEncoder.watchPicks.encode(ordered) else { return nil }
            return ["answer": String(decoding: data, as: UTF8.self)]
        case (.decision(let choice), .approval):
            guard ask.decisions.contains(choice) else { return nil }
            return ["choice": choice.wireName]
        default:
            return nil
        }
    }
}

private extension JSONEncoder {
    nonisolated static var watchPicks: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return encoder
    }
}

extension WatchApprovalChoice {
    /// Hermes's name for the decision (`once`, `session`, `always`, `deny`).
    nonisolated var wireName: String {
        switch self {
        case .runOnce: "once"
        case .allowForChat: "session"
        case .alwaysAllow: "always"
        case .reject: "deny"
        }
    }

    /// The button's words, the iPhone's own (`PromptLayout.buttonTitle`): Run and Reject for a command, Allow and Deny
    /// for anything else Hermes asks leave for (a schedule, a folder, a website).
    nonisolated func watchTitle(command: Bool = true) -> String {
        switch self {
        case .runOnce: command ? WatchApprovalWords.run : WatchApprovalWords.allow
        case .allowForChat: WatchApprovalWords.allowForChat
        case .alwaysAllow: WatchApprovalWords.alwaysAllow
        case .reject: command ? WatchApprovalWords.reject : WatchApprovalWords.deny
        }
    }
}

extension WatchAsk {
    /// An approval of a command, as opposed to a card of jobs or another kind Hermes names (`approval_kind`).
    nonisolated var isCommand: Bool { jobs == 0 && (approvalKind == nil || approvalKind == "command") }
}

/// Why a waiting request cannot be answered on the watch at all. Each has one short sentence that says so.
nonisolated enum WatchAskLimit: Equatable, Sendable {
    /// A change to a file: the watch has no view of the change.
    case edit
    /// The question or one of its choices may have been cut by the gateway.
    case tooLong
    /// A kind of card this build does not know, or a row it could not read.
    case unknown
    /// The row names a turn generation; this build has no contract for answering such a row.
    case versioned

    /// For an approval (`WatchApprovalWords`).
    var sentence: String {
        switch self {
        case .edit: WatchApprovalWords.edit
        case .tooLong: WatchApprovalWords.cutRequest
        case .unknown, .versioned: WatchApprovalWords.cantApprove
        }
    }

    /// The same for a question: one short sentence that names no device.
    var questionSentence: String {
        self == .tooLong ? WatchQuestionWords.tooLong : WatchQuestionWords.cantAnswer
    }
}

extension WatchAsk {
    /// The plugin's cut-offs (`ASK_QUESTION_MAX`, `ASK_CHOICE_MAX`, and 1,000 for an approval's description). It cuts
    /// without saying so, so a text that reaches the cut-off may be incomplete and is never answered from the watch.
    /// Counted as the plugin counts (Python's `len`: unicode scalars).
    nonisolated static let questionMax = 4_000
    nonisolated static let choiceMax = 400
    nonisolated static let descriptionMax = 1_000

    /// Why this request cannot be answered on the watch whatever the connection; nil when it can.
    nonisolated var limit: WatchAskLimit? {
        if edit { return .edit }
        if generation != nil { return .versioned }
        switch kind {
        case .question(let options, let allowsCustom):
            if options.isEmpty && !allowsCustom { return .unknown }
            if text.isEmpty { return .unknown }
            if text.unicodeScalars.count >= Self.questionMax
                || options.contains(where: { $0.unicodeScalars.count >= Self.choiceMax }) { return .tooLong }
            return nil
        case .approval(let command, let choices, _):
            return command.isEmpty || choices.isEmpty ? .unknown : nil
        }
    }

    /// The decisions the watch may send for this approval, in the order its screen shows them. A command the gateway
    /// cut short was not shown whole, and a card that lists jobs needs a choice of jobs the watch cannot show: both
    /// can only be denied here.
    nonisolated var decisions: [WatchApprovalChoice] {
        guard limit == nil, case .approval(_, let choices, let whole) = kind else { return [] }
        let allowed: [WatchApprovalChoice] = whole && jobs == 0 ? [.runOnce, .reject, .allowForChat, .alwaysAllow] : [.reject]
        return allowed.filter(choices.contains)
    }

    /// One short sentence when the watch offers less than the gateway does for this approval; nil otherwise.
    nonisolated var decisionNote: String? {
        guard limit == nil, case .approval(_, _, let whole) = kind else { return nil }
        if jobs > 0 { return WatchApprovalWords.jobs }
        return whole ? nil : WatchApprovalWords.cut(description: text)
    }
}

/// Words of the request screen that a question and an approval share with the iPhone's cards.
nonisolated enum WatchAskWords {
    /// The iPhone's words on its question card (`QuestionDockView`).
    static let ownAnswer = "Something else…"
    static let openAnswer = "Answer"
    static let several = "Choose any that apply."
    static let send = "Send"
    static let question = "Question"
    /// "Question 2 of 3", as the iPhone counts the questions of one card.
    static func question(step: String?) -> String { step.map { "\(question) \($0)" } ?? question }
}
