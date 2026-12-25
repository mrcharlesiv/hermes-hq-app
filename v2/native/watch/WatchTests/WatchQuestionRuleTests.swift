import Foundation
import Testing
@testable import HermesWatch

// The rule for questions on the watch: in the chat exactly one card per question with the question's own words; after
// a tap its full words and the answers; once answered, here or anywhere else, the same card shows the answer.
// No word on a question names another device.

@MainActor private struct RuleRelay: WatchRelay { func send(_ message: WatchRelayMessage) async throws {} }

private enum Rule {
    static let trail = "Which trail should I plan?"
    static let plain: [String: Any] = ["id": "q-one", "kind": "question", "question": trail,
                                       "choices": ["Loop", "Ridge"], "multi_select": false, "allows_text": true]
    static let request = "srq-0123456789ab"
    static func step(_ index: Int, _ question: String, _ choices: [String] = [], several: Bool = false) -> [String: Any] {
        ["id": "\(request):q\(index - 1)", "kind": "question", "question": question, "choices": choices,
         "multi_select": several, "allows_text": true, "batch": ["index": index, "of": 3]]
    }
    static let days = "Which days could you walk?"
    static let bring = "Anything the group should bring?"

    static func call(_ id: String, _ arguments: [String: Any]) -> [String: Any] {
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        return ["id": id, "type": "function", "function": ["name": "clarify", "arguments": text]]
    }
    static let one: [String: Any] = ["questions": [["question": trail, "choices": ["Loop", "Ridge"]]]]
    static let three: [String: Any] = ["questions": [["question": trail, "choices": ["Loop", "Ridge"]],
                                                     ["question": days, "choices": ["Friday", "Saturday"], "multi_select": true],
                                                     ["question": bring]]]
    /// The chat's stored rows: the person's words, the bot's, the question call and, once it has one, its result.
    static func rows(_ arguments: [String: Any] = one, result: String? = nil) -> [[String: Any]] {
        var rows: [[String: Any]] = [["id": 3, "role": "user", "content": "Plan the weekend walk"],
                                     ["id": 4, "role": "assistant", "content": "One thing first.", "tool_calls": [call("call-1", arguments)]]]
        if let result {
            rows.append(["id": 5, "role": "tool", "tool_call_id": "call-1", "content": result])
            rows.append(["id": 6, "role": "assistant", "content": "The ridge path it is."])
        }
        return rows
    }
    static let ridge = #"{"responses": [{"question": "Which trail should I plan?", "status": "answered", "user_response": "Ridge"}], "outcome": "submitted"}"#
    static func stored(_ arguments: [String: Any] = one, result: String? = nil) -> [WatchMessage] { WatchWire.messages(rows(arguments, result: result)) }
    static func live(_ row: [String: Any] = plain) throws -> WatchMessage { try #require(WatchAsksWire.ask(row)).message() }

    /// The question cards among what the chat shows: waiting ones and settled ones.
    static func cards(_ shown: [WatchMessage]) -> [WatchMessage] { shown.filter { $0.asked != nil || ($0.askID != nil && $0.question != nil) } }
    static func outcome(_ state: WatchAskOutcome.State, id: String = "q-one", question: String = trail, row: String? = "row-4-ask-0") -> WatchAskOutcome {
        WatchAskOutcome(id: id, question: question, state: state, row: row, newest: 4, anchor: "row-4")
    }
}

/// The same words asked twice in one turn: rows 41 (asked), 42 (its stored answer), 43 (asked again).
private enum Twice {
    static let again = "Continue?"
    static func ask(_ id: String) -> [String: Any] {
        ["id": id, "kind": "question", "question": again, "choices": ["Yes", "No"], "multi_select": false, "allows_text": true]
    }
    static func result(_ word: String) -> String {
        #"{"responses": [{"question": "Continue?", "status": "answered", "user_response": "\#(word)"}], "outcome": "submitted"}"#
    }
    static let arguments: [String: Any] = ["questions": [["question": again, "choices": ["Yes", "No"]]]]
    static func rows(first: String? = result("Yes"), again second: Bool = true, second secondResult: String? = nil) -> [[String: Any]] {
        var rows: [[String: Any]] = [["id": 40, "role": "user", "content": "Tidy the notes"],
                                     ["id": 41, "role": "assistant", "content": "", "tool_calls": [Rule.call("call-1", arguments)]]]
        if let first { rows.append(["id": 42, "role": "tool", "tool_call_id": "call-1", "content": first]) }
        if second { rows.append(["id": 43, "role": "assistant", "content": "", "tool_calls": [Rule.call("call-2", arguments)]]) }
        if let secondResult { rows.append(["id": 44, "role": "tool", "tool_call_id": "call-2", "content": secondResult]) }
        return rows
    }
    static func live(_ id: String) throws -> WatchMessage { try #require(WatchAsksWire.ask(ask(id))).message() }
    static func outcome(_ id: String, _ state: WatchAskOutcome.State, row: String? = nil) -> WatchAskOutcome {
        WatchAskOutcome(id: id, question: again, state: state, row: row, newest: 40, anchor: "row-40")
    }
    static func card(_ shown: WatchQuestionCards.Result, _ id: String) -> [WatchAskedItem]? {
        (shown.messages + shown.waiting).first { $0.id == id }?.asked
    }
}

@Suite("Watch questions: the same words asked twice") struct WatchQuestionTwiceTests {
    @Test func theFirstAnswerIsNeverDrawnOnTheSecondQuestionWhenBothRowsComeInOnePage() throws {
        // Answered here before the history had the row (no row known), then asked again and listed.
        for state in [WatchAskOutcome.State.answered("Yes"), .elsewhere, .gone, .unknown] {
            let shown = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows()), live: [try Twice.live("q-2")],
                                                   outcomes: [Twice.outcome("q-1", state)], storedWaits: true)
            #expect(Rule.cards(shown.messages + shown.waiting).count == 2, "\(state)")
            #expect(Twice.card(shown, "row-41-ask-0") == [WatchAskedItem(question: Twice.again, answer: "Yes")], "\(state)")
            #expect(shown.waiting.map(\.id) == ["row-43-ask-0"] && shown.waiting[0].askID == "q-2", "\(state)")
            #expect(shown.waiting[0].asked == [WatchAskedItem(question: Twice.again)], "\(state)")
        }
    }

