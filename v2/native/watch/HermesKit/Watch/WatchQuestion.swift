import Foundation

/// A question the bot asks with a few answers to pick from (Hermes `clarify`). The question's words are the message's
/// text; this holds the answers and, once one is picked, that one.
nonisolated struct WatchQuestion: Hashable, Sendable, Codable {
    var options: [String]
    /// The person may also answer in their own words (typed or dictated); Hermes `clarify` allows it unless it is
    /// told otherwise.
    var allowsCustom = true
    /// The answer picked; nil while the question waits for one.
    var answer: String? = nil

    var isAnswered: Bool { answer != nil }

    /// One of the options, or (when allowed) the person's own words.
    func accepts(_ option: String) -> Bool {
        options.contains(option) || (allowsCustom && !option.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

extension WatchMessage {
    /// A question still waiting for an answer.
    var asksQuestion: Bool { question.map { !$0.isAnswered } ?? false }

    /// One line for the chat's card: the question's first line, whitespace collapsed.
    var questionSummary: String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// One question's answer on screen, in its card's sheet or inline. A tap sends that answer at once (`pending` →
/// `answering`); `answering` plays the chosen frame's animation, then the question shows the answer (`answered`).
/// Once an answer is chosen, another tap changes nothing.
nonisolated enum WatchAnswerPhase: Hashable, Sendable {
    case pending
    case answering(String)
    case answered(String)

    /// How the question comes on screen: answered already (here or on another device), or waiting.
    init(_ question: WatchQuestion?) {
        self = question?.answer.map { .answered($0) } ?? .pending
    }

    var chosen: String? {
        switch self {
        case .pending: nil
        case .answering(let option), .answered(let option): option
        }
    }

    /// A tap on an answer. Only a waiting question takes one.
    func choosing(_ option: String) -> WatchAnswerPhase { self == .pending ? .answering(option) : self }
    /// The chosen frame's animation ended.
    func settled() -> WatchAnswerPhase {
        if case .answering(let option) = self { return .answered(option) }
        return self
    }
    /// The source says the question was answered (here, or elsewhere while it was on screen): a waiting question
    /// shows that answer without an animation; one being answered here keeps its own.
    func resolved(_ answer: String?) -> WatchAnswerPhase {
        guard self == .pending, let answer else { return self }
        return .answered(answer)
    }
}

extension WatchConversationSource {
    /// A source without questions takes no answer. The demo keeps its answers on the watch; the live source sends them
    /// to the Hermes HQ plugin (`WatchAsk`, v2/docs/watch.md).
    func answer(_ option: String, toQuestion messageID: String, in conversation: String) -> Bool { false }
}
