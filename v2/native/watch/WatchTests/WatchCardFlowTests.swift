import Foundation
import Testing
@testable import HermesWatch

// Cards that ask several questions, a question's place in the chat's history, and coming back after a gateway said no.
// Rows are in the plugin's own formats: hermes-hq-plugins 0dbf200 (as deployed) and branch q/watch-cards (`batch`,
// `jobs`, `approval_kind`), taken from a run against a throwaway gateway. Invented data only.

@MainActor private struct FlowRelay: WatchRelay { func send(_ message: WatchRelayMessage) async throws {} }

private enum Fixture {
    static let request = "srq-0123456789ab"
    static let trail: [String: Any] = ["id": request + ":q0", "kind": "question", "question": "Which trail should I plan?",
                                       "choices": ["The shorter loop (Recommended)", "The ridge path"], "multi_select": false,
                                       "allows_text": true, "batch": ["index": 1, "of": 3]]
    static let days: [String: Any] = ["id": request + ":q1", "kind": "question", "question": "Which days could you walk?",
                                      "choices": ["Friday (Recommended)", "Saturday", "Sunday"], "multi_select": true,
                                      "allows_text": true, "batch": ["index": 2, "of": 3]]
    static let bring: [String: Any] = ["id": request + ":q2", "kind": "question", "question": "Anything the group should bring?",
                                       "choices": [String](), "multi_select": false, "allows_text": true,
                                       "batch": ["index": 3, "of": 3]]
    /// A question from a turn the watch itself sent: no `batch`, on both plugin versions.
    static let plain: [String: Any] = ["id": "q-one", "kind": "question", "question": "Which trail should I plan?",
                                       "choices": ["Loop", "Ridge"], "multi_select": false, "allows_text": true]

    static let jobsText = "Schedule these 2 jobs:\n1. Trail weather, every day at 07:00\n2. Pack list, Fridays at 18:00\nYou asked for a weekend plan."
    /// The card of jobs as plugin 0dbf200 lists it: nothing says it is one but Hermes's own wording.
    static let jobsDeployed: [String: Any] = ["id": "a-jobs", "kind": "approval", "command": "<cronjob_manage> (schedule \"Trail weather\")",
                                              "whole_command": true, "description": jobsText, "summary": "<cronjob_manage>",
                                              "choices": ["once", "deny"], "edit": false]
    /// The same card from branch q/watch-cards: named, and only to be denied.
    static var jobsNamed: [String: Any] {
        var row = jobsDeployed
        row["choices"] = ["deny"]
        row["approval_kind"] = "schedule"
        row["jobs"] = [["index": 1, "name": "Trail weather"], ["index": 2, "name": "Pack list"]]
        return row
    }

    static func call(_ id: String, _ arguments: [String: Any], name: String = "clarify") -> [String: Any] {
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: arguments), as: UTF8.self)
        return ["id": id, "type": "function", "function": ["name": name, "arguments": text]]
    }
    static let three: [String: Any] = ["questions": [
        ["question": "Which trail should I plan?", "choices": ["The shorter loop (Recommended)", "The ridge path"]],
        ["question": "Which days could you walk?", "choices": ["Friday (Recommended)", "Saturday", "Sunday"], "multi_select": true],
        ["question": "Anything the group should bring?"]]]
    static let threeAnswered = #"{"responses": [{"question": "Which trail should I plan?", "status": "answered", "user_response": "The ridge path"}, {"question": "Which days could you walk?", "status": "answered", "user_response": ["Friday", "Sunday"]}, {"question": "Anything the group should bring?", "status": "answered", "user_response": "Water and a map"}]}"#
    static func asked(_ id: Int, _ call: [String: Any], words: String = "One thing first.") -> [String: Any] {
        ["id": id, "role": "assistant", "content": words, "tool_calls": [call]]
    }
    static func result(_ id: Int, _ call: String, _ content: String) -> [String: Any] {
        ["id": id, "role": "tool", "tool_call_id": call, "content": content]
    }
}