    @Test func theOtherOrderTheFirstRowAloneTakesItsAnswerAndKeepsItWhenTheSecondArrives() throws {
        let first = Twice.outcome("q-1", .answered("Yes"))
        // The first question's row arrives before it has a stored result: one row fits, the answer is its own.
        var shown = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows(first: nil, again: false)), outcomes: [first])
        #expect(Twice.card(shown, "row-41-ask-0") == [WatchAskedItem(question: Twice.again, answer: "Yes")])
        // Then the second row, listed: two rows fit, nothing is guessed, the history tells the first.
        shown = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows()), live: [try Twice.live("q-2")], outcomes: [first], storedWaits: true)
        #expect(Twice.card(shown, "row-41-ask-0") == [WatchAskedItem(question: Twice.again, answer: "Yes")])
        #expect(shown.waiting[0].asked == [WatchAskedItem(question: Twice.again)] && shown.obsolete == ["q-1"])
    }

    @Test func theSecondAnswerIsShownOnTheSecondCard() throws {
        // The second was answered on its card, which stood on its stored row.
        let outcomes = [Twice.outcome("q-1", .answered("Yes")), Twice.outcome("q-2", .answered("No"), row: "row-43-ask-0")]
        let shown = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows()), outcomes: outcomes, storedWaits: true)
        #expect(Twice.card(shown, "row-41-ask-0") == [WatchAskedItem(question: Twice.again, answer: "Yes")])
        #expect(Twice.card(shown, "row-43-ask-0") == [WatchAskedItem(question: Twice.again, answer: "No")])
        #expect(Rule.cards(shown.messages + shown.waiting).count == 2 && shown.waiting.isEmpty && shown.obsolete == ["q-1"])
        // Answered elsewhere instead: its own line, never the first one's answer.
        let elsewhere = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows()),
                                                   outcomes: [outcomes[0], Twice.outcome("q-2", .elsewhere, row: "row-43-ask-0")], storedWaits: true)
        #expect(Twice.card(elsewhere, "row-43-ask-0") == [WatchAskedItem(question: Twice.again, status: WatchQuestionWords.answered)])
    }

    @Test func twoAnswersWithoutAKnownRowAreNotGuessedOntoEitherRow() throws {
        // Both were answered before any history was read: the words fit two rows, so neither answer is placed.
        let outcomes = [Twice.outcome("q-1", .answered("Yes")), Twice.outcome("q-2", .answered("No"))]
        let shown = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows()), outcomes: outcomes)
        #expect(Twice.card(shown, "row-41-ask-0") == [WatchAskedItem(question: Twice.again, answer: "Yes")])   // the history's own
        #expect(Twice.card(shown, "row-43-ask-0") == [WatchAskedItem(question: Twice.again)])
        #expect(Set(shown.obsolete) == ["q-1", "q-2"] && Rule.cards(shown.messages + shown.waiting).count == 2)
        // The stored result then tells the second.
        let told = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows(second: Twice.result("No"))))
        #expect(Twice.card(told, "row-43-ask-0") == [WatchAskedItem(question: Twice.again, answer: "No")])
    }

    @Test func aRowListedAgainUnderAnotherIdIsNotTheOldAnswers() throws {
        // One row fits the words, and it is listed as waiting under another id: it is that request's.
        let shown = WatchQuestionCards.project(stored: WatchWire.messages(Twice.rows(first: nil, again: false)), live: [try Twice.live("q-new")],
                                               outcomes: [Twice.outcome("q-old", .gone)], storedWaits: true)
        #expect(shown.waiting.map(\.id) == ["row-41-ask-0"] && shown.waiting[0].askID == "q-new")
        #expect(shown.waiting[0].asked == [WatchAskedItem(question: Twice.again)] && shown.obsolete == ["q-old"])
    }
}

@Suite("Watch questions: one card whatever else the row holds") struct WatchQuestionRowShapeTests {
    @Test func aRowWithAQuestionAndAnotherCardCallIsOneQuestionCard() throws {
        // As the wire gives it: the row's words, its question, then the row's card message.
        var rows = Rule.rows()
        let other: [String: Any] = ["id": "call-2", "type": "function", "function": ["name": "ask_to_act", "arguments": "{}"]]
        rows[1]["tool_calls"] = [Rule.call("call-1", Rule.one), other]
        let stored = WatchWire.messages(rows)
        #expect(stored.map(\.id) == ["row-3", "row-4", "row-4-ask-0", "row-4-cards"])
        let listed = WatchQuestionCards.project(stored: stored, live: [try Rule.live()], storedWaits: true)
        #expect(Rule.cards(listed.messages + listed.waiting).count == 1 && listed.waiting.map(\.id) == ["row-4-ask-0"])
        #expect(listed.waiting[0].askID == "q-one" && listed.messages.map(\.id) == ["row-3", "row-4", "row-4-cards"])
        // Not listed (yet): the same one card.
        let alone = WatchQuestionCards.project(stored: stored, storedWaits: true)
        #expect(alone.waiting.map(\.id) == ["row-4-ask-0"] && Rule.cards(alone.messages + alone.waiting).count == 1)
        // A later row ends it: the question of an older row is not open.
        #expect(WatchQuestionCards.openRow(stored + [WatchMessage(id: "row-7", isUser: false, text: "Done.")]) == nil)
    }

    @Test func aQuestionShownWithSomethingHiddenIsOneCardAndStaysHidden() throws {
        let raw = "Use sk-demo-0123456789abcdef for the weather feed?", masked = "Use sk-dem...cdef for the weather feed?"
        let stored = WatchWire.messages(Rule.rows(["questions": [["question": raw, "choices": ["Yes", "No"]]]]))
        var row = Rule.plain; row["question"] = masked; row["choices"] = ["Yes", "No"]
        var shown = WatchQuestionCards.project(stored: stored, live: [try Rule.live(row)], storedWaits: true)
        #expect(Rule.cards(shown.messages + shown.waiting).count == 1 && shown.waiting.map(\.id) == ["row-4-ask-0"])
        #expect(shown.waiting[0].asked == [WatchAskedItem(question: masked)])
        // Answered: the same card, in its place, and no second one beside it.
        let outcome = WatchAskOutcome(id: "q-one", question: masked, state: .answered("Yes"), row: "row-4-ask-0", newest: 4, anchor: "row-4")
        shown = WatchQuestionCards.project(stored: stored, outcomes: [outcome], storedWaits: true)
        #expect(Rule.cards(shown.messages + shown.waiting).map(\.id) == ["row-4-ask-0"])
        #expect(shown.messages.last?.asked == [WatchAskedItem(question: masked, answer: "Yes")])
        // Noted before the history had the row: the words still find it.
        var early = outcome; early.row = nil; early.newest = 3
        shown = WatchQuestionCards.project(stored: stored, outcomes: [early], storedWaits: true)
        #expect(Rule.cards(shown.messages + shown.waiting).map(\.id) == ["row-4-ask-0"])
    }

    @Test func onlyHermesOwnMarksLetWordsDiffer() {
        #expect(WatchQuestionCards.fits(stored: "Is hunter2-demo the right one?", shown: "Is *** the right one?"))
        #expect(WatchQuestionCards.fits(stored: "Send it with ghp_demo0123456789 today?", shown: "Send it with «redacted:github» today?"))
        #expect(WatchQuestionCards.fits(stored: " Which trail should I plan? ", shown: "Which trail should I plan?"))
        #expect(!WatchQuestionCards.fits(stored: "Which trail should I plan?", shown: "Which days could you walk?"))
        #expect(!WatchQuestionCards.fits(stored: "Anything at all", shown: "***"))
        #expect(!WatchQuestionCards.fits(stored: "Is it the other one entirely?", shown: "Is *** the right one?"))
    }

