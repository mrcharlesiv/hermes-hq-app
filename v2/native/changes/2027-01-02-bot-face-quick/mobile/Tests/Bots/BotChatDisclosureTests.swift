import Foundation
import Testing
@testable import HermesHQNative

@MainActor struct BotChatDisclosureTests {
    private func chat(_ id: String, bot: String = "ivy", time: TimeInterval = 0) -> SessionSummary {
        SessionSummary(id: id, profile: bot, title: id, preview: nil,
                       lastActive: Date(timeIntervalSince1970: time), source: nil, unread: false, isRunning: false)
    }

    @Test func waitingAndResumedStayBesidePinsWithoutDuplicates() {
        var pin = chat("pin"), waiting = chat("waiting")
        pin.pinned = true
        waiting.status = .needsInput
        let chats = [pin, chat("other", bot: "otto", time: 90), chat("latest", time: 80), waiting, chat("resume")]
        let picked = BotChatsUnder.pick(chats, bot: "ivy", choice: .standard, resume: "resume", prioritize: true)
        #expect(picked.shown.map(\.id) == ["pin", "waiting", "resume"])
        #expect(picked.more == 1)
        let same = BotChatsUnder.pick(chats, bot: "ivy", choice: .standard, resume: "waiting", prioritize: true)
        #expect(same.shown.map(\.id) == ["pin", "waiting", "latest"])
        #expect(BotChatsUnder.pick(chats, bot: "ivy", choice: .initial).shown.isEmpty)
    }

    @Test func onlyLiveSimpleChoicesAreInline() {
        let item = ClarifyQuestion(qid: "q", question: "Which cover?", choices: ["River", "Ridge"], multiSelect: false)
        var prompt = ClarifyPrompt(id: "ask", questions: [item])
        #expect(BotQuickReply.question(prompt) == nil)
        prompt.explanation = "Two drafts are ready."
        #expect(BotQuickReply.question(prompt) == item)
        prompt.owner = "plugin"
        #expect(BotQuickReply.question(prompt) == nil)
        prompt.owner = nil
        prompt.questions[0].multiSelect = true
        #expect(BotQuickReply.question(prompt) == nil)
        prompt.questions = [item, item]
        #expect(BotQuickReply.question(prompt) == nil)
        prompt.questions = [item]
        prompt.sending = true
        #expect(BotQuickReply.question(prompt) == nil)
    }

    @Test func localAlertsAreScopedAndNeverSuppressFailure() throws {
        var state = BotTurnAlerts()
        func event(_ type: String, generation: Int = 1, payload: JSONValue = .null) -> GatewayEvent {
            GatewayEvent(type: type, sessionId: "run", payload: payload, generation: generation)
        }
        _ = state.receive(event("message.start"))
        let first = try #require(state.turns["run"])
        state.setQuiet(true, runtime: "run", turn: first.id)
        _ = state.receive(event("message.start"))
        #expect(state.turns["run"]?.id == first.id)
        let wrong = state.receive(event("message.complete", generation: 2))
        #expect(!wrong)
        let clean = state.receive(event("message.complete"))
        #expect(clean)
        _ = state.receive(event("message.start"))
        state.setQuiet(true, runtime: "run", turn: first.id)
        let later = state.receive(event("message.complete"))
        #expect(!later)
        _ = state.receive(event("message.start"))
        let third = try #require(state.turns["run"])
        state.setQuiet(true, runtime: "run", turn: third.id)
        _ = state.receive(event("tool.complete", payload: ["error": .bool(true)]))
        let failure = state.receive(event("message.complete"))
        #expect(!failure)
        for key in ["warning", "unsaved", "failure_reason"] {
            _ = state.receive(event("message.start"))
            let turn = try #require(state.turns["run"])
            state.setQuiet(true, runtime: "run", turn: turn.id)
            let flagged = state.receive(event("message.complete", payload: .object([key: .string("Did not finish")])))
            #expect(!flagged)
        }
    }
}
