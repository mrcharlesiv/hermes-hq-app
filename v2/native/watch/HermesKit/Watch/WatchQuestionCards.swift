import Foundation

/// One question of a question card, and what became of it.
nonisolated struct WatchAskedItem: Hashable, Sendable, Codable {
    var question: String
    /// The chosen answer's words, once the gateway has confirmed one. Never a code or a password (`WatchAsked.asksSecret`).
    var answer: String? = nil
    /// One plain word or sentence in place of an answer ("Answered", "Skipped", "Sending…"); nil while it waits.
    var status: String? = nil

    var settled: Bool { answer != nil || status != nil }
}

/// Every word a person can read or hear on a question. None of them names another device.
nonisolated enum WatchQuestionWords {
    /// The watch cannot take the answer (no fresh reading, a kind it does not know, or the request was already used here).
    static let cantAnswer = "This question can't be answered here."
    static let tooLong = "This question is too long to answer here."
    /// A waiting row the watch could not read at all.
    static let unreadable = "Something is waiting that can't be shown here."
    static let sending = "Sending…"
    /// The answer left the watch and nothing clear came back. The next reading settles it; it is never sent again.
    static let unknown = "Not sure the answer arrived. Checking…"
    /// Answered, and the chosen words are not known (yet), or are private. Said only for a stored result, this watch's
    /// own confirmed answer, or the gateway's word that it was already answered.
    static let answered = "Answered"
    /// It is no longer listed and nothing says that anybody answered (it timed out, the turn was stopped, the
    /// gateway restarted, or it was answered elsewhere): the history tells which.
    static let noLongerWaiting = "No longer waiting"
    static let skipped = "Skipped"
    static let timedOut = "Timed out"
    static let cancelled = "Cancelled"
    static let notAnswered = "Not answered"
    /// The gateway's clear no: nothing was done, and the same answer is not sent again.
    static let refused = "The answer wasn't taken, so nothing was done."
    static let notSent = "Not sent. Try again."
    static let retry = "Try again"
    static let ownAnswer = "Something else…"
    static let openAnswer = "Answer"
    static let several = "Choose any that apply."
    static let send = "Send"
    static let yourAnswer = "Your answer"
    static let sayAgain = "Say it again"
    static let back = "Back"
    /// The orange dot on a bot's row when something of its chat waits for the person (a question or anything else).
    static let waiting = "Waiting for your answer"

    /// Every fixed word of a question, for the test that reads them all.
    static let all = [cantAnswer, tooLong, unreadable, sending, unknown, answered, skipped, timedOut, cancelled, notAnswered,
                      refused, notSent, retry, ownAnswer, openAnswer, several, send, yourAnswer, sayAgain, back, waiting,
                      noLongerWaiting]

    /// The wire's stand-in for a row without readable words (`WatchAsksWire`); never drawn.
    static let placeholder = "Review on iPhone"
}

/// What this watch knows became of a question it showed, until the chat's history says it (`WatchAsked`).
nonisolated struct WatchAskOutcome: Equatable, Sendable {
    enum State: Equatable, Sendable {
        /// The answer is on its way; nothing is confirmed.
        case sending
        /// The gateway confirmed this answer from this watch.
        case answered(String)
        /// The answer left the watch and no clear reply came back.
        case unknown
        /// The gateway said it was already answered (409 `already_answered`); the watch does not know the words.
        case elsewhere
        /// It is no longer listed (or the gateway said it is gone) and nothing says that anybody answered.
        case gone
    }

    /// The gateway's id of the question.
    var id: String
    var question: String
    var state: State
    /// The stored row the question's card stood for when this was noted (`row-…-ask-…`), if history had it.
    var row: String? = nil
    /// The newest stored row then; the question's own row, once read, is newer.
    var newest: Int? = nil
    /// The message the card stood after when history had no row for it.
    var anchor: String? = nil
    /// An approval, not a question: its outcome is its own request's alone (`WatchApprovalCards`), never placed by words.
    var approval = false
    /// An approval's command, for the card that stays once it no longer waits.
    var command: String? = nil
    /// The words of the message the card stood after: that message may become a stored row under another id.
    var anchorWords: String? = nil
    /// The approvals that were listed before this one when the watch noted it: its card keeps its place among theirs.
    var after: [String] = []

    /// What the card shows for it. The words of an answer to a code or password question are never shown.
    func apply(to item: inout WatchAskedItem) {
        if approval {
            switch state {
            case .sending: item.status = WatchApprovalWords.sending
            case .unknown: item.status = WatchApprovalWords.unknown
            case .elsewhere: item.status = WatchApprovalWords.alreadyDecided
            case .gone: item.status = WatchApprovalWords.noLongerWaiting
            case .answered(let words):
                if words.isEmpty { item.status = WatchApprovalWords.alreadyDecided } else { item.answer = words }
            }
            return
        }
        switch state {
        case .sending: item.status = WatchQuestionWords.sending
        case .unknown: item.status = WatchQuestionWords.unknown
        case .elsewhere: item.status = WatchQuestionWords.answered
        case .gone: item.status = WatchQuestionWords.noLongerWaiting
        case .answered(let words):
            if WatchAsked.asksSecret(item.question) || words.isEmpty { item.status = WatchQuestionWords.answered }
            else { item.answer = words }
        }
    }

    /// The request's words with what became of it.
    var item: WatchAskedItem {
        var item = WatchAskedItem(question: question)
        apply(to: &item)
        return item
    }
}