    @Test func aStoredQuestionThatCannotBeReadNamesNoDevice() {
        // The call's arguments are not what a question looks like: no stub, and no word about another device.
        var rows = Rule.rows()
        let unreadable: [String: Any] = ["id": "call-1", "type": "function", "function": ["name": "clarify", "arguments": "{not json"]]
        rows[1]["tool_calls"] = [unreadable]
        let stored = WatchWire.messages(rows)
        #expect(stored.map(\.id) == ["row-3", "row-4"])
        #expect(!stored.contains { $0.text.localizedCaseInsensitiveContains("iphone") || !$0.cards.isEmpty })
        #expect(WatchCards.cards(forCall: ["id": "call-1", "function": ["name": "clarify", "arguments": "[]"]]).isEmpty)
    }
}

@Suite("Watch questions: one card in the chat") struct WatchQuestionOneCardTests {
    @Test func historyFirstThenTheListIsOneCardInOnePlace() throws {
        // The history came first: the stored question is the card, with the question's own words.
        var shown = WatchQuestionCards.project(stored: Rule.stored(), storedWaits: true)
        #expect(shown.messages.map(\.id) == ["row-3", "row-4"] && shown.waiting.map(\.id) == ["row-4-ask-0"])
        #expect(shown.waiting[0].text == Rule.trail && WatchQuestionFace(shown.waiting[0]).lines.map(\.question) == [Rule.trail])
        // The gateway lists it: the same card (same identity), now with the answers.
        shown = WatchQuestionCards.project(stored: Rule.stored(), live: [try Rule.live()], storedWaits: true)
        #expect(shown.messages.map(\.id) == ["row-3", "row-4"] && shown.waiting.map(\.id) == ["row-4-ask-0"])
        #expect(shown.waiting[0].askID == "q-one" && shown.waiting[0].question?.options == ["Loop", "Ridge"])
    }

    @Test func theListFirstThenHistoryIsOneCard() throws {
        // The list came first: nothing of the chat is read yet.
        var shown = WatchQuestionCards.project(stored: [], live: [try Rule.live()])
        #expect(shown.messages.isEmpty && shown.waiting.count == 1 && shown.waiting[0].text == Rule.trail)
        // The history arrives with the same question's stored call: still one card, and no words-only copy of it.
        shown = WatchQuestionCards.project(stored: Rule.stored(), live: [try Rule.live()])
        #expect(Rule.cards(shown.messages + shown.waiting).count == 1)
        #expect(!(shown.messages + shown.waiting).contains { $0.askID == nil && $0.text.contains(Rule.trail) })
    }

    @Test func afterARelaunchTheKeptQuestionAndTheListedOneAreOneCard() throws {
        // What the disk keeps of a waiting question: its words, never that it waits.
        let kept = try JSONDecoder().decode([WatchMessage].self, from: JSONEncoder().encode(Rule.stored()))
        #expect(kept.last?.asking == nil && kept.last?.askID == nil && kept.last?.asked?.map(\.question) == [Rule.trail])
        // Before anything is read again it is a card with the question's words that cannot be tapped.
        var shown = WatchQuestionCards.project(stored: kept)
        #expect(shown.waiting.isEmpty && Rule.cards(shown.messages).count == 1)
        #expect(!WatchQuestionFace(try #require(shown.messages.last)).opens)
        // The list answers before the history: one card, not the kept one and the listed one.
        shown = WatchQuestionCards.project(stored: kept, live: [try Rule.live()])
        #expect(Rule.cards(shown.messages + shown.waiting).map(\.id) == ["row-4-ask-0"] && shown.waiting[0].askID == "q-one")
    }

    @Test func aQuestionWithoutAnswersIsStillItsOwnWordsAndNoStub() throws {
        let card = try #require(WatchQuestionCards.project(stored: Rule.stored(), storedWaits: true).waiting.first)
        #expect(card.cards.isEmpty && !card.id.hasPrefix("attention-") && card.askNote == WatchQuestionWords.cantAnswer)
        #expect(WatchQuestionFace.words(card) == Rule.trail && WatchQuestionFace.note(card) == WatchQuestionWords.cantAnswer)
        // A turn that is known to be over leaves the question as a card that cannot be tapped, never a waiting one.
        let over = WatchQuestionCards.project(stored: Rule.stored(), storedWaits: false)
        #expect(over.waiting.isEmpty && over.messages.last?.asked?.map(\.question) == [Rule.trail] && over.messages.last?.askID == nil)
    }
}

@Suite("Watch questions: the answered card") struct WatchQuestionAnsweredCardTests {
    @Test func anAnswerGivenHereIsOnTheSameCardAtOnceAndHistoryReplacesItInPlace() throws {
        // Answered from the watch, confirmed by the gateway, history not read again yet.
        var shown = WatchQuestionCards.project(stored: Rule.stored(), outcomes: [Rule.outcome(.answered("Ridge"))])
        #expect(shown.waiting.isEmpty && shown.messages.map(\.id) == ["row-3", "row-4", "row-4-ask-0"])
        let card = try #require(shown.messages.last)
        #expect(card.asked == [WatchAskedItem(question: Rule.trail, answer: "Ridge")] && card.askID == nil && card.question == nil)
        #expect(!WatchQuestionFace(card).opens)
        // The history brings the stored answer: the same id at the same place, once; the note is no longer needed.
        shown = WatchQuestionCards.project(stored: Rule.stored(result: Rule.ridge), outcomes: [Rule.outcome(.answered("Ridge"))])
        #expect(shown.messages.map(\.id) == ["row-3", "row-4", "row-4-ask-0", "row-6"] && shown.obsolete == ["q-one"])
        #expect(shown.messages[2].asked == [WatchAskedItem(question: Rule.trail, answer: "Ridge")])
        #expect(Rule.cards(shown.messages).count == 1)
    }

