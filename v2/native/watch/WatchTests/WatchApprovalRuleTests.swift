import Foundation
import Testing
@testable import HermesWatch

// The rule for an approval on the watch: one card in the chat with the request's own words; a tap shows the request
// and its decisions and nothing else; afterwards the same card says what was decided. No word names another device.
// A made-up gateway in the plugin's own format (hermes-hq-push/watch_api.py). Invented data only.

nonisolated private enum Approve {
    static let command = "cd /tmp/demo && rm -rf ./build && make build"
    static let why = "Recursive delete in the project folder"
    static let all = ["once", "session", "always", "deny"]
    static let before = "I need to clear the old build first."
    static let trail = "Which trail should I plan?"
    static var question: [String: Any] {
        ["id": "q-one", "kind": "question", "question": trail, "choices": ["Loop", "Ridge"], "multi_select": false, "allows_text": true]
    }

    /// The chat's stored rows: the person's words and the bot's. `asking`: the bot's row also asks the question.
    /// `done`: the turn went on. A stored row never says anything about an approval.
    static func rows(asking: Bool = false, done: Bool = false) -> [[String: Any]] {
        var bot: [String: Any] = ["id": 4, "role": "assistant", "content": before]
        if asking {
            let arguments = String(decoding: try! JSONSerialization.data(withJSONObject: ["questions": [["question": trail, "choices": ["Loop", "Ridge"]]]]), as: UTF8.self)
            bot["tool_calls"] = [["id": "call-1", "type": "function", "function": ["name": "clarify", "arguments": arguments]]]
        }
        var rows: [[String: Any]] = [["id": 3, "role": "user", "content": "Tidy the build"], bot]
        if done { rows.append(["id": 5, "role": "assistant", "content": "Done."]) }
        return rows
    }

    static func row(_ id: String = "a-one", command: String = Approve.command, why: String = Approve.why,
                    choices: [String] = Approve.all, whole: Bool = true, edit: Bool = false) -> [String: Any] {
        ["id": id, "kind": "approval", "command": command, "whole_command": whole, "description": why,
         "summary": String(command.prefix(80)), "choices": choices, "edit": edit]
    }

    static func ask(_ row: [String: Any]) throws -> WatchAsk { try #require(WatchAsksWire.ask(row)) }

    /// What the watch must not allow, each as the gateway lists it.
    static func limited() throws -> [(String, WatchAsk)] {
        let long = String(("printf '%s\\n' " + (1...900).map { "'trail note \($0)'" }.joined(separator: " ")).prefix(8_000))
        var schedule = row("a-cut", command: "<cronjob_manage> (schedule \"Trail weather\")",
                           why: String(repeating: "Check the trail weather. ", count: 50).prefix(1_000).description)
        schedule["approval_kind"] = "schedule"
        var named = row("a-jobs", command: "<cronjob_manage> (schedule \"Trail weather\")", why: "Schedule these 2 jobs.", choices: ["once", "deny"])
        named["approval_kind"] = "schedule"
        named["jobs"] = [["index": 1, "name": "Trail weather"], ["index": 2, "name": "Pack list"]]
        var counted = named
        counted["jobs"] = 2
        var versioned = try ask(row("a-versioned"))
        versioned.generation = 2
        return [("cut command", try ask(row("a-long", command: long, whole: false))),
                ("cut schedule card", try ask(schedule)),
                ("several jobs, named", try ask(named)),
                ("several jobs, counted", try ask(counted)),
                ("file edit", try ask(row("a-edit", command: "write notes.md", why: "Edit the trail notes", choices: ["once", "deny"], edit: true))),
                ("no command", try ask(row("a-empty", command: ""))),
                ("versioned", versioned)]
    }
}

private func clean(_ words: [String], _ what: String) {
    for text in words {
        let lower = text.lowercased()
        #expect(!lower.contains("iphone") && !lower.contains("phone") && !lower.contains("handoff"), "\(what): \(text)")
    }
}

@Suite("Watch approvals: no word names another device") struct WatchApprovalWordsTests {
    @Test func everyFixedWordOfAnApprovalIsFreeOfTheWordIPhone() {
        clean(WatchApprovalWords.all, "fixed words")
        #expect(WatchApprovalWords.all.allSatisfy { !$0.isEmpty })
        // The decisions' own words are among them, for a command and for anything else.
        for choice in WatchApprovalChoice.allCases {
            for title in [choice.buttonTitle, choice.watchTitle(command: true), choice.watchTitle(command: false)] {
                #expect(WatchApprovalWords.all.contains(title), "\(title)")
            }
        }
    }

    @Test func whatMayNotBeApprovedHereSaysSoInOneShortSentenceAndNeverOffersAnAllow() throws {
        let limited = try Approve.limited()
        #expect(limited.count == 7)
        for (name, ask) in limited {
            let sentence = try #require(ask.limit?.sentence ?? ask.decisionNote, "\(name)")
            clean([sentence], name)
            #expect(sentence.hasSuffix("can't be approved here."), "\(name): \(sentence)")
            #expect(sentence.count <= 80 && !sentence.contains("\n") && sentence.filter { $0 == "." }.count == 1, "\(name): \(sentence)")
            #expect(WatchApprovalWords.all.contains(sentence), "\(name): \(sentence)")
            // Never an allow, of any kind. Deny where the gateway offers it and the watch could before.
            #expect(ask.decisions.allSatisfy { $0 == .reject }, "\(name)")
            for allow in [WatchApprovalChoice.runOnce, .allowForChat, .alwaysAllow] {
                #expect(WatchAskReply.decision(allow).body(for: ask) == nil, "\(name)")
            }
        }
        // That a command or a request is not shown whole is said, never hidden.
        #expect(limited[0].1.decisionNote?.contains("too long to show whole") == true && limited[0].1.decisions == [.reject])
        #expect(limited[1].1.decisionNote?.contains("too long to show whole") == true && limited[1].1.decisions == [.reject])
        #expect(limited[2].1.decisions == [.reject] && limited[3].1.decisions == [.reject])
        // A file edit, a request without a command and a versioned row take no decision at all here, as before.
        #expect(limited[4].1.decisions.isEmpty && limited[5].1.decisions.isEmpty && limited[6].1.decisions.isEmpty)
        // A whole command keeps every decision the gateway offers, in the order the screen shows them.
        let whole = try Approve.ask(Approve.row())
        #expect(whole.limit == nil && whole.decisionNote == nil && whole.decisions == [.runOnce, .reject, .allowForChat, .alwaysAllow])
    }

    @Test func theCardIsTheRequestThenWhatBecameOfItAndNothingElse() throws {
        let ask = try Approve.ask(Approve.row()), live = ask.message()
        var words: [String] = []
        let waiting = WatchApprovalFace(live)
        #expect(waiting.words == Approve.why && waiting.command == Approve.command && waiting.outcome == nil && waiting.status == nil && waiting.opens)
        #expect(waiting.accessibilityLabel == "Approval needed. \(Approve.why). \(Approve.command)" && waiting.accessibilityHint == "Opens the decisions")
        words += waiting.everyWord
        let states: [(WatchAskOutcome.State, String?, String?)] = [
            (.sending, nil, "Sending…"), (.unknown, nil, "Not sure the decision arrived. Checking…"),
            (.answered("Allowed once"), "Allowed once", nil), (.answered("Allowed for this chat"), "Allowed for this chat", nil),
            (.answered("Always allowed"), "Always allowed", nil), (.answered("Denied"), "Denied", nil),
            (.answered(""), nil, "Decided"), (.elsewhere, nil, "Decided"), (.gone, nil, "No longer waiting")]
        for (state, outcome, status) in states {
            let known = WatchAskOutcome(id: "a-one", question: Approve.why, state: state, newest: 4, anchor: "row-4", approval: true, command: Approve.command)
            for listed in [true, false] {
                let result = WatchApprovalCards.project(messages: [], live: listed ? [live] : [], outcomes: [known])
                let card = try #require(listed ? result.waiting.first : result.messages.first, "\(state)")
                let face = WatchApprovalFace(card)
                #expect(face.outcome == outcome && face.status == status && !face.opens, "\(state) listed \(listed)")
                #expect(face.words == Approve.why && face.command == Approve.command && face.accessibilityHint == nil, "\(state)")
                // The same card, by its id; once it is not listed it is no request any more and nothing can be sent for it.
                #expect(card.id == "ask-a-one" && (card.askID == nil) == !listed && card.approval == listed && !card.isCacheable, "\(state)")
                words += face.everyWord
            }
        }
        clean(words, "an approval's card")
        // The four decisions as the card names them, and only for an approval.
        #expect(WatchApprovalChoice.allCases.map { WatchAskReply.decision($0).words(for: ask) }
                == ["Allowed once", "Allowed for this chat", "Always allowed", "Denied"])
        // A command the gateway cut: the card shows its start and says so on the screen after a tap.
        let cut = try Approve.limited()[0].1.message()
        #expect(WatchApprovalFace(cut).command?.count == WatchApprovalFace.cardCommand + 1 && WatchApprovalFace(cut).command?.hasSuffix("…") == true)
        #expect(WatchApprovalFace.command(cut)?.count == 301 && WatchApprovalFace.note(cut) == WatchApprovalWords.cutCommand)
        #expect(WatchApprovalFace.note(live) == WatchApprovalWords.cantDecide)
        let edit = try Approve.limited()[4].1.message()
        #expect(WatchApprovalFace.note(edit) == WatchApprovalWords.edit)
    }

    @Test func aDecidedCardStaysWhereTheRequestStood() {
        let rows = [WatchMessage(id: "row-3", isUser: true, text: "Tidy the build"),
                    WatchMessage(id: "row-4", isUser: false, text: Approve.before),
                    WatchMessage(id: "row-5", isUser: false, text: "Done.")]
        func ids(_ outcomes: [WatchAskOutcome]) -> [String] { WatchApprovalCards.project(messages: rows, live: [], outcomes: outcomes).messages.map(\.id) }
        let outcome = WatchAskOutcome(id: "a-one", question: Approve.why, state: .answered("Denied"), newest: 4, anchor: "row-4",
                                      approval: true, command: Approve.command, anchorWords: Approve.before)
        #expect(ids([outcome]) == ["row-3", "row-4", "ask-a-one", "row-5"])
        // The message it followed was still arriving then and is a stored row now: after the newer row with its words.
        var moved = outcome; moved.anchor = "live-1"; moved.newest = 3
        #expect(ids([moved]) == ["row-3", "row-4", "ask-a-one", "row-5"])
        // Neither is found: after the last row the watch had then.
        var lost = moved; lost.anchorWords = "Something else"
        #expect(ids([lost]) == ["row-3", "ask-a-one", "row-4", "row-5"])
        // Two requests that stood in the same place: two cards, in the order they were decided, unless the watch knows
        // the order they were listed in: then in that order, whichever was decided first.
        var second = outcome; second.id = "a-two"; second.state = .answered("Allowed once")
        #expect(ids([outcome, second]) == ["row-3", "row-4", "ask-a-one", "ask-a-two", "row-5"])
        second.after = ["a-one"]
        #expect(ids([second, outcome]) == ["row-3", "row-4", "ask-a-one", "ask-a-two", "row-5"])
        // While the first still waits at the end of the chat, the decided second stays below it.
        let first = WatchMessage(id: "ask-a-one", isUser: false, text: Approve.why, approval: true, command: Approve.command, askID: "a-one")
        let both = WatchApprovalCards.project(messages: Array(rows.prefix(2)), live: [first], outcomes: [second])
        #expect(both.messages.map(\.id) == ["row-3", "row-4"] && both.waiting.map(\.id) == ["ask-a-one", "ask-a-two"])
        #expect(both.waiting.first?.askID == "a-one" && both.waiting.last?.askID == nil && both.waiting.last?.decided?.answer == "Allowed once")
        // Once the chat went on below the place it stood in, it is a card of the past, above the newer words.
        let later = WatchApprovalCards.project(messages: rows, live: [first], outcomes: [second])
        #expect(later.messages.map(\.id) == ["row-3", "row-4", "ask-a-two", "row-5"] && later.waiting.map(\.id) == ["ask-a-one"])
        // A question's outcome never draws an approval's card, nor an approval's a question's.
        let question = WatchAskOutcome(id: "q-one", question: Approve.trail, state: .answered("Ridge"), newest: 4, anchor: "row-4")
        #expect(ids([question]) == ["row-3", "row-4", "row-5"])
        #expect(WatchQuestionCards.project(stored: rows, outcomes: [outcome]).messages.map(\.id) == ["row-3", "row-4", "row-5"])
    }
}