/// One card per question the chat asks, whatever the watch knows of it: a stored call (`WatchAsked`), a listed live
/// request (`WatchAsk`), an answer just given here (`WatchAskOutcome`). They are the same card, in the same place.
nonisolated enum WatchQuestionCards {
    struct Result: Equatable, Sendable {
        /// The chat's messages with every settled question card in its place in time.
        var messages: [WatchMessage]
        /// The question cards that wait (they carry `askID`); drawn last.
        var waiting: [WatchMessage]
        /// Outcomes the history now tells by itself.
        var obsolete: [String]
    }

    static let storedPrefix = "stored-"

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The words a person is shown for a stored question: the stored ones, or the stored ones with something hidden.
    /// Hermes shows a question with its secrets masked (`agent/redact.py`: `***`, `«redacted…»`, `[REDACTED PRIVATE
    /// KEY]`, `abcdef...wxyz`) and stores the call as it was made, so the two can differ in exactly those places.
    static func fits(stored: String, shown: String) -> Bool {
        if same(stored, shown) { return true }
        var pattern = shown.trimmingCharacters(in: .whitespacesAndNewlines)
        for mask in ["[REDACTED PRIVATE KEY]", "***", "..."] { pattern = pattern.replacingOccurrences(of: mask, with: "\u{0}") }
        pattern = pattern.replacingOccurrences(of: "«redacted[^»]*»", with: "\u{0}", options: .regularExpression)
        let pieces = pattern.split(separator: "\u{0}", omittingEmptySubsequences: false).map(String.init)
        // Something was hidden, and enough of the words is left to know the question by.
        guard pieces.count > 1, pieces.reduce(0, { $0 + $1.count }) >= 8 else { return false }
        var rest = Substring(stored.trimmingCharacters(in: .whitespacesAndNewlines))
        for (index, piece) in pieces.enumerated() {
            if index == 0 {
                guard rest.hasPrefix(piece) else { return false }
                rest = rest.dropFirst(piece.count)
            } else if index == pieces.count - 1 {
                return piece.isEmpty || rest.hasSuffix(piece)
            } else if !piece.isEmpty {
                guard let found = rest.range(of: piece) else { return false }
                rest = rest[found.upperBound...]
            }
        }
        return false
    }

    /// The stored call that may still be open: an unsettled question of the chat's last stored row. When that row
    /// draws another card too, the wire puts the row's card message after its question (`WatchWire.messages`).
    static func openRow(_ stored: [WatchMessage]) -> Int? {
        guard var at = stored.indices.last else { return nil }
        let row = WatchHistory.row(stored[at].id)
        while true {
            if stored[at].asked?.contains(where: { !$0.settled }) == true { return at }
            guard at > 0, row != nil, WatchHistory.row(stored[at - 1].id) == row else { return nil }
            at -= 1
        }
    }

    private enum Place { case row(Int), nowhere, unsure }

    /// The stored row an outcome belongs to. By the row it was noted on where there is one. An outcome noted before
    /// the history had the question's row has only the words: it is placed only when exactly one row asked since
    /// then has them, and that row is not another listed question's (the same words asked twice). An answer is never
    /// drawn on a question it may not belong to.
    private static func place(of outcome: WatchAskOutcome, in stored: [WatchMessage], live: [WatchMessage]) -> Place {
        if let id = outcome.row {
            return stored.lastIndex(where: { $0.id == id }).map(Place.row) ?? .nowhere
        }
        let fitting = stored.indices.filter { at in
            guard let items = stored[at].asked, items.contains(where: { fits(stored: $0.question, shown: outcome.question) }) else { return false }
            guard let newest = outcome.newest else { return true }
            return (WatchHistory.row(stored[at].id) ?? .min) > newest
        }
        guard let at = fitting.first else { return .nowhere }
        guard fitting.count == 1 else { return .unsure }
        let request = WatchAskBatch.request(of: outcome.id) ?? outcome.id
        let listedAgain = live.contains { message in
            guard let id = message.askID, id != outcome.id, (WatchAskBatch.request(of: id) ?? id) != request else { return false }
            return same(message.text, outcome.question)
        }
        return listedAgain && at == openRow(stored) ? .unsure : .row(at)
    }

    /// - Parameters:
    ///   - stored: the chat's history, oldest first.
    ///   - tail: what follows it on screen (the person's unsent words, a reply that is arriving).
    ///   - live: the listed questions as the source projects them (`askID`, incarnation, the question as `text`).
    ///   - storedWaits: an unanswered stored question at the end may still wait (the turn is not known to be over).
    static func project(stored: [WatchMessage], tail: [WatchMessage] = [], live: [WatchMessage] = [],
                        outcomes: [WatchAskOutcome] = [], storedWaits: Bool = false) -> Result {
        // An approval's outcome is never a question's (`WatchApprovalCards`).
        let outcomes = outcomes.filter { !$0.approval }
        var stored = stored
        var obsolete: [String] = []
        var loose: [WatchAskOutcome] = []
        let listed = Set(live.compactMap(\.askID))
        // What was answered here goes onto the stored question it belongs to, until the history tells it itself.
        for outcome in outcomes where !listed.contains(outcome.id) {
            let at: Int
            switch place(of: outcome, in: stored, live: live) {
            case .nowhere: loose.append(outcome); continue
            // More than one question it could be: the history tells each row's own end; nothing is guessed.
            case .unsure: obsolete.append(outcome.id); continue
            case .row(let found): at = found
            }
            guard stored[at].asking == true, var items = stored[at].asked,
                  let item = items.firstIndex(where: { !$0.settled && fits(stored: $0.question, shown: outcome.question) }) else {
                obsolete.append(outcome.id)
                continue
            }
            // Shown with something hidden, it stays hidden while the watch tells its end.
            if !same(items[item].question, outcome.question) { items[item].question = outcome.question }
            outcome.apply(to: &items[item])
            stored[at].asked = items
        }
        // The stored call that is still open: a question of the chat's last stored row, while one is unsettled.
        // A row kept from before a relaunch no longer says that it waits (`asking` never leaves memory), but a listed
        // question with the same words is still that row's question: one card, not two.
        var open: Int? = openRow(stored)
        var waiting: [WatchMessage] = []
        for message in live {
            var card = message
            let current = outcomes.first { $0.id == message.askID }
            if let at = open, var items = stored[at].asked,
               let item = items.firstIndex(where: { !$0.settled && fits(stored: $0.question, shown: message.text) }) {
                // The stored question and the listed one are one card: the listed one's answers and words (Hermes
                // may have hidden something in them), the stored one's place.
                items[item].question = message.text
                current?.apply(to: &items[item])
                card = message.retitled(stored[at].id)
                card.asked = items
                stored.remove(at: at)
                open = nil
            } else {
                // Not in the history yet: the card says what it knows, with the answers already given to the same card.
                let request = message.askID.flatMap(WatchAskBatch.request(of:))
                let earlier = loose.filter { request != nil && WatchAskBatch.request(of: $0.id) == request }
                loose.removeAll { outcome in earlier.contains { $0.id == outcome.id } }
                var items = earlier.map { outcome -> WatchAskedItem in
                    var item = WatchAskedItem(question: outcome.question)
                    outcome.apply(to: &item)
                    return item
                }
                var item = WatchAskedItem(question: message.text)
                current?.apply(to: &item)
                items.append(item)
                card.asked = items
            }
            waiting.append(card)
        }
        if let at = open {
            if storedWaits, stored[at].asking == true {
                // Listed nowhere (yet): the same card, in the same place, without answers to give.
                let row = stored.remove(at: at)
                let card = WatchMessage(id: row.id, isUser: false, text: row.asked?.first { !$0.settled }?.question ?? row.text,
                                        question: WatchQuestion(options: [], allowsCustom: false), askID: storedPrefix + row.id,
                                        askNote: WatchQuestionWords.cantAnswer, asked: row.asked, reviewStale: true)
                waiting.insert(card, at: 0)
            }
        }
        // A stored question with nothing left to wait for is words only.
        for at in stored.indices where stored[at].asking == true && stored[at].asked?.allSatisfy(\.settled) == true {
            stored[at].asking = nil
        }
        // An answer the history has no row for yet: its card stays where it stood.
        var messages = stored + tail
        var groups: [(key: String, outcomes: [WatchAskOutcome])] = []
        for outcome in loose where outcome.state != .sending {
            let key = WatchAskBatch.request(of: outcome.id) ?? outcome.id
            if let at = groups.firstIndex(where: { $0.key == key }) { groups[at].outcomes.append(outcome) }
            else { groups.append((key, [outcome])) }
        }
        for group in groups {
            guard let last = group.outcomes.last else { continue }
            let items = group.outcomes.map { outcome -> WatchAskedItem in
                var item = WatchAskedItem(question: outcome.question)
                outcome.apply(to: &item)
                return item
            }
            let card = WatchMessage(id: "ask-" + last.id, isUser: false, text: WatchAsked.words(items), asked: items)
            if let anchor = last.anchor, let at = messages.lastIndex(where: { $0.id == anchor }) { messages.insert(card, at: at + 1) }
            else { messages.append(card) }
        }
        return Result(messages: messages, waiting: waiting, obsolete: obsolete)
    }

    /// The waiting card of the same question as `message`, as the chat shows it now (a stored card the gateway has
    /// listed meanwhile is that same question).
    static func current(of message: WatchMessage, in messages: [WatchMessage]) -> WatchMessage? {
        guard !message.approval, message.question != nil else { return nil }
        return messages.first { $0.askID != nil && $0.question != nil && !$0.approval
            && ($0.id == message.id || same($0.text, message.text)) }
    }
}