    @Test func anAnswerGivenBeforeTheHistoryWasReadStaysWhereTheCardStood() throws {
        // The card was shown from the list alone; nothing stored was known.
        let before = [WatchMessage(id: "row-3", isUser: true, text: "Plan the weekend walk")]
        let outcome = WatchAskOutcome(id: "q-one", question: Rule.trail, state: .answered("Ridge"), row: nil, newest: 3, anchor: "row-3")
        var shown = WatchQuestionCards.project(stored: before, outcomes: [outcome])
        #expect(shown.messages.map(\.id) == ["row-3", "ask-q-one"] && shown.messages[1].asked?.first?.answer == "Ridge")
        // The history arrives without the result yet: the stored question takes the answer; one card.
        shown = WatchQuestionCards.project(stored: Rule.stored(), outcomes: [outcome])
        #expect(shown.messages.map(\.id) == ["row-3", "row-4", "row-4-ask-0"] && shown.messages[2].asked?.first?.answer == "Ridge")
        // And with the result: the history's own answer, the note dropped.
        shown = WatchQuestionCards.project(stored: Rule.stored(result: Rule.ridge), outcomes: [outcome])
        #expect(Rule.cards(shown.messages).count == 1 && shown.obsolete == ["q-one"])
        // An older answered question with the same words is never taken for it.
        let old = WatchAskOutcome(id: "q-two", question: Rule.trail, state: .answered("Loop"), row: nil, newest: 6, anchor: "row-6")
        shown = WatchQuestionCards.project(stored: Rule.stored(result: Rule.ridge), outcomes: [old])
        #expect(shown.messages[2].asked?.first?.answer == "Ridge" && shown.messages.last?.asked?.first?.answer == "Loop")
    }

    @Test func nothingIsShownAsChosenBeforeTheGatewayConfirmsIt() throws {
        let live = try Rule.live()
        // While sending, the card says so; it shows no answer.
        var shown = WatchQuestionCards.project(stored: Rule.stored(), live: [live], outcomes: [Rule.outcome(.sending)])
        #expect(shown.waiting[0].asked == [WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.sending)])
        #expect(!WatchQuestionFace(shown.waiting[0]).opens)   // nothing to choose while it is on its way
        // Unknown outcome: one plain sentence, no answer.
        shown = WatchQuestionCards.project(stored: Rule.stored(), live: [live], outcomes: [Rule.outcome(.unknown)])
        #expect(shown.waiting[0].asked == [WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.unknown)])
        #expect(!WatchQuestionFace(shown.waiting[0]).opens)   // nothing to choose until the next reading settles it
        shown = WatchQuestionCards.project(stored: Rule.stored(), outcomes: [Rule.outcome(.unknown)])
        #expect(shown.messages.last?.asked == [WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.unknown)])
        #expect(!WatchQuestionWords.unknown.contains("\n") && WatchQuestionWords.unknown.count < 60)
    }

    @Test func settledElsewhereSaysAnsweredUntilTheHistoryBringsTheWords() throws {
        var shown = WatchQuestionCards.project(stored: Rule.stored(), outcomes: [Rule.outcome(.elsewhere)])
        #expect(shown.waiting.isEmpty && shown.messages.last?.asked == [WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.answered)])
        #expect(shown.messages.last?.id == "row-4-ask-0")
        shown = WatchQuestionCards.project(stored: Rule.stored(result: Rule.ridge), outcomes: [Rule.outcome(.elsewhere)])
        #expect(shown.messages[2].asked == [WatchAskedItem(question: Rule.trail, answer: "Ridge")] && shown.obsolete == ["q-one"])
    }

    @Test func aCardOfSeveralQuestionsShowsEachWithItsAnswer() throws {
        let first = Rule.outcome(.answered("Ridge"), id: Rule.request + ":q0")
        let second = try Rule.live(Rule.step(2, Rule.days, ["Friday", "Saturday"], several: true))
        // With the stored call: the first answered, the second waiting with its answers, the third still to come.
        var shown = WatchQuestionCards.project(stored: Rule.stored(Rule.three), live: [second], outcomes: [first])
        #expect(shown.waiting.count == 1 && shown.waiting[0].id == "row-4-ask-0" && shown.waiting[0].askID == Rule.request + ":q1")
        #expect(shown.waiting[0].asked == [WatchAskedItem(question: Rule.trail, answer: "Ridge"), WatchAskedItem(question: Rule.days),
                                           WatchAskedItem(question: Rule.bring)])
        // Without it (the list alone): the answers given to the same card stay on it.
        shown = WatchQuestionCards.project(stored: [], live: [second], outcomes: [WatchAskOutcome(id: Rule.request + ":q0", question: Rule.trail, state: .answered("Ridge"))])
        #expect(shown.waiting[0].asked == [WatchAskedItem(question: Rule.trail, answer: "Ridge"), WatchAskedItem(question: Rule.days)])
        #expect(shown.messages.isEmpty)
        // All three answered here, history not read again: one settled card with the three answers.
        let all = [first, Rule.outcome(.answered("Friday, Saturday"), id: Rule.request + ":q1", question: Rule.days),
                   Rule.outcome(.answered("Water and a map"), id: Rule.request + ":q2", question: Rule.bring)]
        shown = WatchQuestionCards.project(stored: Rule.stored(Rule.three), outcomes: all)
        #expect(shown.waiting.isEmpty && Rule.cards(shown.messages).count == 1)
        #expect(shown.messages.last?.asked?.map(\.answer) == ["Ridge", "Friday, Saturday", "Water and a map"])
        // The stored result lists each question with its answer.
        let result = #"{"responses": [{"status": "answered", "user_response": "Ridge"}, {"status": "answered", "user_response": ["Friday", "Saturday"]}, {"status": "answered", "user_response": "Water and a map"}]}"#
        #expect(Rule.stored(Rule.three, result: result)[2].asked?.map(\.answer) == ["Ridge", "Friday, Saturday", "Water and a map"])
    }

    @Test func skippedTimedOutAndCancelledAreOnePlainWordAndNoAnswer() throws {
        func item(_ result: String) throws -> WatchAskedItem { try #require(Rule.stored(result: result)[2].asked?.first) }
        #expect(try item(#"{"responses": [{"status": "skipped", "user_response": ""}], "outcome": "submitted"}"#)
                == WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.skipped))
        #expect(try item(#"{"responses": [{"status": "unanswered", "user_response": ""}], "outcome": "timed_out"}"#)
                == WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.timedOut))
        #expect(try item(#"{"responses": [{"status": "unanswered", "user_response": ""}], "outcome": "cancelled"}"#)
                == WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.cancelled))
        #expect(try item(#"{"responses": [{"status": "unanswered", "user_response": ""}], "outcome": "undelivered"}"#)
                == WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.notAnswered))
        // A result the watch cannot read ends the waiting and invents nothing.
        let odd = try #require(Rule.stored(result: "The question timed out.")[2].asked?.first)
        #expect(odd.answer == nil && Rule.stored(result: "The question timed out.")[2].asking == nil)
    }

    @Test func aCodeOrPasswordIsNeverShownHoweverItWasAnswered() throws {
        let code = "What is the gate code?"
        let arguments: [String: Any] = ["questions": [["question": code]]]
        let stored = Rule.stored(arguments, result: #"{"responses": [{"status": "answered", "user_response": "2468"}]}"#)
        #expect(stored[2].asked == [WatchAskedItem(question: code, status: WatchQuestionWords.answered)])
        #expect(!String(decoding: try JSONEncoder().encode(stored), as: UTF8.self).contains("2468"))
        let here = WatchQuestionCards.project(stored: Rule.stored(arguments), outcomes: [Rule.outcome(.answered("2468"), question: code)])
        #expect(here.messages.last?.asked == [WatchAskedItem(question: code, status: WatchQuestionWords.answered)])
        #expect(!WatchQuestionFace(try #require(here.messages.last)).everyWord.contains { $0.contains("2468") })
    }
}