@MainActor private struct ApproveRelay: WatchRelay { func send(_ message: WatchRelayMessage) async throws {} }

/// A made-up gateway: lists what waits, takes one answer per request and notes where each one went.
nonisolated private final class ApproveGateway: @unchecked Sendable {
    enum Post { case answer, hold, lose, refuse, gone, already }
    private let lock = NSLock()
    private var asks: [[String: Any]]
    private var history: [[String: Any]]
    private var post = Post.answer
    private var log: [String] = []

    init(asks: [[String: Any]], history: [[String: Any]] = Approve.rows()) { self.asks = asks; self.history = history }
    func set(asks: [[String: Any]]) { lock.withLock { self.asks = asks } }
    func set(history: [[String: Any]]) { lock.withLock { self.history = history } }
    func set(post: Post) { lock.withLock { self.post = post } }
    /// Everything that left the watch for a request: "<request id> <body>".
    var sent: [String] { lock.withLock { log } }
    static func line(_ id: String, _ body: [String: String]) -> String {
        id + " " + body.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ",")
    }

    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            func json(_ object: [String: Any], _ status: Int = 200) -> (Data, Int) {
                ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), status)
            }
            let path = request.url?.path ?? ""
            if request.httpMethod == "POST" {
                let id = String(path.dropFirst((WatchAsksWire.path + "/").count))
                let body = (request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]) ?? [:]
                self.lock.withLock { self.log.append(Self.line(id, body)) }
                while self.lock.withLock({ self.post == .hold }) { try await Task.sleep(for: .milliseconds(5)) }
                if self.lock.withLock({ self.post == .lose }) { throw URLError(.networkConnectionLost) }
                if self.lock.withLock({ self.post == .refuse }) { return json(["ok": false, "error": "invalid_params"], 400) }
                if self.lock.withLock({ self.post == .gone }) { return json(["ok": false, "error": "ask_gone"], 410) }
                if self.lock.withLock({ self.post == .already }) { return json(["ok": false, "error": "already_answered"], 409) }
                return self.lock.withLock {
                    guard let index = self.asks.firstIndex(where: { $0["id"] as? String == id }) else { return json(["ok": false, "error": "ask_gone"], 410) }
                    let kind = self.asks[index]["kind"] as? String ?? ""
                    self.asks.remove(at: index)
                    return json(["ok": true, "status": "resolved", "id": id, "kind": kind])
                }
            }
            return self.lock.withLock {
                switch path {
                case WatchEventsWire.capabilitiesPath:
                    return json(["ok": true, "authority": true, "features": ["questions": true, "approvals": true]])
                case WatchAsksWire.path: return json(["ok": true, "session_id": "demo-session", "working": true, "asks": self.asks])
                case "/api/auth/me": return json(["user": "demo"])
                default:
                    return json(["messages": self.history, "session_id": "demo-session",
                                 "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": self.history.count]])
                }
            }
        }
    }
}