private extension WatchMessage {
    /// The same message under a stored row's id (`id` is a constant).
    nonisolated func retitled(_ id: String) -> WatchMessage {
        WatchMessage(id: id, isUser: isUser, text: text, question: question, askID: askID,
                     askGeneration: askGeneration, askIncarnation: askIncarnation,
                     askNote: askNote, askStep: askStep, reviewStale: reviewStale)
    }
}

/// What a question card shows in the chat and after a tap. The views draw only from this, so a test can walk every
/// state and read every word.
nonisolated struct WatchQuestionFace: Equatable, Sendable {
    /// The card's lines: each question, with its answer or a plain word once it is settled.
    var lines: [WatchAskedItem]
    /// A tap opens the answers.
    var opens: Bool

    init(_ message: WatchMessage) {
        var lines = message.asked ?? [WatchAskedItem(question: message.text, answer: message.question?.answer)]
        for at in lines.indices where lines[at].question == WatchQuestionWords.placeholder || lines[at].question.isEmpty {
            lines[at].question = WatchQuestionWords.unreadable
        }
        self.lines = lines
        // While an answer is on its way, or its fate is not known yet, there is nothing to choose: the next reading
        // says whether the question still waits.
        opens = message.askID != nil
            && !lines.contains { $0.status == WatchQuestionWords.sending || $0.status == WatchQuestionWords.unknown }
    }

    var accessibilityLabel: String {
        lines.map { line in [line.question, line.answer.map { "\(WatchQuestionWords.yourAnswer): \($0)" } ?? line.status]
            .compactMap { $0 }.joined(separator: ". ") }.joined(separator: ". ")
    }
    var accessibilityHint: String? { opens ? "Opens the answers" : nil }

    /// The words above the answers after a tap; nil when the row has none to show.
    static func words(_ message: WatchMessage) -> String? {
        message.text == WatchQuestionWords.placeholder || message.text.isEmpty ? nil : message.text
    }

    /// The one sentence shown in place of the answers when the watch cannot take one.
    static func note(_ message: WatchMessage) -> String {
        if words(message) == nil { return WatchQuestionWords.unreadable }
        return message.askNote ?? WatchQuestionWords.cantAnswer
    }

    /// Everything a person can meet on this card: for the test that reads it all.
    var everyWord: [String] {
        lines.flatMap { [$0.question, $0.answer, $0.status].compactMap { $0 } } + [accessibilityLabel, accessibilityHint].compactMap { $0 }
    }
}
