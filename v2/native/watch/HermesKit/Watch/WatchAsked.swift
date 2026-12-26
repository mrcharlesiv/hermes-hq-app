import Foundation

/// A stored question in the chat's history (the bot's `clarify` tool call), as plain words.
///
/// The iPhone draws such a call as its question card. On the watch a waiting question is the live card's job
/// (`WatchAsk`), so history shows only words: the question and, once the bot got one, the answer. A call whose answer is
/// not in the page yet is marked (`isAsking`), so the live source can put the real card in its place and never show both.
/// Approvals and private requests (sudo, secret, vault) are never read here.
nonisolated enum WatchAsked {
    struct Question: Equatable, Sendable {
        var text: String
        var options: [String] = []
        /// What the bot was told; nil when nothing was answered (skipped, timed out, or not answered yet).
        var answer: String? = nil
    }

    static let tool = "clarify"
    static let answeredPrivately = "Answered."
    /// English and Polish (with its inflected forms, written without diacritics: the question is folded the same way).
    private static let secretWords: Set<String> = [
        "code", "codes", "otp", "pin", "pins", "password", "passwords", "passcode", "passcodes", "passphrase",
        "secret", "secrets", "token", "tokens", "key", "keys", "cvc", "cvv", "ssn", "iban",
        "kod", "kodu", "kodowi", "kodem", "kodzie", "kody", "kodow", "kodom", "kodami", "kodach",
        "haslo", "hasla", "haslu", "haslem", "hasle", "hasel", "haslom", "haslami", "haslach",
        "pinu", "pinowi", "pinem", "pinie", "piny", "pinow", "pinami",
        "tokenu", "tokena", "tokenowi", "tokenem", "tokenie", "tokeny", "tokenow", "tokenami", "tokenach",
        "klucz", "klucza", "kluczowi", "kluczem", "kluczu", "klucze", "kluczy", "kluczom", "kluczami", "kluczach",
        "sekret", "sekretu", "sekretowi", "sekretem", "sekrecie", "sekrety", "sekretow", "sekretami", "sekretach"]

    /// A question that asks for a code, a password or another secret (the iPhone gives such a question its
    /// verification-code field). Wider than the iPhone's rule on purpose: a wrong yes only hides an answer.
    /// Letters are compared without their marks ("hasło" is "haslo"). The wire has no sign that a question is
    /// secret, so a question in another language, or one that names its secret in other words, is not known as one.
    static func asksSecret(_ question: String) -> Bool {
        let plain = question.lowercased().replacingOccurrences(of: "ł", with: "l")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        let words = plain.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return !secretWords.isDisjoint(with: words)
    }

    /// The questions a stored call asks: Hermes's `questions: [{question, choices}]`, or the older single `question`.
    static func questions(call: [String: Any]) -> [Question] {
        let function = call["function"] as? [String: Any]
        guard (function?["name"] ?? call["name"]) as? String == tool else { return [] }
        let raw = function?["arguments"] ?? call["arguments"] ?? call["args"]
        let args: [String: Any]
        if let text = raw as? String, let data = text.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { args = parsed }
        else { args = raw as? [String: Any] ?? [:] }
        let listed = args["questions"] as? [[String: Any]] ?? (args["question"] is String ? [args] : [])
        return listed.compactMap { item in
            guard let text = (item["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return Question(text: text, options: (item["choices"] as? [String] ?? []).filter { !$0.isEmpty })
        }
    }

    /// The answers in a stored result, in the questions' order (`{"responses": [{status, user_response}]}`, or the
    /// older `{"user_response": …}`); nil when the text is not such a result.
    static func answers(result: String) -> [String?]? { settled(result: result)?.map(\.answer) }

    /// Each response of a stored result: the answer's words, or one plain word for how it ended without one
    /// (Hermes's `status` skipped / unanswered and `outcome` timed_out / cancelled). Nothing is made up.
    static func settled(result: String) -> [(answer: String?, word: String?)]? {
        guard let data = result.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        let responses = object["responses"] as? [[String: Any]] ?? (object["user_response"] != nil ? [object] : nil)
        let ended: String
        switch object["outcome"] as? String {
        case "timed_out", "timeout": ended = WatchQuestionWords.timedOut
        case "cancelled", "canceled": ended = WatchQuestionWords.cancelled
        default: ended = WatchQuestionWords.notAnswered
        }
        return responses?.map { response in
            let status = response["status"] as? String
            if status == "skipped" { return (nil, WatchQuestionWords.skipped) }
            if let status, status != "answered" { return (nil, ended) }
            if let text = response["user_response"] as? String {
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !words.isEmpty { return (words, nil) }
            }
            if let picks = response["user_response"] as? [String], !picks.isEmpty { return (picks.joined(separator: ", "), nil) }
            return (nil, ended)
        }
    }

    /// The stored results of a page, by the call they answer.
    static func results(_ rows: [[String: Any]]) -> [String: String] {
        var found: [String: String] = [:]
        for row in rows where row["role"] as? String == "tool" {
            guard let call = row["tool_call_id"] as? String, !call.isEmpty else { continue }
            found[call] = WatchWire.text(row["content"])
        }
        return found
    }

    /// The row's questions as messages: one per call. Answered: the words and "Your answer: …". Not answered yet: the
    /// words alone, marked as still asking.
    static func messages(row: [String: Any], id: Int, results: [String: String]) -> [WatchMessage] {
        guard row["role"] as? String == "assistant" else { return [] }
        // A row the iPhone never draws as a bubble (`VisibleText`) shows no question either.
        if let kind = row["display_kind"] as? String, kind == "hidden" || kind == "internal_notification"
            || kind == "system" || kind == "reasoning" || VisibleText.noticeKinds.contains(kind) { return [] }
        return (row["tool_calls"] as? [Any] ?? []).enumerated().compactMap { index, value in
            let call = value as? [String: Any] ?? [:]
            var questions = questions(call: call)
            guard !questions.isEmpty else { return nil }
            let result = (call["id"] as? String).flatMap { results[$0] }
            let outcomes = result.flatMap { Self.settled(result: $0) }
            var items = questions.map { WatchAskedItem(question: $0.text) }
            if let outcomes {
                for (at, outcome) in outcomes.enumerated() where questions.indices.contains(at) {
                    questions[at].answer = outcome.answer
                    // What was typed for a code or a password is never written on the wrist (nor kept on its disk).
                    if outcome.answer != nil, asksSecret(questions[at].text) { items[at].status = WatchQuestionWords.answered }
                    else { items[at].answer = outcome.answer; items[at].status = outcome.word }
                }
            }
            let text = questions.map { question in
                guard let answer = question.answer else { return question.text }
                return asksSecret(question.text) ? "\(question.text)\n\n\(answeredPrivately)" : "\(question.text)\n\nYour answer: \(answer)"
            }.joined(separator: "\n\n")
            // One id for the question whether it waits or is answered: the answered copy replaces the waiting one.
            var message = WatchMessage(id: "row-\(id)-ask-\(index)", isUser: false, text: text, asked: items)
            if result == nil { message.asking = true }
            return message
        }
    }

    /// A card's questions and answers as plain words.
    static func words(_ items: [WatchAskedItem]) -> String {
        items.map { [$0.question, $0.answer ?? $0.status].compactMap { $0 }.joined(separator: "\n\n") }.joined(separator: "\n\n")
    }

    /// A stored question whose answer has not been stored yet.
    static func isAsking(_ message: WatchMessage) -> Bool { message.asking == true }
}
