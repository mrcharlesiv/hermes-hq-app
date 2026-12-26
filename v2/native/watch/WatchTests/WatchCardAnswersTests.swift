import Foundation
import Testing
@testable import HermesWatch

// A made-up gateway in the plugin's own format: hermes-hq-plugins 0dbf200, hermes-hq-push/watch_api.py
// (`ask_view`, `_ask_answer_in`, `answer_ask`). Invented data only.

@MainActor private struct CardRelay: WatchRelay { func send(_ message: WatchRelayMessage) async throws {} }

nonisolated private final class CardGateway: @unchecked Sendable {
    enum Capability { case yes, authorityOff, unreachable, gatewayError }
    private let lock = NSLock()
    private var rows: [[String: Any]]
    private var capability = Capability.yes
    private var postFails = false
    private var log: [URLRequest] = []

    init(_ rows: [[String: Any]]) { self.rows = rows }

    func set(capability: Capability) { lock.withLock { self.capability = capability } }
    func set(postFails: Bool) { lock.withLock { self.postFails = postFails } }
    var posts: [URLRequest] { lock.withLock { log.filter { $0.httpMethod == "POST" } } }
    var bodies: [[String: String]] {
        posts.compactMap { ($0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: String] }
    }

    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            let (rows, capability, postFails) = self.lock.withLock { self.log.append(request); return (self.rows, self.capability, self.postFails) }
            func json(_ object: [String: Any], _ status: Int = 200) -> (Data, Int) {
                ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), status)
            }
            func refusal(_ error: String, _ status: Int) -> (Data, Int) { json(["ok": false, "error": error], status) }
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST" {
                if postFails { throw URLError(.networkConnectionLost) }
                let id = String(path.dropFirst((WatchAsksWire.path + "/").count))
                guard let body = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any],
                      body.count == 1, Set(body.keys).isSubset(of: ["answer", "choice", "decision"]) else { return refusal("invalid_params", 400) }
                guard let row = rows.first(where: { $0["id"] as? String == id }) else { return refusal("ask_gone", 410) }
                if let answer = body["answer"] {
                    guard let text = answer as? String else { return refusal("invalid_params", 400) }
                    guard text.unicodeScalars.count <= 16_000 else { return refusal("text_too_long", 413) }
                    guard row["kind"] as? String == "question" else { return refusal("wrong_kind", 400) }
                } else {
                    guard let choice = body["choice"] as? String, ["once", "session", "always", "deny"].contains(choice) else { return refusal("invalid_choice", 400) }
                    guard row["kind"] as? String == "approval" else { return refusal("wrong_kind", 400) }
                    guard (row["choices"] as? [String] ?? []).contains(choice) else { return refusal("invalid_choice", 400) }
                    if choice != "deny", row["whole_command"] as? Bool == false { return refusal("command_too_long", 422) }
                    // Hermes refuses an allow of a card that lists jobs when the answer names none (062877be89).
                    if choice != "deny", row["_jobs"] != nil { return refusal("invalid_params", 400) }
                }
                self.lock.withLock { self.rows.removeAll { $0["id"] as? String == id } }
                return json(["ok": true, "status": "resolved", "id": id, "kind": row["kind"] as? String ?? ""])
            }
            switch path {
            case WatchEventsWire.capabilitiesPath:
                switch capability {
                case .yes: return json(["ok": true, "authority": true, "features": ["questions": true, "approvals": true]])
                case .authorityOff: return json(["ok": true, "authority": false, "features": ["questions": false, "approvals": false]])
                case .unreachable: throw URLError(.notConnectedToInternet)
                case .gatewayError: return (Data("bad gateway".utf8), 502)
                }
            case WatchAsksWire.path:
                let shown = rows.map { row in row.filter { !$0.key.hasPrefix("_") } }
                return json(["ok": true, "session_id": "demo-session", "working": true, "asks": shown])
            case "/api/auth/me": return json(["user": "demo"])
            default: return json(["messages": [], "session_id": "demo-session", "pagination": ["returned": 0]])
            }
        }
    }
}

