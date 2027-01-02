import Foundation
import Testing
@testable import HermesWatch

// The bot's question card and the watch's own switches. Made-up data only.

@Suite("Watch question") struct WatchQuestionTests {
    private let question = WatchQuestion(options: ["Yes", "No"])

    @Test func aQuestionWaitsUntilOneAnswerIsPicked() {
        var phase = WatchAnswerPhase(question)
        #expect(phase == .pending)
        phase = phase.choosing("Yes")
        #expect(phase == .answering("Yes"))
        #expect(phase.chosen == "Yes")
        #expect(phase.choosing("No") == .answering("Yes"))        // a second tap changes nothing
        phase = phase.settled()
        #expect(phase == .answered("Yes"))
        #expect(phase.choosing("No") == .answered("Yes"))
        #expect(phase.settled() == .answered("Yes"))
    }

    @Test func aQuestionAnsweredElsewhereComesUpAnswered() {
        var answered = question
        answered.answer = "No"
        #expect(WatchAnswerPhase(answered) == .answered("No"))
        #expect(WatchAnswerPhase.pending.resolved("No") == .answered("No"))      // answered elsewhere while on screen
        #expect(WatchAnswerPhase.pending.resolved(nil) == .pending)
        #expect(WatchAnswerPhase.answering("Yes").resolved("Yes") == .answering("Yes"))   // keeps its own animation
    }

    @Test func ownWordsAreAnAnswerOnlyWhenTheQuestionAllowsThem() {
        #expect(question.accepts("Yes"))
        #expect(question.accepts("Maybe later"))
        #expect(!question.accepts("   "))
        var closed = question
        closed.allowsCustom = false
        #expect(closed.accepts("No"))
        #expect(!closed.accepts("Maybe later"))
    }

    @Test func theCardShowsTheQuestionsFirstLine() {
        let message = WatchMessage(id: "q", isUser: false, text: "  Which   trail?\nSecond line", question: question)
        #expect(message.questionSummary == "Which trail?")
        #expect(message.asksQuestion)
    }

    @MainActor @Test func theDemoTakesOneAnswerAndUnblocksTheChat() {
        let store = WatchStore(source: DemoWatchConversationSource(asking: true))
        #expect(store.state(in: "scout") == .awaitingAnswer)
        let id = DemoWatchConversationSource.trailQuestion.id
        let count = store.messages(in: "scout").count
        store.send("Typed over the question", in: "scout")            // blocked, as with an approval
        #expect(store.messages(in: "scout").count == count)
        #expect(store.pendingQuestion(in: "scout")?.id == id)
        #expect(store.answer("Surprise me", toQuestion: id, in: "scout"))
        #expect(!store.answer("The shorter loop", toQuestion: id, in: "scout"))   // a second answer is refused
        #expect(store.pendingQuestion(in: "scout") == nil)
        #expect(store.latestQuestion(in: "scout")?.question?.answer == "Surprise me")
        #expect(store.state(in: "scout") == .idle)
    }

    @MainActor @Test func ownWordsAnswerAndAnUnknownMessageDoesNot() {
        let store = WatchStore(source: DemoWatchConversationSource(asking: true))
        #expect(!store.answer("Yes", toQuestion: "nothing-here", in: "scout"))
        #expect(store.answer("The loop, but shorter", toQuestion: DemoWatchConversationSource.trailQuestion.id, in: "scout"))
        #expect(store.latestQuestion(in: "scout")?.question?.answer == "The loop, but shorter")
    }

    @MainActor @Test func otherDemoChatsAskNothing() {
        #expect(WatchStore().pendingQuestion(in: "scout") == nil)
        #expect(WatchStore().state(in: "scout") == .idle)
    }

    @Test func aSourceWithoutQuestionsTakesNoAnswer() {
        let source = NoGatewayWatchConversationSource()
        #expect(!source.answer("Yes", toQuestion: "q", in: "c"))
    }
}

@Suite("Watch settings") struct WatchLocalSettingsTests {
    private func defaults() throws -> (UserDefaults, String) {
        let name = "watch-settings-\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: name)), name)
    }

    @Test func inlineIsOffAndAutoSendOnUntilChanged() {
        let settings = WatchLocalSettings()
        #expect(!settings.approvals && !settings.questions && settings.autoSend)
        #expect(settings.approvalStyle == .card && settings.questionStyle == .card)
        var inline = settings
        inline.approvals = true
        #expect(inline.approvalStyle == .inline && inline.questionStyle == .card)
        inline.questions = true
        #expect(inline.questionStyle == .inline)
    }

    @Test func eachSwitchIsKeptOnTheWatch() throws {
        let (defaults, name) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(WatchLocalSettings.load(defaults) == WatchLocalSettings())
        var settings = WatchLocalSettings()
        settings.questions = true
        settings.autoSend = false
        settings.save(defaults)
        #expect(WatchLocalSettings.load(defaults) == settings)
        #expect(WatchLocalSettings.load(defaults).approvals == false)
    }

    @Test func aSaveMissingAKeyKeepsItsDefault() throws {
        let (defaults, name) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(Data(#"{"approvals":true}"#.utf8), forKey: WatchLocalSettings.defaultsKey)
        let loaded = WatchLocalSettings.load(defaults)
        #expect(loaded.approvals && !loaded.questions && loaded.autoSend)
        defaults.set(Data("not json".utf8), forKey: WatchLocalSettings.defaultsKey)
        #expect(WatchLocalSettings.load(defaults) == WatchLocalSettings())
    }

    @MainActor @Test func theStoreKeepsEachSwitchAcrossLaunches() throws {
        let (defaults, name) = try defaults()
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults)
        #expect(!store.local.approvals && !store.local.questions && store.local.autoSend)
        store.setInlineApprovals(true)
        store.setAutoSend(false)
        let again = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults)
        #expect(again.local.approvals && !again.local.questions && !again.local.autoSend)
        again.setInlineQuestions(true)
        #expect(WatchLocalSettings.load(defaults).questions)
    }
}