@Suite("Watch approvals: from the list to the decided card") @MainActor struct WatchApprovalLiveTests {
    private func source(_ gateway: ApproveGateway, attention: Bool = false) -> LiveWatchConversationSource {
        var bot = WatchRosterBot(profile: "otto", name: "Otto", session: "demo-session")
        if attention { bot.attention = true; bot.attentionSession = "demo-session"; bot.attentionObservedAt = Date().timeIntervalSince1970 }
        var account = WatchAccount(id: "account-a", label: "Demo", url: "https://example.com", bearer: "demo-token", bots: [bot])
        account.reviewBinding = "00000000-0000-0000-0000-000000000001"
        let source = LiveWatchConversationSource(account: account, relay: ApproveRelay(), fetch: gateway.fetch)
        source.asksIdle = .seconds(300); source.askInterval = .seconds(300); source.idleRefresh = .seconds(300)
        source.asksRefusalRetry = .seconds(300)
        source.isActive = { true }; source.haptic = { _ in }
        source.open("otto")
        return source
    }

    /// Polls what the chat shows until `done`. On every reading: no stub that names another device, and never two
    /// cards for one request.
    private func wait(_ source: LiveWatchConversationSource, _ what: String,
                      until done: @MainActor ([WatchMessage]) -> Bool) async throws -> [WatchMessage] {
        for _ in 0..<400 {
            let shown = source.messages(in: "otto")
            #expect(!shown.contains { $0.id.hasPrefix("attention-") }, "\(what): a stub beside the card")
            #expect(Set(shown.map(\.id)).count == shown.count, "\(what): \(shown.map(\.id))")
            if done(shown) { return shown }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("never reached: \(what)")
        throw NSError(domain: "watch-approval-rule", code: 1)
    }

    /// The chat once its history and every one of `ids` are there.
    private func listed(_ source: LiveWatchConversationSource, _ ids: [String]) async throws -> [WatchMessage] {
        try await wait(source, "the cards") { shown in ids.allSatisfy { id in shown.contains { $0.askID == id } } && shown.contains { $0.id == "row-4" } }
    }

    private func grant(_ source: LiveWatchConversationSource, _ id: String) throws -> WatchNativeAskGrant {
        let card = try #require(source.messages(in: "otto").first { $0.askID == id })
        return try #require(source.nativeAskGrant(for: card, in: "otto"))
    }

    private func card(_ shown: [WatchMessage], _ id: String) -> WatchMessage? { shown.first { $0.id == "ask-" + id } }

    /// Decides or answers request `id` with a permission taken now from its card on screen.
    private func send(_ source: LiveWatchConversationSource, _ id: String, _ reply: WatchAskReply) async throws -> WatchNativeAskResult {
        let permission = try grant(source, id)
        return await source.answerNativeAsk(permission, reply: reply)
    }

    @Test func theCardSaysWhatWasDecidedOnlyOnceTheGatewayConfirmedIt() async throws {
        let decisions: [(WatchApprovalChoice, String, String)] = [(.runOnce, "once", "Allowed once"), (.allowForChat, "session", "Allowed for this chat"),
                                                                   (.alwaysAllow, "always", "Always allowed"), (.reject, "deny", "Denied")]
        for (choice, wire, words) in decisions {
            // The phone says something waits in this chat: that word never stands beside the approval's own card.
            let gateway = ApproveGateway(asks: [Approve.row()]), source = source(gateway, attention: true)
            defer { source.close("otto") }
            var shown = try await listed(source, ["a-one"])
            let first = try #require(shown.last)
            #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one"] && WatchApprovalFace(first).opens)
            let grant = try grant(source, "a-one")
            gateway.set(post: .hold)
            let sending = Task { await source.answerNativeAsk(grant, reply: .decision(choice)) }
            // On its way: the card says so, names no decision and takes no tap.
            shown = try await wait(source, "sending") { $0.last?.decided != nil }
            let onItsWay = try #require(shown.last)
            #expect(onItsWay.decided == WatchAskedItem(question: Approve.why, status: WatchApprovalWords.sending), "\(choice)")
            #expect(!WatchApprovalFace(onItsWay).opens && source.nativeAskGrant(for: onItsWay, in: "otto") == nil && shown.count == 3)
            gateway.set(post: .answer)
            #expect(await sending.value == .answered)
            // At once, before any other reading: the same card in the same place, with the decision.
            shown = source.messages(in: "otto")
            let decided = try #require(shown.last)
            #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one"] && gateway.sent == ["a-one choice=\(wire)"], "\(choice)")
            #expect(decided.decided == WatchAskedItem(question: Approve.why, answer: words) && decided.command == Approve.command, "\(choice)")
            #expect(decided.askID == nil && !decided.approval && !decided.isCacheable && source.nativeAskGrant(for: decided, in: "otto") == nil)
            // The turn goes on: the card stays where the request stood.
            gateway.set(history: Approve.rows(done: true))
            source.resumed()
            shown = try await wait(source, "the next words") { $0.contains { $0.id == "row-5" } }
            #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one", "row-5"] && card(shown, "a-one")?.decided?.answer == words)
            // The used permission sends nothing more.
            #expect(await source.answerNativeAsk(grant, reply: .decision(choice)) != .answered)
            #expect(gateway.sent.count == 1)
        }
    }

    @Test func anApprovalThatLeftTheListSaysNoLongerWaitingAndNamesNoDecision() async throws {
        let gateway = ApproveGateway(asks: [Approve.row()]), source = source(gateway)
        defer { source.close("otto") }
        _ = try await listed(source, ["a-one"])
        // Decided elsewhere, timed out, or the turn stopped: the watch cannot tell which.
        gateway.set(asks: [])
        await source.refreshAsks("otto")
        var shown = source.messages(in: "otto")
        #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one"])
        #expect(shown.last?.decided == WatchAskedItem(question: Approve.why, status: "No longer waiting") && shown.last?.askID == nil)
        #expect(gateway.sent.isEmpty)
        // Listed again under the same id: it waits again and takes a decision.
        gateway.set(asks: [Approve.row()])
        await source.refreshAsks("otto")
        shown = source.messages(in: "otto")
        #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one"] && shown.last?.askID == "a-one" && shown.last?.decided == nil)
        #expect(try await send(source, "a-one", .decision(.reject)) == .answered)
        #expect(gateway.sent == ["a-one choice=deny"] && source.messages(in: "otto").last?.decided?.answer == "Denied")
    }

    @Test func aDecisionOfUnknownFateIsSaidSoAndNeverSentAgainByItself() async throws {
        let gateway = ApproveGateway(asks: [Approve.row()]), source = source(gateway)
        defer { source.close("otto") }
        _ = try await listed(source, ["a-one"])
        let grant = try grant(source, "a-one")
        gateway.set(post: .lose)
        #expect(await source.answerNativeAsk(grant, reply: .decision(.runOnce)) == .unavailable)
        var shown = source.messages(in: "otto")
        let unknown = try #require(shown.last)
        #expect(unknown.decided == WatchAskedItem(question: Approve.why, status: WatchApprovalWords.unknown) && shown.count == 3)
        #expect(source.nativeAnswerUnknown(grant) && source.nativeAskGrant(for: unknown, in: "otto") == nil)
        // The connection is back. Nothing goes again by itself, whatever is tried with the old permission.
        gateway.set(post: .answer)
        #expect(await source.answerNativeAsk(grant, reply: .decision(.runOnce)) == .unavailable)
        #expect(gateway.sent == ["a-one choice=once"])
        // The next reading no longer lists it. Whether the decision arrived is not known: the card claims none.
        gateway.set(asks: [])
        await source.refreshAsks("otto")
        shown = source.messages(in: "otto")
        #expect(shown.last?.decided == WatchAskedItem(question: Approve.why, status: "No longer waiting") && shown.map(\.id) == ["row-3", "row-4", "ask-a-one"])
        #expect(gateway.sent.count == 1)
    }

    @Test func aDecisionThatDidNotArriveLeavesTheRequestWaitingForThePerson() async throws {
        let gateway = ApproveGateway(asks: [Approve.row()]), source = source(gateway)
        defer { source.close("otto") }
        _ = try await listed(source, ["a-one"])
        gateway.set(post: .lose)
        #expect(try await send(source, "a-one", .decision(.runOnce)) == .unavailable)
        // A reading that left after the loss still lists the request: the decision did not arrive. The card waits
        // again; the watch sent nothing by itself.
        gateway.set(post: .answer)
        await source.refreshAsks("otto")
        let shown = source.messages(in: "otto")
        #expect(shown.last?.askID == "a-one" && shown.last?.decided == nil && gateway.sent == ["a-one choice=once"])
        // Only the person decides again, on the same request.
        #expect(try await send(source, "a-one", .decision(.reject)) == .answered)
        #expect(gateway.sent == ["a-one choice=once", "a-one choice=deny"] && source.messages(in: "otto").last?.decided?.answer == "Denied")
    }

    @Test func theGatewaysOwnWordIsSaidAsItIsAndNeverAsThisWatchsDecision() async throws {
        let ends: [(ApproveGateway.Post, String)] = [(.already, "Decided"), (.gone, "No longer waiting")]
        for (post, status) in ends {
            let gateway = ApproveGateway(asks: [Approve.row()]), source = source(gateway)
            defer { source.close("otto") }
            _ = try await listed(source, ["a-one"])
            gateway.set(post: post)
            #expect(try await send(source, "a-one", .decision(.runOnce)) == .settledElsewhere)
            let shown = source.messages(in: "otto")
            #expect(shown.last?.decided == WatchAskedItem(question: Approve.why, status: status) && shown.last?.askID == nil, "\(post)")
            #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one"] && gateway.sent.count == 1)
        }
        // A clear no: nothing was done, the request keeps waiting, and this watch sends nothing more for it.
        let gateway = ApproveGateway(asks: [Approve.row()]), source = source(gateway)
        defer { source.close("otto") }
        _ = try await listed(source, ["a-one"])
        let grant = try grant(source, "a-one")
        gateway.set(post: .refuse)
        #expect(await source.answerNativeAsk(grant, reply: .decision(.runOnce)) == .refused)
        let refused = try #require(source.messages(in: "otto").last)
        #expect(refused.askID == "a-one" && refused.decided == nil && source.nativeAskGrant(for: refused, in: "otto") == nil)
        gateway.set(post: .answer)
        #expect(await source.answerNativeAsk(grant, reply: .decision(.runOnce)) == .unavailable)
        #expect(gateway.sent.count == 1)
    }

    @Test func twoRequestsForTheSameCommandAreTwoCardsAndEachDecisionGoesToItsOwn() async throws {
        let gateway = ApproveGateway(asks: [Approve.row("a-one"), Approve.row("a-two")]), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await listed(source, ["a-one", "a-two"])
        #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one", "ask-a-two"])
        #expect(card(shown, "a-one")?.command == card(shown, "a-two")?.command && card(shown, "a-one")?.text == card(shown, "a-two")?.text)
        let first = try grant(source, "a-one"), second = try grant(source, "a-two")
        #expect(first.ask.id == "a-one" && second.ask.id == "a-two" && first.incarnation != second.incarnation)
        // The second is denied. The first still waits, untouched.
        #expect(await source.answerNativeAsk(second, reply: .decision(.reject)) == .answered)
        shown = source.messages(in: "otto")
        #expect(gateway.sent == ["a-two choice=deny"])
        #expect(card(shown, "a-two")?.decided == WatchAskedItem(question: Approve.why, answer: "Denied") && card(shown, "a-two")?.askID == nil)
        #expect(card(shown, "a-one")?.askID == "a-one" && card(shown, "a-one")?.decided == nil && shown.count == 4)
        // No card changed places: the decided one stays below the one that still waits, in the list and as drawn.
        #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one", "ask-a-two"])
        #expect(WatchChatView.transcriptOrder(shown).map(\.id) == ["row-3", "row-4", "ask-a-one", "ask-a-two"])
        // The second request's permission is used up, and it is never one for the first.
        #expect(await source.answerNativeAsk(second, reply: .decision(.runOnce)) != .answered)
        #expect(gateway.sent.count == 1)
        #expect(try await send(source, "a-one", .decision(.runOnce)) == .answered)
        shown = source.messages(in: "otto")
        #expect(gateway.sent == ["a-two choice=deny", "a-one choice=once"])
        #expect(card(shown, "a-one")?.decided?.answer == "Allowed once" && card(shown, "a-two")?.decided?.answer == "Denied")
        #expect(shown.filter { $0.decided != nil }.count == 2 && !shown.contains { $0.askID != nil } && shown.count == 4)
        #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one", "ask-a-two"])
        // The turn goes on: both stay where they stood, in the same order.
        gateway.set(history: Approve.rows(done: true))
        source.resumed()
        shown = try await wait(source, "the next words") { $0.contains { $0.id == "row-5" } }
        #expect(shown.map(\.id) == ["row-3", "row-4", "ask-a-one", "ask-a-two", "row-5"])
        #expect(WatchChatView.transcriptOrder(shown).map(\.id) == ["row-3", "row-4", "ask-a-one", "ask-a-two", "row-5"])
        // What the chat adds below a card that waits (words not sent yet) is drawn above it, and above a decided card
        // that stands below it.
        let waits = WatchMessage(id: "ask-a-one", isUser: false, text: Approve.why, approval: true, command: Approve.command, askID: "a-one")
        var done = WatchMessage(id: "ask-a-two", isUser: false, text: Approve.why, command: Approve.command)
        done.decided = WatchAskedItem(question: Approve.why, answer: "Denied")
        let typed = WatchMessage(id: "local-1", isUser: true, text: "And the logs")
        #expect(WatchChatView.transcriptOrder([waits, done, typed]).map(\.id) == ["local-1", "ask-a-one", "ask-a-two"])
        #expect(WatchChatView.transcriptOrder([done, typed, waits]).map(\.id) == ["ask-a-two", "local-1", "ask-a-one"])
    }

    @Test func twoDifferentRequestsWaitingAtOnceAreDecidedOneByOne() async throws {
        let other = Approve.row("a-two", command: "git push --force origin trail-notes", why: "Force push to a shared branch")
        let gateway = ApproveGateway(asks: [Approve.row("a-one"), other]), source = source(gateway)
        defer { source.close("otto") }
        _ = try await listed(source, ["a-one", "a-two"])
        // Both are on their way at once: each card says so for itself.
        gateway.set(post: .hold)
        let first = try grant(source, "a-one"), second = try grant(source, "a-two")
        let one = Task { await source.answerNativeAsk(first, reply: .decision(.allowForChat)) }
        let two = Task { await source.answerNativeAsk(second, reply: .decision(.reject)) }
        var shown = try await wait(source, "both sending") { $0.filter { $0.decided?.status == WatchApprovalWords.sending }.count == 2 }
        #expect(shown.filter { $0.decided != nil }.map(\.id) == ["ask-a-one", "ask-a-two"])
        gateway.set(post: .answer)
        #expect(await one.value == .answered)
        #expect(await two.value == .answered)
        shown = source.messages(in: "otto")
        #expect(Set(gateway.sent) == ["a-one choice=session", "a-two choice=deny"] && gateway.sent.count == 2)
        let allowed = try #require(card(shown, "a-one")), denied = try #require(card(shown, "a-two"))
        #expect(allowed.decided == WatchAskedItem(question: Approve.why, answer: "Allowed for this chat") && allowed.command == Approve.command)
        #expect(denied.decided == WatchAskedItem(question: "Force push to a shared branch", answer: "Denied")
                && denied.command == "git push --force origin trail-notes")
    }