@Suite("Watch questions: no word names another device") struct WatchQuestionWordsTests {
    private func clean(_ words: [String], _ what: String) {
        for text in words {
            let lower = text.lowercased()
            #expect(!lower.contains("iphone") && !lower.contains("phone") && !lower.contains("handoff"), "\(what): \(text)")
        }
    }

    @Test func everyStateOfAQuestionIsFreeOfTheWordIPhone() throws {
        var states: [(String, WatchMessage)] = []
        func add(_ name: String, _ message: WatchMessage?) throws { states.append((name, try #require(message, "\(name)"))) }
        // Waiting, as the gateway lists it: one choice, open, several, one of a card of several.
        try add("choice", Rule.live())
        try add("open", Rule.live(["id": "q-open", "kind": "question", "question": "What should the note say?", "choices": [String](), "allows_text": true]))
        try add("several", Rule.live(Rule.step(2, Rule.days, ["Friday", "Saturday"], several: true)))
        // Kinds the watch cannot take an answer for: too long, unknown, versioned, unreadable.
        try add("too long", Rule.live(["id": "q-long", "kind": "question", "question": String(repeating: "a", count: WatchAsk.questionMax),
                                       "choices": ["Loop"], "allows_text": true]))
        try add("no way to answer", Rule.live(["id": "q-none", "kind": "question", "question": Rule.trail, "choices": [String](), "allows_text": false]))
        try add("unknown kind", Rule.live(["id": "q-odd", "kind": "poll", "question": Rule.trail]))
        var versioned = try #require(WatchAsksWire.ask(Rule.plain)); versioned.generation = 2
        try add("versioned", versioned.message())
        if case .asks(let rows, _) = WatchAsksWire.listing(status: 200, body: Data(#"{"ok": true, "asks": [17]}"#.utf8)) {
            try add("unreadable", rows.first?.message())
        } else { Issue.record("the unreadable row was not listed") }
        // The stored question before it is listed, and each way it can end.
        try add("stored", WatchQuestionCards.project(stored: Rule.stored(), storedWaits: true).waiting.first)
        for state in [WatchAskOutcome.State.sending, .unknown, .elsewhere, .answered("Ridge")] {
            try add("outcome \(state)", WatchQuestionCards.project(stored: Rule.stored(), outcomes: [Rule.outcome(state)]).messages.last)
            try add("live outcome \(state)", WatchQuestionCards.project(stored: [], live: [try Rule.live()], outcomes: [Rule.outcome(state)]).waiting.first)
        }
        for result in [Rule.ridge, #"{"responses": [{"status": "skipped"}]}"#, #"{"responses": [{"status": "unanswered"}], "outcome": "timed_out"}"#,
                       #"{"responses": [{"status": "unanswered"}], "outcome": "cancelled"}"#, "not a result"] {
            try add("stored result", Rule.stored(result: result)[2])
        }
        #expect(states.count == 22)
        for (name, message) in states {
            #expect(!message.approval, "\(name)")
            let face = WatchQuestionFace(message)
            clean(face.everyWord, name + " card")
            clean([WatchQuestionFace.words(message), WatchQuestionFace.note(message), message.askNote].compactMap { $0 }, name + " screen")
            #expect(!face.lines.isEmpty && face.lines.allSatisfy { !$0.question.isEmpty }, "\(name)")
        }
        // The kinds that cannot be answered say so in one short sentence.
        for name in ["too long", "no way to answer", "unknown kind", "versioned", "unreadable", "stored"] {
            let message = try #require(states.first { $0.0 == name }?.1)
            let note = WatchQuestionFace.note(message)
            #expect(note.count < 60 && !note.contains("\n"), "\(name): \(note)")
            #expect(WatchQuestionFace(message).opens, "\(name)")
        }
        // Every fixed word of the answers screen, its results and the bot row's label.
        clean(WatchQuestionWords.all, "fixed words")
        clean([WatchAskLimit.tooLong, .unknown, .versioned, .edit].map(\.questionSentence), "limits")
        #expect(WatchQuestionWords.all.count == 22)
    }

    @Test func aBotRowWithSomethingWaitingNamesNoDevice() {
        // The closed chat's row: its dot and what VoiceOver says of the row, whether the gateway lists the question
        // or the watch knows only that something waits.
        var bot = WatchBot(id: "otto", name: "Otto", unread: 0, attention: true, activity: 0, pendingApprovals: 1)
        #expect(bot.spokenLabel == "Otto, 1 waiting for you")
        clean([bot.spokenLabel, WatchQuestionWords.waiting], "a listed question")
        bot.pendingApprovals = 0
        #expect(bot.spokenLabel == "Otto, \(WatchQuestionWords.waiting)")
        clean([bot.spokenLabel], "something waits")
    }

    @Test func aStoredQuestionIsNeverACardStubHoweverItsRowIsMarked() throws {
        // The call carries a display mark: still the question's own words, and no "Card" beside them.
        var call = Rule.call("call-1", Rule.one)
        call["display_kind"] = "question"
        let row: [String: Any] = ["id": 4, "role": "assistant", "content": "One thing first.", "tool_calls": [call]]
        #expect(WatchCards.cards(inRow: row).isEmpty)
        let shown = WatchWire.messages([row])
        #expect(shown.allSatisfy { $0.cards.isEmpty } && shown.last?.asked == [WatchAskedItem(question: Rule.trail)])
        clean(shown.map(\.text), "a marked stored question")
    }

    @Test func approvalsKeepTheirWords() throws {
        // This commit changes questions only.
        let approval = try #require(WatchAsksWire.ask(["id": "a-one", "kind": "approval", "command": "write notes.md", "description": "Edit the notes",
                                                       "choices": ["once", "deny"], "edit": true, "whole_command": true]))
        #expect(approval.message().askNote == WatchAskLimit.edit.sentence && approval.message().asked == nil)
    }
}

/// A made-up gateway: one chat, its stored rows, its listed questions; an answer can be held back or lost.
nonisolated private final class RuleGateway: @unchecked Sendable {
    enum Post { case answer, hold, lose, refuse, gone, already, draining }
    private let lock = NSLock()
    private var asks: [[String: Any]]
    private var history: [[String: Any]]
    private var post = Post.answer
    private var own = "demo-session"
    private var working = true
    private var log: [URLRequest] = []

    init(asks: [[String: Any]], history: [[String: Any]]) { self.asks = asks; self.history = history }
    func set(working: Bool) { lock.withLock { self.working = working } }
    func set(asks: [[String: Any]]) { lock.withLock { self.asks = asks } }
    func set(history: [[String: Any]]) { lock.withLock { self.history = history } }
    func set(post: Post) { lock.withLock { self.post = post } }
    func set(own: String) { lock.withLock { self.own = own } }
    var posts: Int { lock.withLock { log.filter { $0.httpMethod == "POST" }.count } }
    var asked: [String] { lock.withLock { log.filter { $0.url?.path == WatchAsksWire.path }.compactMap { $0.url?.query } } }

    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            func json(_ object: [String: Any], _ status: Int = 200) -> (Data, Int) {
                ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), status)
            }
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST" {
                self.lock.withLock { self.log.append(request) }
                while self.lock.withLock({ self.post == .hold }) { try await Task.sleep(for: .milliseconds(5)) }
                if self.lock.withLock({ self.post == .lose }) { throw URLError(.networkConnectionLost) }
                if self.lock.withLock({ self.post == .refuse }) { return json(["ok": false, "error": "invalid_params"], 400) }
                if self.lock.withLock({ self.post == .gone }) { return json(["ok": false, "error": "ask_gone"], 410) }
                if self.lock.withLock({ self.post == .already }) { return json(["ok": false, "error": "already_answered"], 409) }
                if self.lock.withLock({ self.post == .draining }) { return json(["ok": false, "error": "runtime_draining"], 409) }
                let id = String(path.dropFirst((WatchAsksWire.path + "/").count))
                return self.lock.withLock {
                    guard let index = self.asks.firstIndex(where: { $0["id"] as? String == id }) else { return json(["ok": false, "error": "ask_gone"], 410) }
                    self.asks.remove(at: index)
                    return json(["ok": true, "status": "resolved", "id": id, "kind": "question"])
                }
            }
            return self.lock.withLock {
                self.log.append(request)
                switch path {
                case WatchEventsWire.capabilitiesPath:
                    return json(["ok": true, "authority": true, "features": ["questions": true, "approvals": true]])
                case WatchAsksWire.path: return json(["ok": true, "session_id": self.own, "working": self.working, "asks": self.asks])
                case "/api/auth/me": return json(["user": "demo"])
                default:
                    return json(["messages": self.history, "session_id": "demo-session",
                                 "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": self.history.count]])
                }
            }
        }
    }
}