@Suite("Watch cards: a question in the chat's history") struct WatchAskedTests {
    @Test func anAnsweredQuestionIsItsWordsAndTheAnswer() {
        let rows = [Fixture.asked(4, Fixture.call("call-1", ["question": "Which trail should I plan?", "choices": ["Loop", "Ridge"]])),
                    Fixture.result(5, "call-1", #"{"question": "Which trail should I plan?", "choices_offered": ["Loop", "Ridge"], "user_response": "Ridge"}"#)]
        let shown = WatchWire.messages(rows)
        #expect(shown.map(\.text) == ["One thing first.", "Which trail should I plan?\n\nYour answer: Ridge"])
        #expect(shown.allSatisfy { $0.cards.isEmpty && $0.question == nil && !$0.isUser })
        #expect(!shown.contains(where: WatchAsked.isAsking))
    }

    @Test func aCardOfSeveralQuestionsListsEachWithItsAnswer() {
        let rows = [Fixture.asked(7, Fixture.call("call-2", Fixture.three)), Fixture.result(8, "call-2", Fixture.threeAnswered)]
        let text = WatchWire.messages(rows).last?.text
        #expect(text == """
            Which trail should I plan?

            Your answer: The ridge path

            Which days could you walk?

            Your answer: Friday, Sunday

            Anything the group should bring?

            Your answer: Water and a map
            """)
    }

    @Test func aQuestionNobodyAnsweredKeepsOnlyItsWords() {
        let skipped = #"{"responses": [{"question": "Which trail should I plan?", "status": "skipped", "user_response": ""}]}"#
        let rows = [Fixture.asked(4, Fixture.call("call-1", ["questions": [["question": "Which trail should I plan?"]]])),
                    Fixture.result(5, "call-1", skipped)]
        let shown = WatchWire.messages(rows)
        #expect(shown.last?.text == "Which trail should I plan?")
        #expect(!shown.contains(where: WatchAsked.isAsking))
        // A result the watch cannot read still ends the asking.
        let odd = WatchWire.messages([rows[0], Fixture.result(5, "call-1", "The question timed out.")])
        #expect(odd.last?.text == "Which trail should I plan?" && !odd.contains(where: WatchAsked.isAsking))
    }

    @Test func aQuestionStillWaitingIsMarkedAndNeverAStub() throws {
        let shown = WatchWire.messages([Fixture.asked(4, Fixture.call("call-1", Fixture.three))])
        let asking = try #require(shown.last)
        #expect(WatchAsked.isAsking(asking) && asking.text.hasPrefix("Which trail should I plan?"))
        #expect(shown.allSatisfy { $0.cards.isEmpty })
        // Until the gateway lists it, the stored question is the card: one card, its own words, no device named.
        let cards = WatchQuestionCards.project(stored: shown, storedWaits: true)
        let card = try #require(cards.waiting.first)
        #expect(cards.waiting.count == 1 && !cards.messages.contains { $0.asked != nil })
        #expect(card.question != nil && card.askID != nil && card.reviewStale == true && card.askNote == WatchQuestionWords.cantAnswer)
        #expect(card.id == asking.id && card.text == "Which trail should I plan?" && !card.approval)
    }

    @Test func approvalsAndPrivateRequestsStayHidden() {
        for name in ["approval", "sudo", "secret", "vault_unlock", "terminal"] {
            let rows = [Fixture.asked(4, Fixture.call("call-1", ["question": "Run rm -rf build?", "password": "demo"], name: name), words: "")]
            let shown = WatchWire.messages(rows)
            #expect(!shown.contains { $0.text.contains("rm -rf") || $0.text.contains("demo") }, "\(name)")
            #expect(WatchAsked.messages(row: rows[0], id: 4, results: [:]).isEmpty, "\(name)")
        }
        // A hidden row's question is not shown either.
        var hidden = Fixture.asked(4, Fixture.call("call-1", Fixture.three)); hidden["display_kind"] = "hidden"
        #expect(WatchAsked.messages(row: hidden, id: 4, results: [:]).isEmpty)
        // A person's row never becomes a question.
        var mine = Fixture.asked(4, Fixture.call("call-1", Fixture.three)); mine["role"] = "user"
        #expect(WatchAsked.messages(row: mine, id: 4, results: [:]).isEmpty)
    }
}

@Suite("Watch cards: rows of both plugin versions") struct WatchCardRowsTests {
    private func ask(_ row: [String: Any]) throws -> WatchAsk { try #require(WatchAsksWire.ask(row)) }

    @Test func aRowOfASeveralQuestionCardSaysWhichOneItIs() throws {
        let first = try ask(Fixture.trail), second = try ask(Fixture.days), last = try ask(Fixture.bring)
        #expect(first.batch == WatchAskBatch(index: 1, of: 3) && first.message().askStep == "1 of 3")
        #expect(second.multiSelect && second.batch?.label == "2 of 3" && second.batch?.hasMore == true)
        #expect(last.batch?.hasMore == false && last.limit == nil)
        #expect(WatchAskWords.question(step: first.batch?.label) == "Question 1 of 3")
        #expect(WatchAskBatch.request(of: first.id) == Fixture.request && WatchAskBatch.request(of: "q-one") == nil)
        #expect(second.message().question != nil)
        // As deployed there is no `batch`: an ordinary question.
        let plain = try ask(Fixture.plain)
        #expect(plain.batch == nil && plain.message().askStep == nil && WatchAskWords.question(step: nil) == "Question")
        // A count that makes no sense is no count.
        var odd = Fixture.trail; odd["batch"] = ["index": 4, "of": 3]
        #expect(try ask(odd).batch == nil)
    }

    @Test func aCardOfJobsCanOnlyBeDeniedOnBothVersions() throws {
        let deployed = try ask(Fixture.jobsDeployed)
        #expect(deployed.jobs == 2 && deployed.jobNames.isEmpty && !deployed.isCommand)
        #expect(deployed.decisions == [.reject] && deployed.decisionNote == "A request with several jobs can't be approved here.")
        #expect(WatchAskReply.decision(.runOnce).body(for: deployed) == nil)
        #expect(WatchAskReply.decision(.reject).body(for: deployed) == ["choice": "deny"])
        let named = try ask(Fixture.jobsNamed)
        #expect(named.jobs == 2 && named.jobNames == ["Trail weather", "Pack list"] && named.approvalKind == "schedule")
        #expect(named.decisions == [.reject] && named.decisionNote == WatchApprovalWords.jobs)
        #expect(WatchApprovalChoice.reject.watchTitle(command: named.isCommand) == "Deny")
    }

    @Test func aCardForOneJobOrAnOrdinaryCommandKeepsItsAllow() throws {
        var one = Fixture.jobsDeployed
        one["description"] = "Schedule Trail weather, every day at 07:00\nYou asked for a weekend plan."
        let single = try ask(one)
        #expect(single.jobs == 0 && single.decisions == [.runOnce, .reject] && single.decisionNote == nil)
        // A command that only talks about jobs is a command.
        let command: [String: Any] = ["id": "a-1", "kind": "approval", "command": "echo 'Schedule these 3 jobs:'", "whole_command": true,
                                      "description": "Schedule these 3 jobs: prints a line", "choices": ["once", "session", "deny"], "edit": false]
        let ordinary = try ask(command)
        #expect(ordinary.jobs == 0 && ordinary.isCommand && ordinary.decisions == [.runOnce, .reject, .allowForChat])
    }

    @Test func theButtonsSayWhatTheIPhoneSays() throws {
        #expect(WatchApprovalChoice.allCases.map { $0.watchTitle() } == ["Run", "Allow for This Chat", "Always Allow…", "Reject"])
        #expect(WatchApprovalChoice.runOnce.watchTitle(command: false) == "Allow")
        #expect(WatchApprovalChoice.reject.watchTitle(command: false) == "Deny")
        var schedule = Fixture.jobsDeployed
        schedule["description"] = "Schedule Trail weather"; schedule["approval_kind"] = "schedule"
        #expect(try !ask(schedule).isCommand)
        schedule["approval_kind"] = "command"
        #expect(try ask(schedule).isCommand)
        #expect(WatchAskWords.ownAnswer == "Something else…" && WatchAskWords.several == "Choose any that apply.")
    }
}

@Suite("Watch cards: after the gateway said no") struct WatchAsksRecoveryTests {
    @Test func aRefusedBotIsAskedAgainSlowlyAndWhenTheAppComesToTheFront() {
        var schedule = WatchAsksSchedule()
        schedule.refuse(at: 100)
        #expect(schedule.refused && !schedule.due(at: 101, hint: true) && !schedule.due(at: 100 + WatchAsksSchedule.refusalRetry - 1))
        #expect(schedule.due(at: 100 + WatchAsksSchedule.refusalRetry))
        // Refused again: the same slow pace, not a fast loop.
        schedule.refuse(at: 280)
        #expect(!schedule.due(at: 300, hint: true))
        // Unreachable while refused: still slow.
        schedule.failed(at: 300)
        #expect(schedule.refused && !schedule.due(at: 330, hint: true) && schedule.due(at: 300 + WatchAsksSchedule.refusalRetry))
        // The app comes to the front: asked once, now.
        schedule.foreground()
        #expect(schedule.due(at: 301))
        // It answers again: an ordinary bot from here on.
        schedule.succeeded(at: 301, interval: 8)
        #expect(!schedule.refused && !schedule.due(at: 302) && schedule.due(at: 302, hint: true))
        // Coming to the front does nothing to a bot that was never refused.
        var healthy = WatchAsksSchedule()
        healthy.succeeded(at: 0, interval: 8)
        healthy.foreground()
        #expect(!healthy.due(at: 1))
    }
}

@Suite("Watch cards: a stored question never shows a secret") struct WatchAskedPrivacyTests {
    @Test(arguments: ["What is the 6-digit code from the text message?", "Enter your password", "Paste the API key", "What's the PIN?",
                      "Which token should I use?", "Tell me the secret"])
    func theAnswerToACodeOrPasswordQuestionIsNeverShown(question: String) {
        let rows = [Fixture.asked(4, Fixture.call("call-1", ["question": question]), words: ""),
                    Fixture.result(5, "call-1", #"{"question": "x", "user_response": "493817"}"#)]
        let shown = WatchWire.messages(rows)
        #expect(shown.map(\.text) == ["\(question)\n\nAnswered."])
        #expect(!shown.contains { $0.text.contains("493817") })
    }

    // The wire has no sign that a question is secret; the rule knows words. Polish ones too, in their inflected
    // forms and with or without diacritics.
    @Test(arguments: ["Podaj kod z SMS-a", "Jakie jest hasło do sieci?", "Wpisz HASŁO", "Jakim haslem mam sie zalogowac?", "Podaj PIN do karty",
                      "Nie znam pinu", "Wklej token", "Którego tokenu użyć?", "Który klucz API?", "O jakim kluczu mowa?", "Zdradź sekret", "Podaj kody"])
    func aPolishCodeOrPasswordQuestionNeverShowsOrKeepsItsAnswer(question: String) throws {
        let rows = [Fixture.asked(4, Fixture.call("call-1", ["question": question]), words: ""),
                    Fixture.result(5, "call-1", #"{"question": "x", "user_response": "493817"}"#)]
        let shown = WatchWire.messages(rows)
        #expect(shown.map(\.text) == ["\(question)\n\nAnswered."])
        // The kept chat on disk has no trace of it.
        var history = WatchHistory()
        history.takeLatest(WatchHistoryPage(messages: shown, rows: 2, session: "s-1", rowIDs: [4, 5]))
        let kept = try #require(WatchChatSnapshot(history, gateway: "acct-1", profile: "otto", botSession: "s-1"))
        #expect(!String(decoding: try JSONEncoder().encode(kept), as: UTF8.self).contains("493817"))
        // An answer given on the watch is not drawn either.
        var item = WatchAskedItem(question: question)
        WatchAskOutcome(id: "q-one", question: question, state: .answered("493817"), row: nil, newest: nil, anchor: nil).apply(to: &item)
        #expect(item.answer == nil && item.status == WatchQuestionWords.answered)
    }

    @Test func polishWordsThatOnlyLookAlikeDoNotHideAnAnswer() {
        for question in ["Kiedy kodujemy dalej?", "Czy pinezka na mapie jest dobra?", "Kluczowe pytanie: sobota czy niedziela?", "Hasłowo: tak czy nie?"] {
            #expect(!WatchAsked.asksSecret(question), "\(question)")
        }
    }

    @Test func anOrdinaryAnswerIsShownAndWordsThatOnlyLookAlikeDoNotHideIt() {
        for question in ["Which trail should I plan?", "Is spinning class on Friday fine?", "Should I decode the file first?", "Keyboard or pencil?"] {
            #expect(!WatchAsked.asksSecret(question), "\(question)")
        }
        #expect(WatchAsked.asksSecret("Send me the one-time CODE.") && WatchAsked.asksSecret("OTP?"))
    }

    @Test func aSecretAnswerInOneQuestionOfSeveralHidesOnlyThatOne() {
        let call = Fixture.call("call-1", ["questions": [["question": "Which trail should I plan?"], ["question": "What is the gate code?"]]])
        let result = #"{"responses": [{"status": "answered", "user_response": "Ridge"}, {"status": "answered", "user_response": "2468"}]}"#
        let text = WatchWire.messages([Fixture.asked(4, call, words: ""), Fixture.result(5, "call-1", result)]).last?.text ?? ""
        #expect(text == "Which trail should I plan?\n\nYour answer: Ridge\n\nWhat is the gate code?\n\nAnswered.")
    }

    @Test func nothingOfAWaitingOrAnsweredSecretReachesTheKeptChat() throws {
        var history = WatchHistory()
        let rows = [Fixture.asked(4, Fixture.call("call-1", ["question": "What is the gate code?"])),
                    Fixture.result(5, "call-1", #"{"user_response": "2468"}"#)]
        history.takeLatest(WatchHistoryPage(messages: WatchWire.messages(rows), rows: 2, session: "s-1", rowIDs: [4, 5]))
        let kept = try #require(WatchChatSnapshot(history, gateway: "acct-1", profile: "otto", botSession: "s-1"))
        let written = String(decoding: try JSONEncoder().encode(kept), as: UTF8.self)
        #expect(!written.contains("2468") && written.contains("What is the gate code?"))
    }
}

@Suite("Watch history: a row's new message goes beside its row") struct WatchHistoryOrderTests {
    private func message(_ id: String, _ text: String = "", mine: Bool = false) -> WatchMessage {
        WatchMessage(id: id, isUser: mine, text: text.isEmpty ? "Message \(id)" : text)
    }
    private func page(_ messages: [WatchMessage], rows: [Int]) -> WatchHistoryPage {
        WatchHistoryPage(messages: messages, rows: rows.count, session: "s-1", rowIDs: rows)
    }
    private func ids(_ history: WatchHistory) -> [String] { history.messages.map(\.id) }

    @Test func aRowThatGainsAMessageLaterKeepsTheChatInOrder() {
        var history = WatchHistory()
        history.takeLatest(page([message("row-3", mine: true), message("row-4"), message("row-6")], rows: [3, 4, 5, 6]))
        // Row 4 now also shows a card and a question, and a new row arrived.
        let changed = history.takeLatest(page([message("row-3", mine: true), message("row-4"), message("row-4-cards"), message("row-4-ask-0"),
                                               message("row-6"), message("row-7", mine: true)], rows: [3, 4, 5, 6, 7]))
        #expect(changed)
        #expect(ids(history) == ["row-3", "row-4", "row-4-cards", "row-4-ask-0", "row-6", "row-7"])
        #expect(Set(ids(history)).count == history.messages.count)
        // The same page again changes nothing.
        let again = history.takeLatest(page([message("row-3", mine: true), message("row-4"), message("row-4-cards"), message("row-4-ask-0"),
                                             message("row-6"), message("row-7", mine: true)], rows: [3, 4, 5, 6, 7]))
        #expect(!again && ids(history).count == 6)
    }

    @Test func aRowThatBecomesVisibleLaterGoesToItsPlaceAndNewRowsStillGoLast() {
        var history = WatchHistory()
        history.takeLatest(page([message("row-10"), message("row-12")], rows: [10, 11, 12]))
        history.takeLatest(page([message("row-10"), message("row-11"), message("row-12"), message("row-13")], rows: [10, 11, 12, 13]))
        #expect(ids(history) == ["row-10", "row-11", "row-12", "row-13"])
        // A message with no row of its own (a line the watch wrote) is never moved, and new rows go after it.
        var mixed = WatchHistory()
        mixed.takeLatest(page([message("row-10"), message("row-12")], rows: [10, 12]))
        mixed.takeLatest(page([message("row-10"), message("row-12"), message("row-14")], rows: [10, 12, 14]))
        #expect(ids(mixed) == ["row-10", "row-12", "row-14"])
    }

    @Test func olderPagesNeverRepeatARowAndStayInOrder() {
        var history = WatchHistory()
        let newest = (31...60).map { message("row-\($0)") }
        history.takeLatest(WatchHistoryPage(messages: newest, rows: 30, session: "s-1", rowIDs: Array(31...60)))
        // The offset moved under us: the older page overlaps three rows already shown.
        let older = (4...33).map { message("row-\($0)") } + [message("row-33-ask-0")]
        history.takeOlder(WatchHistoryPage(messages: older, rows: 30, session: "s-1", rowIDs: Array(4...33)))
        #expect(Set(ids(history)).count == history.messages.count)
        let rows = history.messages.compactMap { WatchHistory.row($0.id) }
        #expect(rows == rows.sorted() && rows.first == 4 && rows.last == 60)
        // A row in the middle gains a question after that: beside its row, once.
        var latest = newest
        latest.insert(message("row-45-ask-0", "Which trail should I plan?"), at: 15)
        history.takeLatest(WatchHistoryPage(messages: latest, rows: 30, session: "s-1", rowIDs: Array(31...60)))
        let at = ids(history).firstIndex(of: "row-45-ask-0")
        #expect(at.map { ids(history)[$0 - 1] } == "row-45" && at.map { ids(history)[$0 + 1] } == "row-46")
        #expect(Set(ids(history)).count == history.messages.count && history.messages.count == 59)
        let after = history.messages.compactMap { WatchHistory.row($0.id) }
        #expect(after == after.sorted())
    }

    @Test func aGrowingReplyStaysInPlaceAndIsOneBubble() {
        var history = WatchHistory()
        history.takeLatest(page([message("row-8", mine: true), message("row-9", "Thin")], rows: [8, 9]))
        for text in ["Thinking about", "Thinking about the ridge path.", "Thinking about the ridge path. It is drier."] {
            let grew = history.takeLatest(page([message("row-8", mine: true), message("row-9", text)], rows: [8, 9]))
            #expect(grew)
            #expect(ids(history) == ["row-8", "row-9"] && history.messages.last?.text == text)
        }
        // The reply ends with a question, then the answer is stored: the same place both times.
        var asking = message("row-9-ask-0", "Which trail should I plan?"); asking.asking = true
        history.takeLatest(page([message("row-8", mine: true), message("row-9", "One thing first."), asking], rows: [8, 9]))
        #expect(ids(history) == ["row-8", "row-9", "row-9-ask-0"] && history.messages.last?.asking == true)
        history.takeLatest(page([message("row-8", mine: true), message("row-9", "One thing first."),
                                 message("row-9-ask-0", "Which trail should I plan?\n\nYour answer: Ridge"), message("row-11", "The ridge it is.")],
                                rows: [8, 9, 10, 11]))
        #expect(ids(history) == ["row-8", "row-9", "row-9-ask-0", "row-11"])
        #expect(history.messages[2].asking == nil && history.messages[2].text.hasSuffix("Your answer: Ridge"))
    }

    @Test func aKeptChatComesBackInOrderWithoutClaimingAnythingWaits() throws {
        var history = WatchHistory()
        var asking = message("row-9-ask-0", "Which trail should I plan?"); asking.asking = true
        history.takeLatest(page([message("row-8", mine: true), message("row-9", "One thing first."), message("row-9-cards"), asking], rows: [8, 9]))
        let kept = try #require(WatchChatSnapshot(history, gateway: "acct-1", profile: "otto", botSession: "s-1"))
        // Two stored rows, four bubbles: the offset counts rows.
        #expect(kept.rowsRead == 2 && kept.messages.count == 4)
        let decoded = try JSONDecoder().decode(WatchChatSnapshot.self, from: JSONEncoder().encode(kept))
        var restored = WatchHistory(restoring: decoded)
        #expect(ids(restored) == ["row-8", "row-9", "row-9-cards", "row-9-ask-0"])
        #expect(restored.messages.allSatisfy { $0.asking == nil && $0.askID == nil })   // words only, from the disk
        // The gateway answers: the question waits again, or is answered; one copy either way, in its place.
        restored.takeLatest(page([message("row-8", mine: true), message("row-9", "One thing first."), message("row-9-cards"), asking], rows: [8, 9]))
        #expect(ids(restored) == ["row-8", "row-9", "row-9-cards", "row-9-ask-0"] && restored.messages.last?.asking == true)
        restored.takeLatest(page([message("row-8", mine: true), message("row-9", "One thing first."), message("row-9-cards"),
                                  message("row-9-ask-0", "Which trail should I plan?\n\nYour answer: Ridge"), message("row-11")], rows: [8, 9, 10, 11]))
        #expect(ids(restored) == ["row-8", "row-9", "row-9-cards", "row-9-ask-0", "row-11"])
        #expect(Set(ids(restored)).count == 5)
    }
}

nonisolated private final class FlowGateway: @unchecked Sendable {
    private let lock = NSLock()
    private var asks: [[String: Any]]
    private var queue: [[String: Any]]
    private var history: [[String: Any]] = []
    private var refusal: (String, Int)?
    private var working = true
    private var own = "demo-session"
    /// The id the chat answers under: Hermes's own id of a compressed chat, not the newest segment the watch asks with.
    func set(own: String) { lock.withLock { self.own = own } }
    private var log: [URLRequest] = []

    /// `asks` are listed now; each answer lists the next of `then`, as a card of several questions does.
    init(_ asks: [[String: Any]] = [], then queue: [[String: Any]] = []) { self.asks = asks; self.queue = queue }

    func set(asks: [[String: Any]]) { lock.withLock { self.asks = asks } }
    func set(history: [[String: Any]]) { lock.withLock { self.history = history } }
    func set(refusal: (String, Int)?) { lock.withLock { self.refusal = refusal } }
    func set(working: Bool) { lock.withLock { self.working = working } }
    var posts: [URLRequest] { lock.withLock { log.filter { $0.httpMethod == "POST" } } }
    var reads: Int { lock.withLock { log.filter { $0.httpMethod != "POST" && $0.url?.path == WatchAsksWire.path }.count } }
    var answers: [String] {
        posts.map { request in
            let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: String] ?? [:]
            return (request.url?.lastPathComponent ?? "") + " " + (body["answer"] ?? body["choice"] ?? "?")
        }
    }

    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            func json(_ object: [String: Any], _ status: Int = 200) -> (Data, Int) {
                ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), status)
            }
            let path = request.url?.path ?? ""
            return self.lock.withLock {
                self.log.append(request)
                if request.httpMethod == "POST" {
                    let id = String(path.dropFirst((WatchAsksWire.path + "/").count))
                    guard let index = self.asks.firstIndex(where: { $0["id"] as? String == id }) else {
                        return json(["ok": false, "error": "ask_gone"], 410)
                    }
                    let kind = self.asks[index]["kind"] as? String ?? ""
                    self.asks.remove(at: index)
                    if !self.queue.isEmpty { self.asks.append(self.queue.removeFirst()) }
                    return json(["ok": true, "status": "resolved", "id": id, "kind": kind])
                }
                switch path {
                case WatchEventsWire.capabilitiesPath:
                    return json(["ok": true, "authority": true, "features": ["questions": true, "approvals": true]])
                case WatchAsksWire.path:
                    if let refusal = self.refusal { return json(["ok": false, "error": refusal.0], refusal.1) }
                    return json(["ok": true, "session_id": self.own, "working": self.working, "asks": self.asks])
                case "/api/auth/me": return json(["user": "demo"])
                default:
                    return json(["messages": self.history, "session_id": "demo-session",
                                 "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": self.history.count]])
                }
            }
        }
    }
}

@Suite("Watch cards: one after another, in one place") @MainActor struct WatchCardFlowTests {
    private func source(_ gateway: FlowGateway, idle: Duration = .seconds(300), refusalRetry: Duration = .seconds(300)) -> LiveWatchConversationSource {
        var account = WatchAccount(id: "account-a", label: "Demo", url: "https://example.com", bearer: "demo-token",
                                   bots: [.init(profile: "otto", name: "Otto", session: "demo-session")])
        account.reviewBinding = "00000000-0000-0000-0000-000000000001"
        let source = LiveWatchConversationSource(account: account, relay: FlowRelay(), fetch: gateway.fetch)
        source.asksIdle = idle; source.askInterval = idle; source.idleRefresh = .seconds(300)
        source.asksRefusalRetry = refusalRetry
        source.isActive = { true }; source.haptic = { _ in }
        source.open("otto")
        return source
    }

    private func wait(_ source: LiveWatchConversationSource, _ what: String = "state",
                      until done: @MainActor ([WatchMessage]) -> Bool) async throws -> [WatchMessage] {
        for _ in 0..<300 {
            let shown = source.messages(in: "otto")
            if done(shown) { return shown }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("never reached: \(what)")
        throw NSError(domain: "watch-card-flow", code: 1)
    }

    private func grant(_ source: LiveWatchConversationSource, _ id: String) async throws -> WatchNativeAskGrant {
        await source.refreshAsks("otto")
        let shown = try await wait(source, id) { $0.contains { $0.askID == id } }
        let message = try #require(shown.first { $0.askID == id })
        return try #require(source.nativeAskGrant(for: message, in: "otto"))
    }

    @Test func theNextQuestionOfACardFollowsTheAnswer() async throws {
        let gateway = FlowGateway([Fixture.trail], then: [Fixture.days, Fixture.bring]), source = source(gateway)
        defer { source.close("otto") }
        let first = try await grant(source, Fixture.request + ":q0")
        #expect(source.nextNativeAsk(after: first) == nil)   // nothing follows before the answer
        #expect(await source.answerNativeAsk(first, reply: .option("The ridge path")) == .answered)
        // The source reads the list again by itself; nobody has to open the card again.
        var second: (WatchMessage, WatchNativeAskGrant)?
        for _ in 0..<300 where second == nil { second = source.nextNativeAsk(after: first); try await Task.sleep(for: .milliseconds(10)) }
        let (message, next) = try #require(second)
        #expect(message.askStep == "2 of 3" && next.ask.multiSelect && next.ask.id == Fixture.request + ":q1")
        #expect(source.messages(in: "otto").filter { $0.askID != nil }.map(\.askID) == [Fixture.request + ":q1"])
        #expect(await source.answerNativeAsk(next, reply: .picks(["Sunday", "Friday (Recommended)"])) == .answered)
        var third: (WatchMessage, WatchNativeAskGrant)?
        for _ in 0..<300 where third == nil { third = source.nextNativeAsk(after: next); try await Task.sleep(for: .milliseconds(10)) }
        let last = try #require(third).1
        #expect(last.ask.batch?.hasMore == false)
        #expect(await source.answerNativeAsk(last, reply: .ownWords("Water and a map")) == .answered)
        #expect(source.nextNativeAsk(after: last) == nil)
        #expect(gateway.answers == [Fixture.request + ":q0 The ridge path",
                                    Fixture.request + #":q1 ["Friday (Recommended)","Sunday"]"#,
                                    Fixture.request + ":q2 Water and a map"])
        // Each question was answered once, and an answered one is never offered again.
        #expect(await source.answerNativeAsk(first, reply: .option("The ridge path")) != .answered)
        #expect(gateway.posts.count == 3)
    }

    @Test func anAnswerToOneCardNeverLeadsToAnotherCardsQuestion() async throws {
        var other = Fixture.days; other["id"] = "srq-ffffffffffff:q1"
        let gateway = FlowGateway([Fixture.trail, other]), source = source(gateway)
        defer { source.close("otto") }
        let first = try await grant(source, Fixture.request + ":q0")
        #expect(await source.answerNativeAsk(first, reply: .option("The ridge path")) == .answered)
        try await Task.sleep(for: .milliseconds(150))
        #expect(source.nextNativeAsk(after: first) == nil)
        // A question without `batch` (the server as deployed) has no next one either.
        let plain = FlowGateway([Fixture.plain], then: [Fixture.days]), second = self.source(plain)
        defer { second.close("otto") }
        let only = try await grant(second, "q-one")
        #expect(await second.answerNativeAsk(only, reply: .option("Ridge")) == .answered)
        try await Task.sleep(for: .milliseconds(150))
        #expect(second.nextNativeAsk(after: only) == nil)
    }

    @Test func theStoredQuestionAndTheLiveCardAreNeverBothShown() async throws {
        // The history arrives first: the chat's stored question call, not answered yet.
        let gateway = FlowGateway()
        gateway.set(history: [["id": 3, "role": "user", "content": "Plan the weekend walk"],
                              Fixture.asked(4, Fixture.call("call-1", ["questions": [["question": "Which trail should I plan?", "choices": ["Loop", "Ridge"]]]]))])
        let source = source(gateway)
        defer { source.close("otto") }
        var shown = try await wait(source, "the stored card") { $0.contains { $0.askID?.hasPrefix("stored-") == true } }
        #expect(shown.filter { $0.question != nil }.count == 1)
        #expect(!shown.contains(where: WatchAsked.isAsking) && shown.allSatisfy { $0.cards.isEmpty })
        #expect(shown.last?.text == "Which trail should I plan?" && shown.last?.reviewStale == true)
        let stored = try #require(shown.last)
        #expect(source.nativeAskGrant(for: stored, in: "otto") == nil)   // a stored card is never answered from
        // The gateway lists it: the real card takes that place.
        gateway.set(asks: [Fixture.plain])
        await source.refreshAsks("otto")
        shown = try await wait(source, "the live card") { $0.contains { $0.askID == "q-one" } }
        #expect(shown.filter { $0.question != nil }.map(\.askID) == ["q-one"])
        #expect(!shown.contains(where: WatchAsked.isAsking) && shown.last?.askID == "q-one")
        #expect(shown.map(\.text) == ["Plan the weekend walk", "One thing first.", "Which trail should I plan?"])
        // Answered: the history has the answer, the list is empty. Words only, no card of any kind.
        gateway.set(asks: [])
        gateway.set(history: [["id": 3, "role": "user", "content": "Plan the weekend walk"],
                              Fixture.asked(4, Fixture.call("call-1", ["questions": [["question": "Which trail should I plan?", "choices": ["Loop", "Ridge"]]]])),
                              Fixture.result(5, "call-1", #"{"responses": [{"question": "Which trail should I plan?", "status": "answered", "user_response": "Ridge"}]}"#),
                              ["id": 6, "role": "assistant", "content": "The ridge path it is."]])
        await source.refreshAsks("otto")
        source.resumed()
        shown = try await wait(source, "the settled words") { $0.contains { $0.text == "The ridge path it is." } }
        #expect(shown.map(\.text) == ["Plan the weekend walk", "One thing first.", "Which trail should I plan?\n\nYour answer: Ridge", "The ridge path it is."])
        #expect(shown.allSatisfy { $0.question == nil && $0.askID == nil && $0.cards.isEmpty })
    }

    @Test func aStoredQuestionOfATurnThatIsOverIsOnlyWords() async throws {
        let gateway = FlowGateway()
        gateway.set(working: false)
        gateway.set(history: [Fixture.asked(4, Fixture.call("call-1", ["question": "Which trail should I plan?"]))])
        let source = source(gateway)
        defer { source.close("otto") }
        await source.refreshAsks("otto")
        let shown = try await wait(source, "the words") { $0.contains { $0.text == "Which trail should I plan?" } && gateway.reads > 0 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(source.messages(in: "otto").allSatisfy { $0.question == nil && $0.askID == nil })
        #expect(shown.count == 2)
    }

    @Test func anApprovalNeverTakesAStoredQuestionsPlace() async throws {
        let gateway = FlowGateway([["id": "a-one", "kind": "approval", "command": "printf 'demo\\n'", "whole_command": true,
                                    "description": "Print a demo", "choices": ["once", "deny"], "edit": false]])
        gateway.set(history: [Fixture.asked(4, Fixture.call("call-1", ["question": "Which trail should I plan?"]))])
        let source = source(gateway)
        defer { source.close("otto") }
        await source.refreshAsks("otto")
        let shown = try await wait(source, "both") { $0.contains { $0.askID == "a-one" } && $0.contains { $0.askID?.hasPrefix("stored-") == true } }
        #expect(shown.filter { $0.approval }.count == 1 && shown.filter { $0.question != nil }.count == 1)
    }

    // A compressed chat: the watch asks with the newest segment's id (the tip the iPhone hands over) and the gateway
    // answers with the id it keeps the chat under.
    @Test func aChatAnsweredUnderItsOwnIdShowsItsCardsAndTakesTheAnswerOnce() async throws {
        let gateway = FlowGateway([Fixture.trail], then: [Fixture.days])
        gateway.set(own: "demo-session-root")
        let source = source(gateway)
        defer { source.close("otto") }
        let first = try await grant(source, Fixture.request + ":q0")
        #expect(await source.answerNativeAsk(first, reply: .option("The ridge path")) == .answered)
        #expect(await source.answerNativeAsk(first, reply: .option("The ridge path")) != .answered)
        #expect(gateway.answers == [Fixture.request + ":q0 The ridge path"])
        var second: (WatchMessage, WatchNativeAskGrant)?
        for _ in 0..<300 where second == nil { second = source.nextNativeAsk(after: first); try await Task.sleep(for: .milliseconds(10)) }
        #expect(second?.0.askStep == "2 of 3")
    }

    @Test func underItsOwnIdTheLiveCardTakesTheStoredQuestionsPlaceAtTheEnd() async throws {
        let gateway = FlowGateway()
        gateway.set(own: "demo-session-root")
        gateway.set(history: [["id": 3, "role": "user", "content": "Plan a quiet walk."],
                              Fixture.asked(4, Fixture.call("call-1", ["question": "Which trail should I plan?"]))])
        let source = source(gateway)
        defer { source.close("otto") }
        await source.refreshAsks("otto")
        // Before the gateway lists it: one card, the stored one, drawn last.
        var shown = try await wait(source, "the stored card") { $0.contains { $0.askID?.hasPrefix("stored-") == true } }
        #expect(shown.filter { $0.question != nil }.count == 1)
        #expect(WatchChatView.transcriptOrder(shown).last?.askID?.hasPrefix("stored-") == true)
        // Listed: the live card, alone, in that same last place, and it can be answered.
        gateway.set(asks: [Fixture.plain])
        await source.refreshAsks("otto")
        shown = try await wait(source, "the live card") { $0.contains { $0.askID == "q-one" } }
        #expect(shown.filter { $0.question != nil }.count == 1 && !shown.contains { WatchAsked.isAsking($0) })
        let last = try #require(WatchChatView.transcriptOrder(shown).last)
        #expect(last.askID == "q-one" && source.nativeAskGrant(for: last, in: "otto") != nil)
    }

    @Test func anotherChatAnsweringLaterGrantsNothingForTheOldCard() async throws {
        let gateway = FlowGateway([Fixture.plain])
        gateway.set(own: "demo-session-root")
        let source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-one")
        // The same request now answers for a third id: not this chat any more.
        gateway.set(own: "demo-session-other")
        await source.refreshAsks("otto")
        #expect(await source.answerNativeAsk(target, reply: .option("Loop")) != .answered)
        #expect(gateway.posts.isEmpty)
    }

    @Test func aGatewayThatLearnsTheRouteShowsItsCardsAgainByItself() async throws {
        // The server before an update: no such route. Nothing is shown, and nothing is asked in a fast loop.
        let gateway = FlowGateway([Fixture.plain])
        gateway.set(refusal: ("feature_unavailable", 501))
        let source = source(gateway, idle: .milliseconds(20), refusalRetry: .milliseconds(400))
        defer { source.close("otto") }
        await source.refreshAsks("otto")
        try await Task.sleep(for: .milliseconds(200))
        #expect(!source.messages(in: "otto").contains { $0.askID != nil })
        #expect(gateway.reads <= 2, "a refused route is not asked about in a loop: \(gateway.reads)")
        // The server is updated. Nobody touches the watch.
        gateway.set(refusal: nil)
        let shown = try await wait(source, "the card after the update") { $0.contains { $0.askID == "q-one" } }
        let card = try #require(shown.first { $0.askID == "q-one" })
        #expect(source.nativeAskGrant(for: card, in: "otto") != nil)
    }

    @Test func comingToTheFrontAsksARefusedGatewayAtOnce() async throws {
        let gateway = FlowGateway([Fixture.plain])
        gateway.set(refusal: ("plugin_disabled", 403))
        let source = source(gateway)   // the slow retry is minutes away
        defer { source.close("otto") }
        await source.refreshAsks("otto")
        try await Task.sleep(for: .milliseconds(100))
        #expect(!source.messages(in: "otto").contains { $0.askID != nil })
        // Nothing about a refusal is written into the chat (the chat itself still works).
        #expect(!source.messages(in: "otto").contains { $0.id == "watch-chat-unavailable" })
        let before = gateway.reads
        try await Task.sleep(for: .milliseconds(100))
        #expect(gateway.reads == before)
        // Access is given back, and the person raises the wrist.
        gateway.set(refusal: nil)
        source.resumed()
        _ = try await wait(source, "the card after coming to the front") { $0.contains { $0.askID == "q-one" } }
        // Still refused when the wrist is raised: the card goes, and one question was asked, not a burst.
        gateway.set(refusal: ("plugin_disabled", 403))
        let asked = gateway.reads
        source.resumed()
        _ = try await wait(source, "refused again") { !$0.contains { $0.askID != nil } }
        try await Task.sleep(for: .milliseconds(100))
        let after = gateway.reads
        #expect(after > asked)
        try await Task.sleep(for: .milliseconds(150))
        #expect(gateway.reads == after)
    }
}