    @Test func anApprovalBesideAQuestionEachTakesOnlyItsOwnAnswer() async throws {
        let gateway = ApproveGateway(asks: [Approve.row(), Approve.question], history: Approve.rows(asking: true)), source = source(gateway)
        defer { source.close("otto") }
        var shown = try await listed(source, ["a-one", "q-one"])
        // Two cards and nothing else beside them.
        #expect(shown.compactMap(\.askID) == ["a-one", "q-one"] && shown.filter { $0.askID == nil }.map(\.id) == ["row-3", "row-4"])
        let approval = try grant(source, "a-one"), question = try grant(source, "q-one")
        // Neither takes the other's kind of answer: nothing leaves the watch for it.
        #expect(await source.answerNativeAsk(question, reply: .decision(.runOnce)) == .unavailable)
        #expect(await source.answerNativeAsk(approval, reply: .option("Ridge")) == .unavailable)
        #expect(gateway.sent.isEmpty)
        let ridge = ApproveGateway.line("q-one", try #require(WatchAskReply.option("Ridge").body(for: question.ask)))
        #expect(try await send(source, "q-one", .option("Ridge")) == .answered)
        shown = source.messages(in: "otto")
        #expect(gateway.sent == [ridge])
        // The question's card has its answer; the approval still waits and nothing was decided for it.
        #expect(shown.contains { $0.asked == [WatchAskedItem(question: Approve.trail, answer: "Ridge")] })
        #expect(shown.first { $0.askID == "a-one" }?.decided == nil && !shown.contains { $0.decided != nil })
        #expect(try await send(source, "a-one", .decision(.allowForChat)) == .answered)
        shown = source.messages(in: "otto")
        #expect(gateway.sent == [ridge, "a-one choice=session"])
        #expect(card(shown, "a-one")?.decided == WatchAskedItem(question: Approve.why, answer: "Allowed for this chat"))
        #expect(shown.filter { $0.asked != nil }.count == 1 && shown.contains { $0.asked == [WatchAskedItem(question: Approve.trail, answer: "Ridge")] })
        #expect(shown.filter { $0.decided != nil }.count == 1 && !shown.contains { $0.askID != nil })
    }

    @Test func whatMayNotBeApprovedHereTakesADenyAndNothingElse() async throws {
        let long = String(repeating: "x", count: 8_000)
        let gateway = ApproveGateway(asks: [Approve.row("a-long", command: long, whole: false),
                                            Approve.row("a-edit", command: "write notes.md", why: "Edit the trail notes", choices: ["once", "deny"], edit: true)])
        let source = source(gateway)
        defer { source.close("otto") }
        let shown = try await listed(source, ["a-long", "a-edit"])
        // A change to a file: no decision at all, and one short sentence in their place.
        let edit = try #require(card(shown, "a-edit"))
        #expect(source.nativeAskGrant(for: edit, in: "otto") == nil && WatchApprovalFace.note(edit) == "A change to a file can't be approved here.")
        // A command the gateway cut: Reject, and never a way to allow it.
        let cut = try grant(source, "a-long")
        #expect(cut.ask.decisions == [.reject] && cut.ask.decisionNote == "This command is too long to show whole, so it can't be approved here.")
        for allow in [WatchApprovalChoice.runOnce, .allowForChat, .alwaysAllow] {
            #expect(await source.answerNativeAsk(cut, reply: .decision(allow)) == .unavailable)
        }
        #expect(gateway.sent.isEmpty)
        #expect(await source.answerNativeAsk(cut, reply: .decision(.reject)) == .answered)
        #expect(gateway.sent == ["a-long choice=deny"] && card(source.messages(in: "otto"), "a-long")?.decided?.answer == "Denied")
    }

    @Test func afterARelaunchNothingOfADecidedApprovalIsLeft() async throws {
        // The chat's history stores nothing about an approval, and the watch keeps what it knows in memory only.
        let gateway = ApproveGateway(asks: [Approve.row()]), first = source(gateway)
        _ = try await listed(first, ["a-one"])
        #expect(try await send(first, "a-one", .decision(.runOnce)) == .answered)
        #expect(first.messages(in: "otto").map(\.id) == ["row-3", "row-4", "ask-a-one"])
        first.close("otto")
        gateway.set(history: Approve.rows(done: true))
        let again = source(gateway)
        defer { again.close("otto") }
        let shown = try await wait(again, "the history") { $0.contains { $0.id == "row-5" } }
        #expect(shown.map(\.id) == ["row-3", "row-4", "row-5"])
    }
}