@Suite("Watch questions: from the list to the answered card") @MainActor struct WatchQuestionLiveTests {
    private func source(_ gateway: RuleGateway, session: String = "demo-session", attention: Bool = false) -> LiveWatchConversationSource {
        var bot = WatchRosterBot(profile: "otto", name: "Otto", session: session)
        if attention { bot.attention = true; bot.attentionSession = session; bot.attentionObservedAt = Date().timeIntervalSince1970 }
        var account = WatchAccount(id: "account-a", label: "Demo", url: "https://example.com", bearer: "demo-token", bots: [bot])
        account.reviewBinding = "00000000-0000-0000-0000-000000000001"
        let source = LiveWatchConversationSource(account: account, relay: RuleRelay(), fetch: gateway.fetch)
        source.asksIdle = .seconds(300); source.askInterval = .seconds(300); source.idleRefresh = .seconds(300)
        source.asksRefusalRetry = .seconds(300)
        source.isActive = { true }; source.haptic = { _ in }
        source.open("otto")
        return source
    }

    /// Polls what the chat shows until `done`, and checks on every reading that the question has exactly one card
    /// and that no stub stands beside it.
    private func wait(_ source: LiveWatchConversationSource, _ what: String, cards: ClosedRange<Int> = 1...1,
                      until done: @MainActor ([WatchMessage]) -> Bool) async throws -> [WatchMessage] {
        for _ in 0..<400 {
            let shown = source.messages(in: "otto")
            let count = Rule.cards(shown).count
            if !shown.isEmpty { #expect(cards.contains(count), "\(what): \(count) cards in \(shown.map(\.id))") }
            #expect(!shown.contains { $0.id.hasPrefix("attention-") }, "\(what): a stub beside the question")
            #expect(shown.allSatisfy { $0.cards.isEmpty }, "\(what): a card stub")
            if done(shown) { return shown }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("never reached: \(what)")
        throw NSError(domain: "watch-question-rule", code: 1)
    }

    private func grant(_ source: LiveWatchConversationSource, _ shown: [WatchMessage]) throws -> WatchNativeAskGrant {
        let card = try #require(shown.last { $0.askID == "q-one" })
        return try #require(source.nativeAskGrant(for: card, in: "otto"))
    }

    private func answered(_ shown: [WatchMessage], _ answer: String? = "Ridge", status: String? = nil) -> Bool {
        shown.contains { $0.askID == nil && $0.asked == [WatchAskedItem(question: Rule.trail, answer: answer, status: status)] }
    }

    @Test func oneCardWhileHistoryAndTheListArriveAndAnAnswerShowsAtOnce() async throws {
        // The phone says something waits in this chat: that hint never stands beside the question's own card.
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway, attention: true)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        #expect(shown.last?.askID == "q-one" && shown.last?.text == Rule.trail && shown.last?.id == "row-4-ask-0")
        let grant = try grant(source, shown)
        #expect(await source.answerNativeAsk(grant, reply: .option("Ridge")) == .answered)
        // At once, before any other reading: the same card, the chosen answer, no longer something to tap.
        shown = source.messages(in: "otto")
        #expect(answered(shown) && Rule.cards(shown).map(\.id) == ["row-4-ask-0"] && gateway.posts == 1)
        #expect(!shown.contains { $0.askID != nil })
        // The history brings the stored answer and the bot's next words: the card stays where it is, once.
        gateway.set(history: Rule.rows(result: Rule.ridge))
        source.resumed()
        shown = try await wait(source, "the stored answer") { $0.contains { $0.id == "row-6" } }
        #expect(shown.map(\.id) == ["row-3", "row-4", "row-4-ask-0", "row-6"] && answered(shown))
    }

    @Test func whileSendingTheCardSaysSoAndAnUnknownOutcomeIsSettledByTheNextReading() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        let grant = try grant(source, shown)
        gateway.set(post: .hold)
        let sending = Task { await source.answerNativeAsk(grant, reply: .option("Ridge")) }
        shown = try await wait(source, "sending") { $0.contains { $0.asked?.first?.status == WatchQuestionWords.sending } }
        #expect(shown.last?.asked == [WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.sending)])
        // The connection drops with the answer on its way: nothing is shown as chosen.
        gateway.set(post: .lose)
        #expect(await sending.value == .unavailable)
        shown = source.messages(in: "otto")
        #expect(Rule.cards(shown).count == 1 && shown.last?.asked == [WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.unknown)])
        #expect(source.nativeAnswerUnknown(grant))
        // The next reading no longer lists it. Whether it arrived is not known: nothing says "Answered".
        gateway.set(asks: []); gateway.set(post: .answer)
        await source.refreshAsks("otto")
        shown = try await wait(source, "settled") { answered($0, nil, status: "No longer waiting") }
        gateway.set(history: Rule.rows(result: Rule.ridge))
        source.resumed()
        shown = try await wait(source, "the words") { answered($0) }
        #expect(shown.map(\.id) == ["row-3", "row-4", "row-4-ask-0", "row-6"])
        // Never sent twice, whatever is tried with the old permission.
        #expect(await source.answerNativeAsk(grant, reply: .option("Ridge")) != .answered)
        #expect(gateway.posts == 1)
    }