private enum Rows {
    static let single: [String: Any] = ["id": "q-one", "kind": "question", "question": "Which trail should I plan?",
                                        "choices": ["Loop", "Ridge"], "multi_select": false, "allows_text": true]
    static let open: [String: Any] = ["id": "q-open", "kind": "question", "question": "What should the note say?",
                                      "choices": [String](), "multi_select": false, "allows_text": true]
    static let several: [String: Any] = ["id": "q-multi", "kind": "question", "question": "Which days suit you?",
                                         "choices": ["Monday", "Wednesday", "Friday"], "multi_select": true, "allows_text": true]
    static func approval(_ choices: [String] = ["once", "session", "always", "deny"], command: String = "printf 'demo\\n'",
                         whole: Bool = true, edit: Bool = false) -> [String: Any] {
        ["id": "a-one", "kind": "approval", "command": command, "whole_command": whole, "description": "Print a demo",
         "summary": "printf 'demo\\n'", "choices": choices, "edit": edit]
    }
}

@Suite("Watch cards: what the wrist may answer") struct WatchAskReplyTests {
    private func ask(_ row: [String: Any]) throws -> WatchAsk { try #require(WatchAsksWire.ask(row)) }

    @Test func aListedChoiceIsSentAsListedAndNothingElseIs() throws {
        let ask = try ask(Rows.single)
        #expect(WatchAskReply.option("Ridge").body(for: ask) == ["answer": "Ridge"])
        #expect(WatchAskReply.option("ridge").body(for: ask) == nil)
        #expect(WatchAskReply.option("").body(for: ask) == nil)
        #expect(WatchAskReply.picks(["Loop"]).body(for: ask) == nil)
        #expect(WatchAskReply.decision(.runOnce).body(for: ask) == nil)
    }

    @Test func ownWordsAreTrimmedNeverEmptyAndBounded() throws {
        let ask = try self.ask(Rows.single), open = try self.ask(Rows.open)
        #expect(WatchAskReply.ownWords("  the old mill path \n").body(for: ask) == ["answer": "the old mill path"])
        #expect(WatchAskReply.ownWords("Keep it short").body(for: open) == ["answer": "Keep it short"])
        // An empty answer is the gateway's skip: the watch never sends one.
        #expect(WatchAskReply.ownWords("").body(for: open) == nil)
        #expect(WatchAskReply.ownWords(" \n ").body(for: open) == nil)
        #expect(WatchAskReply.ownWords(String(repeating: "a", count: 16_000)).body(for: open)?["answer"]?.count == 16_000)
        #expect(WatchAskReply.ownWords(String(repeating: "a", count: 16_001)).body(for: open) == nil)
        var closed = Rows.single; closed["allows_text"] = false
        #expect(WatchAskReply.ownWords("my own").body(for: try self.ask(closed)) == nil)
        // An open question has nothing to pick.
        #expect(WatchAskReply.option("Keep it short").body(for: open) == nil)
    }

    @Test func severalPicksGoAsTheIPhoneSendsThem() throws {
        let ask = try ask(Rows.several)
        #expect(ask.multiSelect)
        #expect(WatchAskReply.picks(["Friday", "Monday"]).body(for: ask) == ["answer": #"["Monday","Friday"]"#])
        #expect(WatchAskReply.picks(["Wednesday"]).body(for: ask) == ["answer": #"["Wednesday"]"#])
        #expect(WatchAskReply.picks([]).body(for: ask) == nil)
        #expect(WatchAskReply.picks(["Monday", "Monday"]).body(for: ask) == nil)
        #expect(WatchAskReply.picks(["Monday", "Sunday"]).body(for: ask) == nil)
        // One tap never answers a question that takes several.
        #expect(WatchAskReply.option("Monday").body(for: ask) == nil)
        #expect(WatchAskReply.ownWords("Any day but Tuesday").body(for: ask) == ["answer": "Any day but Tuesday"])
    }

    @Test func aPickWithQuotesOrSlashesStaysValidJSON() throws {
        var row = Rows.several; row["choices"] = [#"The "quiet" one"#, "a/b"]
        let body = try #require(WatchAskReply.picks([#"The "quiet" one"#, "a/b"]).body(for: try ask(row)))
        let decoded = try JSONSerialization.jsonObject(with: Data(try #require(body["answer"]).utf8)) as? [String]
        #expect(decoded == [#"The "quiet" one"#, "a/b"])
    }

    @Test(arguments: [(WatchApprovalChoice.runOnce, "once"), (.allowForChat, "session"), (.alwaysAllow, "always"), (.reject, "deny")])
    func everyOfferedDecisionHasItsOwnWord(_ pair: (WatchApprovalChoice, String)) throws {
        let ask = try ask(Rows.approval())
        #expect(ask.decisions == [.runOnce, .reject, .allowForChat, .alwaysAllow])
        #expect(WatchAskReply.decision(pair.0).body(for: ask) == ["choice": pair.1])
        #expect(WatchAskReply.option("once").body(for: ask) == nil)
        #expect(WatchAskReply.ownWords("once").body(for: ask) == nil)
    }

    @Test func onlyOfferedDecisionsAreSent() throws {
        let ask = try ask(Rows.approval(["once", "deny"]))
        #expect(ask.decisions == [.runOnce, .reject])
        #expect(WatchAskReply.decision(.allowForChat).body(for: ask) == nil)
        #expect(WatchAskReply.decision(.alwaysAllow).body(for: ask) == nil)
    }

    @Test func aCommandCutShortCanOnlyBeDenied() throws {
        let ask = try ask(Rows.approval(["deny"], command: String(repeating: "x", count: 8_000), whole: false))
        #expect(ask.limit == nil)
        #expect(ask.decisions == [.reject])
        #expect(ask.decisionNote == WatchApprovalWords.cutCommand)
        #expect(WatchAskReply.decision(.reject).body(for: ask) == ["choice": "deny"])
        #expect(WatchAskReply.decision(.runOnce).body(for: ask) == nil)
        // Even if a gateway listed more for a command it cut, the watch showed only part of it.
        let wide = try self.ask(Rows.approval(command: "partial", whole: false))
        #expect(wide.decisions == [.reject])
        #expect(WatchAskReply.decision(.alwaysAllow).body(for: wide) == nil)
    }

    // The plugin cuts an approval's description at 1,000 characters without a mark (`watch_api.py`, `ask_view`). For
    // a schedule card the description is the content: at the limit it is read as cut, like a cut command.
    @Test func anApprovalWhoseDescriptionReachesTheCutCanOnlyBeDenied() throws {
        func row(_ description: String, command: String = "printf 'demo\\n'") -> [String: Any] {
            var row = Rows.approval(command: command); row["description"] = description; return row
        }
        let schedule = "<cronjob_manage> (schedule \"tidy\")"
        let cut = try ask(row(String(repeating: "d", count: 1_000), command: schedule))
        // The sentence says which part is not whole: here the request's own words, not the command.
        #expect(cut.limit == nil && cut.decisions == [.reject] && cut.decisionNote == WatchApprovalWords.cutRequest)
        #expect(WatchAskReply.decision(.reject).body(for: cut) == ["choice": "deny"])
        for choice in [WatchApprovalChoice.runOnce, .allowForChat, .alwaysAllow] {
            #expect(WatchAskReply.decision(choice).body(for: cut) == nil, "\(choice)")
        }
        #expect(cut.message().askCommandComplete == false)
        // One short of the cut: whole, every decision Hermes offers.
        let whole = try ask(row(String(repeating: "d", count: 999), command: schedule))
        #expect(whole.decisions == [.runOnce, .reject, .allowForChat, .alwaysAllow] && whole.decisionNote == nil)
        // Counted as the plugin counts (Python's len, unicode scalars): 999 boots are 999 there and 1,998 UTF-16
        // units here; 500 letters with a combining mark are 1,000 there and 500 characters here.
        #expect(try ask(row(String(repeating: "🥾", count: 999))).decisions.count == 4)
        #expect(try ask(row(String(repeating: "e\u{301}", count: 500))).decisions == [.reject])
        #expect(try ask(row(String(repeating: "d", count: 1_200))).decisions == [.reject])
    }

    @Test func whatTheWatchCannotTakeSaysSoInOneSentence() throws {
        let edit = try ask(Rows.approval(["once", "deny"], edit: true))
        #expect(edit.limit == .edit)
        #expect(edit.decisions.isEmpty)
        #expect(WatchAskReply.decision(.reject).body(for: edit) == nil)
        #expect(edit.message().askNote == WatchAskLimit.edit.sentence)

        var long = Rows.single; long["question"] = String(repeating: "q", count: 4_000)
        #expect(try ask(long).limit == .tooLong)
        var longChoice = Rows.single; longChoice["choices"] = ["Loop", String(repeating: "c", count: 400)]
        #expect(try ask(longChoice).limit == .tooLong)
        #expect(WatchAskReply.option("Loop").body(for: try ask(longChoice)) == nil)

        let unknown = try ask(["id": "x-1", "kind": "payment"])
        #expect(unknown.limit == .unknown)
        // A row of an unknown kind is drawn as a question: its sentence names no device.
        #expect(unknown.message().askNote == WatchAskLimit.unknown.questionSentence)

        var versioned = Rows.single; versioned["execution_generation"] = 4
        #expect(try ask(versioned).limit == .versioned)

        #expect(try ask(Rows.single).message().askNote == nil)
        for limit in [WatchAskLimit.edit, .tooLong, .unknown, .versioned] {
            // One short sentence that names no device, for an approval and for a question.
            #expect(limit.sentence.hasSuffix("can't be approved here.") && limit.sentence.filter { $0 == "." }.count == 1)
            #expect(!limit.sentence.contains("iPhone") && !limit.questionSentence.contains("iPhone"))
        }
    }

    @Test func aSeveralChoicesRowIsNowReadFromTheWatchList() throws {
        let body = try JSONSerialization.data(withJSONObject: ["ok": true, "session_id": "s", "working": true,
                                                                "asks": [Rows.several, Rows.open]])
        guard case .asks(let asks, _) = WatchAsksWire.listing(status: 200, body: body) else { Issue.record("no listing"); return }
        #expect(asks.map(\.source) == ["watch_asks", "watch_asks"])
        #expect(asks.map(\.multiSelect) == [true, false])
        #expect(asks.allSatisfy { $0.limit == nil })
    }
}

@Suite("Watch cards: answers from the wrist") @MainActor struct WatchCardAnswersTests {
    private func source(_ gateway: CardGateway) -> LiveWatchConversationSource {
        var account = WatchAccount(id: "account-a", label: "Demo", url: "https://example.com", bearer: "demo-token",
                                   bots: [.init(profile: "otto", name: "Otto", session: "demo-session")])
        account.reviewBinding = "00000000-0000-0000-0000-000000000001"
        let source = LiveWatchConversationSource(account: account, relay: CardRelay(), fetch: gateway.fetch)
        source.asksIdle = .seconds(300); source.askInterval = .seconds(300); source.idleRefresh = .seconds(300)
        source.isActive = { true }; source.haptic = { _ in }
        source.open("otto")
        return source
    }

    private func message(_ source: LiveWatchConversationSource, _ id: String) async throws -> WatchMessage {
        await source.refreshAsks("otto")
        for _ in 0..<200 {
            if let message = source.messages(in: "otto").first(where: { $0.askID == id }) { return message }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw NSError(domain: "missing-ask", code: 1)
    }

    private func grant(_ source: LiveWatchConversationSource, _ id: String) async throws -> WatchNativeAskGrant {
        let message = try await message(source, id)
        return try #require(source.nativeAskGrant(for: message, in: "otto"))
    }

    @Test func anOpenQuestionTakesOwnWordsOnce() async throws {
        let gateway = CardGateway([Rows.open]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-open")
        #expect(await source.answerNativeAsk(target, reply: .ownWords("  Back by six  ")) == .answered)
        #expect(await source.answerNativeAsk(target, reply: .ownWords("Back by seven")) == .unavailable)
        #expect(gateway.bodies == [["answer": "Back by six"]])
        #expect(gateway.posts.first?.url?.path == WatchAsksWire.path + "/q-open")
        #expect(!source.messages(in: "otto").contains { $0.askID == "q-open" })
    }

    @Test func ownWordsAnswerAChoiceQuestion() async throws {
        let gateway = CardGateway([Rows.single]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-one")
        #expect(await source.answerNativeAsk(target, reply: .ownWords("The old mill path")) == .answered)
        #expect(gateway.bodies == [["answer": "The old mill path"]])
    }

    @Test func theButtonsDoorNeverSendsOwnWords() async throws {
        let gateway = CardGateway([Rows.single]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-one")
        #expect(await source.answerNativeAsk(target, answer: "The old mill path") == .unavailable)
        #expect(gateway.posts.isEmpty)
        // Refused before anything was used up: the listed choice still goes.
        #expect(await source.answerNativeAsk(target, answer: "Loop") == .answered)
        #expect(gateway.bodies == [["answer": "Loop"]])
    }

    @Test func severalChoicesAreSentTogetherOnce() async throws {
        let gateway = CardGateway([Rows.several]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-multi")
        #expect(await source.answerNativeAsk(target, reply: .option("Monday")) == .unavailable)
        #expect(gateway.posts.isEmpty)
        #expect(await source.answerNativeAsk(target, reply: .picks(["Friday", "Monday"])) == .answered)
        #expect(gateway.bodies == [["answer": #"["Monday","Friday"]"#]])
    }

    @Test func allowForThisChatIsSentAsSession() async throws {
        let gateway = CardGateway([Rows.approval()]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "a-one")
        #expect(await source.answerNativeAsk(target, reply: .decision(.allowForChat)) == .answered)
        #expect(gateway.bodies == [["choice": "session"]])
    }

    @Test func aChoiceTheGatewayDidNotOfferIsNeverSent() async throws {
        let gateway = CardGateway([Rows.approval(["once", "deny"])]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "a-one")
        #expect(await source.answerNativeAsk(target, reply: .decision(.allowForChat)) == .unavailable)
        #expect(await source.answerNativeAsk(target, reply: .decision(.alwaysAllow)) == .unavailable)
        #expect(gateway.posts.isEmpty)
    }

    @Test func aLongCommandCanBeDeniedAndNothingElse() async throws {
        let row = Rows.approval(["deny"], command: String(repeating: "x", count: 8_000), whole: false)
        let gateway = CardGateway([row]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "a-one")
        #expect(await source.answerNativeAsk(target, reply: .decision(.runOnce)) == .unavailable)
        #expect(gateway.posts.isEmpty)
        #expect(await source.answerNativeAsk(target, reply: .decision(.reject)) == .answered)
        #expect(gateway.bodies == [["choice": "deny"]])
    }

    @Test func noReadingOfTheGatewaySendsNothingAndLeavesTheCardAnswerable() async throws {
        let gateway = CardGateway([Rows.single]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-one")
        for failure in [CardGateway.Capability.unreachable, .gatewayError] {
            gateway.set(capability: failure)
            #expect(await source.answerNativeAsk(target, reply: .option("Loop")) == .notSent)
        }
        #expect(gateway.posts.isEmpty)
        #expect(!source.nativeAskWasConsumed(target))
        // The connection is back and the person taps again: the same request, sent once.
        gateway.set(capability: .yes)
        #expect(await source.answerNativeAsk(target, reply: .option("Loop")) == .answered)
        #expect(await source.answerNativeAsk(target, reply: .option("Ridge")) == .unavailable)
        #expect(gateway.bodies == [["answer": "Loop"]])
    }

    @Test func aGatewayThatSaysNoIsNotAskedAgain() async throws {
        let gateway = CardGateway([Rows.single]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-one")
        gateway.set(capability: .authorityOff)
        #expect(await source.answerNativeAsk(target, reply: .option("Loop")) == .unavailable)
        gateway.set(capability: .yes)
        #expect(await source.answerNativeAsk(target, reply: .option("Loop")) == .unavailable)
        #expect(gateway.posts.isEmpty)
        let relisted = try await message(source, "q-one")
        #expect(source.nativeAskGrant(for: relisted, in: "otto") == nil)
    }

    @Test func anAnswerWithNoReplyIsNeverSentAgainByItself() async throws {
        let gateway = CardGateway([Rows.open]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-open")
        gateway.set(postFails: true)
        #expect(await source.answerNativeAsk(target, reply: .ownWords("Back by six")) == .unavailable)
        gateway.set(postFails: false)
        #expect(await source.answerNativeAsk(target, reply: .ownWords("Back by six")) == .unavailable)
        #expect(gateway.posts.count == 1)
        // Still listed by a reading that left after the loss (the gateway never took it): nothing was sent again, and
        // the person may answer on the same card.
        let relisted = try await message(source, "q-open")
        #expect(gateway.posts.count == 1)
        #expect(source.nativeAskGrant(for: relisted, in: "otto") != nil)
    }

    @Test func twoFastAnswersAreOneAnswer() async throws {
        let gateway = CardGateway([Rows.open]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "q-open")
        let first = Task { await source.answerNativeAsk(target, reply: .ownWords("One")) }
        let second = Task { await source.answerNativeAsk(target, reply: .ownWords("Two")) }
        let results = await [first.value, second.value]
        #expect(results.filter { $0 == .answered }.count == 1)
        #expect(gateway.posts.count == 1)
    }

    @Test func twoWaitsEachKeepTheirOwnAnswer() async throws {
        let gateway = CardGateway([Rows.single, Rows.approval()]), source = source(gateway)
        defer { source.close("otto") }
        let question = try await grant(source, "q-one"), approval = try await grant(source, "a-one")
        #expect(await source.answerNativeAsk(approval, reply: .option("Loop")) == .unavailable)
        #expect(await source.answerNativeAsk(question, reply: .decision(.runOnce)) == .unavailable)
        #expect(gateway.posts.isEmpty)
        #expect(await source.answerNativeAsk(approval, reply: .decision(.reject)) == .answered)
        #expect(await source.answerNativeAsk(question, reply: .option("Ridge")) == .answered)
        #expect(gateway.posts.map { $0.url?.path } == [WatchAsksWire.path + "/a-one", WatchAsksWire.path + "/q-one"])
        #expect(gateway.bodies == [["choice": "deny"], ["answer": "Ridge"]])
    }

    @Test func aJobsCardRefusedByHermesIsAskedOnceAndThenLeftToTheIPhone() async throws {
        // Plugin 0dbf200 does not say that a card lists jobs, so the watch cannot know before the gateway says no.
        var row = Rows.approval(); row["_jobs"] = 2
        let gateway = CardGateway([row]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "a-one")
        #expect(await source.answerNativeAsk(target, reply: .decision(.runOnce)) == .refused)
        #expect(await source.answerNativeAsk(target, reply: .decision(.runOnce)) == .unavailable)
        #expect(await source.answerNativeAsk(target, reply: .decision(.reject)) == .unavailable)
        #expect(gateway.posts.count == 1)
        let relisted = try await message(source, "a-one")
        #expect(source.nativeAskGrant(for: relisted, in: "otto") == nil)
    }

    @Test func aCardThatSaysItListsJobsCanOnlyBeDeniedHere() async throws {
        // A plugin that names the jobs (branch q/watch-cards): Deny on the watch, the choice of jobs on the iPhone.
        var row = Rows.approval(["once", "deny"]); row["jobs"] = [["index": 0, "name": "Trail weather"], ["index": 1, "name": "Pack list"]]
        row["_jobs"] = 2
        let gateway = CardGateway([row]), source = source(gateway)
        defer { source.close("otto") }
        let target = try await grant(source, "a-one")
        #expect(target.ask.jobs == 2)
        #expect(target.ask.decisions == [.reject])
        #expect(target.ask.decisionNote == WatchApprovalWords.jobs)
        #expect(await source.answerNativeAsk(target, reply: .decision(.runOnce)) == .unavailable)
        #expect(gateway.posts.isEmpty)
        #expect(await source.answerNativeAsk(target, reply: .decision(.reject)) == .answered)
        #expect(gateway.bodies == [["choice": "deny"]])
    }

    @Test func whatStaysOnTheIPhoneGetsNoAnswerPath() async throws {
        let gateway = CardGateway([Rows.approval(["once", "deny"], edit: true), ["id": "x-1", "kind": "payment"]])
        let source = source(gateway)
        defer { source.close("otto") }
        let edit = try await message(source, "a-one"), unknown = try await message(source, "x-1")
        #expect(source.nativeAskGrant(for: edit, in: "otto") == nil)
        #expect(source.nativeAskGrant(for: unknown, in: "otto") == nil)
        #expect(edit.askNote == WatchAskLimit.edit.sentence)
        #expect(unknown.askNote == WatchAskLimit.unknown.questionSentence)
        #expect(gateway.posts.isEmpty)
    }
}