    @Test func anUnknownOutcomeThatDidNotArriveLeavesTheQuestionWaiting() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        let grant = try grant(source, shown)
        gateway.set(post: .lose)
        #expect(await source.answerNativeAsk(grant, reply: .option("Ridge")) == .unavailable)
        // The next reading still lists it: the card waits again, with no word about an answer.
        await source.refreshAsks("otto")
        shown = try await wait(source, "waiting again") { $0.last?.askID == "q-one" && $0.last?.asked == [WatchAskedItem(question: Rule.trail)] }
        #expect(gateway.posts == 1)
    }

    @Test func anAnswerLostAfterTheListDroppedTheQuestionStillSettles() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        let grant = try grant(source, shown)
        gateway.set(post: .hold)
        let sending = Task { await source.answerNativeAsk(grant, reply: .option("Ridge")) }
        shown = try await wait(source, "sending") { $0.contains { $0.asked?.first?.status == WatchQuestionWords.sending } }
        // The list drops the question while the answer is still on its way: the card keeps saying so, once.
        gateway.set(asks: [])
        await source.refreshAsks("otto")
        shown = source.messages(in: "otto")
        #expect(Rule.cards(shown).map(\.id) == ["row-4-ask-0"] && shown.last?.asked?.first?.status == WatchQuestionWords.sending)
        // Then the connection drops. Nothing is shown as chosen; the next reading says it no longer waits.
        gateway.set(post: .lose)
        #expect(await sending.value == .unavailable)
        #expect(source.messages(in: "otto").last?.asked == [WatchAskedItem(question: Rule.trail, status: WatchQuestionWords.unknown)])
        await source.refreshAsks("otto")
        shown = try await wait(source, "settled") { answered($0, nil, status: "No longer waiting") }
        #expect(Rule.cards(shown).map(\.id) == ["row-4-ask-0"] && gateway.posts == 1)
    }

    // "Answered" is said only for a stored result, this watch's own confirmed answer, or the gateway's 409
    // `already_answered`. A question that is merely no longer listed says "No longer waiting" until the history tells.

    @Test func aQuestionThatTimedOutSaysNoLongerWaitingThenTimedOut() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        // Nobody answered; Hermes's wait ended and the turn goes on: the list no longer has the question.
        gateway.set(asks: [])
        await source.refreshAsks("otto")
        shown = source.messages(in: "otto")
        #expect(answered(shown, nil, status: "No longer waiting") && Rule.cards(shown).map(\.id) == ["row-4-ask-0"])
        #expect(!shown.contains { $0.asked?.contains { $0.status == "Answered" } == true })
        gateway.set(history: Rule.rows(result: #"{"responses": [{"question": "Which trail should I plan?", "status": "unanswered", "user_response": null}], "outcome": "timed_out"}"#))
        source.resumed()
        shown = try await wait(source, "the stored end") { answered($0, nil, status: WatchQuestionWords.timedOut) }
        #expect(shown.map(\.id) == ["row-3", "row-4", "row-4-ask-0", "row-6"])
    }

    @Test func aStoppedTurnWithNoStoredResultNeverSaysAnswered() async throws {
        // The turn was stopped or the gateway restarted: no turn runs, nothing is listed, no result is ever stored.
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        _ = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        gateway.set(asks: []); gateway.set(working: false)
        for _ in 0..<3 {
            await source.refreshAsks("otto")
            let shown = source.messages(in: "otto")
            #expect(answered(shown, nil, status: "No longer waiting") && Rule.cards(shown).count == 1)
        }
    }

    @Test func aGoneQuestionSaysNoLongerWaitingAndAnAlreadyAnsweredOneSaysAnswered() async throws {
        for (post, word) in [(RuleGateway.Post.gone, "No longer waiting"), (.already, "Answered")] {
            let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
            defer { source.close("otto") }
            let shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
            let grant = try grant(source, shown)
            gateway.set(post: post)
            #expect(await source.answerNativeAsk(grant, reply: .option("Ridge")) == .settledElsewhere)
            #expect(source.messages(in: "otto").contains { $0.asked == [WatchAskedItem(question: Rule.trail, status: word)] }, "\(post)")
            #expect(!source.messages(in: "otto").contains { $0.asked?.contains { $0.answer != nil } == true })
        }
    }

    @Test func aRefusalReadAsUnknownThenAnEmptyListNeverSaysAnswered() async throws {
        // The gateway is draining for a restart: 409 `runtime_draining` is no clear word about this answer.
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        gateway.set(post: .draining)
        #expect(await source.answerNativeAsk(try grant(source, shown), reply: .option("Ridge")) == .unavailable)
        gateway.set(asks: []); gateway.set(working: false)
        await source.refreshAsks("otto")
        shown = source.messages(in: "otto")
        #expect(answered(shown, nil, status: "No longer waiting") && Rule.cards(shown).count == 1)
    }

    @Test func oneReadingThatOmitsAQuestionIsNotFinal() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        gateway.set(asks: [])
        await source.refreshAsks("otto")
        #expect(answered(source.messages(in: "otto"), nil, status: "No longer waiting"))
        // The same id is listed again: it waits again, on the same card, and takes an answer.
        gateway.set(asks: [Rule.plain])
        await source.refreshAsks("otto")
        shown = source.messages(in: "otto")
        #expect(Rule.cards(shown).map(\.id) == ["row-4-ask-0"] && shown.last?.askID == "q-one")
        #expect(shown.last?.asked == [WatchAskedItem(question: Rule.trail)])
        #expect(await source.answerNativeAsk(try grant(source, shown), reply: .option("Ridge")) == .answered)
        #expect(answered(source.messages(in: "otto")) && gateway.posts == 1)
        // Its own confirmed answer stays, even if a late reading lists the question once more.
        gateway.set(asks: [Rule.plain])
        await source.refreshAsks("otto")
        #expect(source.messages(in: "otto").last { $0.askID == "q-one" }.flatMap { source.nativeAskGrant(for: $0, in: "otto") } == nil)
    }

    // Finding 5: an answer that was lost can be given again on the same card, without leaving the chat.
    @Test func aLostAnswerCanBeGivenAgainOnTheSameCardWhileTheQuestionIsStillListed() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        gateway.set(post: .lose)
        #expect(await source.answerNativeAsk(try grant(source, shown), reply: .option("Ridge")) == .unavailable)
        // Nothing is sent again by itself, and until a reading says more the card takes no answer.
        let unsure = try #require(source.messages(in: "otto").last { $0.askID == "q-one" })
        #expect(source.nativeAskGrant(for: unsure, in: "otto") == nil && gateway.posts == 1)
        // A reading that left after the loss still lists it: it did not arrive. The same card waits and takes an answer.
        gateway.set(post: .answer)
        await source.refreshAsks("otto")
        shown = source.messages(in: "otto")
        #expect(Rule.cards(shown).map(\.id) == ["row-4-ask-0"] && shown.last?.asked == [WatchAskedItem(question: Rule.trail)])
        #expect(await source.answerNativeAsk(try grant(source, shown), reply: .option("Loop")) == .answered)
        #expect(answered(source.messages(in: "otto"), "Loop") && gateway.posts == 2)
    }

    // Finding 2: the same words asked twice. Each card shows its own answer, in either order of arrival.
    @Test func theSameWordsAskedTwiceEachCardShowsItsOwnAnswer() async throws {
        // Asked, and answered here before the chat's history had the question's row.
        let gateway = RuleGateway(asks: [Twice.ask("q-1")], history: [Twice.rows()[0]]), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the first card", cards: 0...2) { $0.contains { $0.askID == "q-1" } && $0.contains { $0.id == "row-40" } }
        let firstCard = try #require(shown.last { $0.askID == "q-1" })
        let first = try #require(source.nativeAskGrant(for: firstCard, in: "otto"))
        #expect(await source.answerNativeAsk(first, reply: .option("Yes")) == .answered)
        // The bot goes on and asks the same again: both rows arrive in one page, the second is listed.
        gateway.set(history: Twice.rows()); gateway.set(asks: [Twice.ask("q-2")])
        source.resumed()
        await source.refreshAsks("otto")
        shown = try await wait(source, "both rows", cards: 0...2) { $0.contains { $0.id == "row-41-ask-0" } && $0.contains { $0.askID == "q-2" && $0.id == "row-43-ask-0" } }
        #expect(Rule.cards(shown).count == 2)
        #expect(shown.first { $0.id == "row-41-ask-0" }?.asked == [WatchAskedItem(question: Twice.again, answer: "Yes")])
        // The waiting one shows no answer: the first one's is not drawn on it.
        #expect(shown.last?.askID == "q-2" && shown.last?.asked == [WatchAskedItem(question: Twice.again)])
        // The second answer is the second card's.
        let secondCard = try #require(shown.last)
        let second = try #require(source.nativeAskGrant(for: secondCard, in: "otto"))
        #expect(await source.answerNativeAsk(second, reply: .option("No")) == .answered)
        shown = source.messages(in: "otto")
        #expect(Rule.cards(shown).count == 2 && gateway.posts == 2)
        #expect(shown.first { $0.id == "row-41-ask-0" }?.asked == [WatchAskedItem(question: Twice.again, answer: "Yes")])
        #expect(shown.first { $0.id == "row-43-ask-0" }?.asked == [WatchAskedItem(question: Twice.again, answer: "No")])
    }

    @Test func theWordThatSomethingWaitsIsTheStoredQuestionsCardAndNeverAStub() async throws {
        // The gateway lists nothing and says no turn runs, the iPhone says something waits in this chat, and the
        // chat's last stored row is a question without an answer: that question is what waits.
        let gateway = RuleGateway(asks: [], history: Rule.rows())
        gateway.set(working: false)
        let source = source(gateway, attention: true)
        defer { source.close("otto") }
        let shown = try await wait(source, "the stored card", cards: 0...1) {
            $0.last?.askID?.hasPrefix(WatchQuestionCards.storedPrefix) == true
        }
        #expect(shown.last?.text == Rule.trail && shown.last?.id == "row-4-ask-0" && shown.last?.askNote == WatchQuestionWords.cantAnswer)
        await source.refreshAsks("otto")
        #expect(!source.messages(in: "otto").contains { $0.id.hasPrefix("attention-") })
        #expect(Rule.cards(source.messages(in: "otto")).count == 1)
    }

    @Test func aRefusedAnswerLeavesTheQuestionAsItWas() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        let grant = try grant(source, shown)
        gateway.set(post: .refuse)
        #expect(await source.answerNativeAsk(grant, reply: .option("Ridge")) == .refused)
        shown = source.messages(in: "otto")
        #expect(Rule.cards(shown).count == 1 && shown.last?.asked == [WatchAskedItem(question: Rule.trail)])
    }

    @Test func answeredOnAnotherDeviceTheCardSaysAnsweredThenTheWords() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        // Answered elsewhere: the list no longer has it, the history has no result yet. The watch does not know
        // that anybody answered, so it does not say so.
        gateway.set(asks: [])
        await source.refreshAsks("otto")
        shown = try await wait(source, "no longer listed") { answered($0, nil, status: "No longer waiting") }
        #expect(shown.map(\.id) == ["row-3", "row-4", "row-4-ask-0"] && !shown.contains { $0.askID != nil })
        gateway.set(history: Rule.rows(result: Rule.ridge))
        source.resumed()
        shown = try await wait(source, "the words") { answered($0) }
        #expect(shown.map(\.id) == ["row-3", "row-4", "row-4-ask-0", "row-6"] && gateway.posts == 0)
    }

    @Test func leavingAndComingBackNeverShowsTwoCardsOrLosesTheAnswer() async throws {
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows()), source = source(gateway)
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        source.close("otto")
        source.open("otto")
        defer { source.close("otto") }
        // From the first moment back: one card for the question, whatever has been read again.
        shown = try await wait(source, "the card again") { shown in
            shown.contains { $0.id == "row-4" } && shown.last { $0.askID == "q-one" }.flatMap { source.nativeAskGrant(for: $0, in: "otto") } != nil
        }
        #expect(await source.answerNativeAsk(try grant(source, shown), reply: .option("Ridge")) == .answered)
        source.close("otto")
        source.open("otto")
        shown = try await wait(source, "the answer after coming back") { answered($0) }
        #expect(Rule.cards(shown).map(\.id) == ["row-4-ask-0"] && gateway.posts == 1)
    }

    @Test func aChatAskedByItsTipAndAnsweredUnderItsOwnIdShowsTheAnswerOnItsCard() async throws {
        // A compressed chat: the watch asks with the newest segment's id, the gateway answers with the chat's own.
        let gateway = RuleGateway(asks: [Rule.plain], history: Rule.rows())
        gateway.set(own: "own-session")
        let source = source(gateway, session: "tip-session")
        defer { source.close("otto") }
        var shown = try await wait(source, "the card", cards: 0...1) { $0.contains { $0.askID == "q-one" } && $0.contains { $0.id == "row-4" } }
        #expect(gateway.asked.allSatisfy { $0.contains("tip-session") } && !gateway.asked.isEmpty)
        #expect(await source.answerNativeAsk(try grant(source, shown), reply: .option("Ridge")) == .answered)
        shown = source.messages(in: "otto")
        #expect(answered(shown) && Rule.cards(shown).map(\.id) == ["row-4-ask-0"] && gateway.posts == 1)
    }
}
