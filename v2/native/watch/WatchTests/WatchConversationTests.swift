import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch demo and formatting") struct WatchConversationTests {
    @Test func preservesProseAndInlineMarkdown() {
        #expect(WatchMessageFormatter.blocks("**Hello**\n\nA long paragraph.") == [.text("**Hello**\n\nA long paragraph.")])
    }
    @Test func collapsesFencedCodeAndKeepsFollowingProse() {
        #expect(WatchMessageFormatter.blocks("Before\n```swift\nlet value = 1\n```\nAfter") == [.text("Before"), .onPhone("Code"), .text("After")])
    }
    @Test func collapsesUnfinishedStreamingFence() {
        #expect(WatchMessageFormatter.blocks("~~~\nhidden code") == [.onPhone("Code")])
    }
    @Test func collapsesTablesWithoutLosingProse() {
        #expect(WatchMessageFormatter.blocks("Intro\n| A | B |\n| :--- | ---: |\n| 1 | 2 |\n\nEnd") == [.text("Intro"), .onPhone("Table"), .text("End")])
    }
    @Test func pipesInProseAreNotTables() {
        #expect(WatchMessageFormatter.blocks("Use A | B\nnot a divider") == [.text("Use A | B\nnot a divider")])
    }
    @Test @MainActor func mainChatsAndThreadsAreSeparate() {
        let source = DemoWatchConversationSource()
        let before = source.messages(in: "atlas")
        source.send("A demo note", in: "weekend-thread")
        #expect(source.messages(in: "atlas") == before)
        #expect(source.messages(in: "weekend-thread").last?.text == "A demo note")
    }
    @Test @MainActor func sendPromotesActivityAndReadClearsBadge() {
        let source = DemoWatchConversationSource()
        source.send("Demo", in: "scout")
        #expect(source.bots.max(by: { $0.activity < $1.activity })?.id == "scout")
        source.markRead("atlas")
        #expect(source.bots.first(where: { $0.id == "atlas" })?.unread == 0)
    }
    @Test @MainActor func approvalResolvesOnceLocally() {
        let source = DemoWatchConversationSource()
        source.approve("Rejected", in: "nova")
        source.approve("Run Once", in: "nova")
        #expect(source.messages(in: "nova").first?.approval == false)
        #expect(source.messages(in: "nova").first?.text == "Demo decision: Rejected. Nothing was run.")
    }
    @Test @MainActor func approvalCardShowsOnlyFirstLineOfTheCommand() {
        let message = WatchMessage(id: "a", isUser: false, text: "?", approval: true, command: "ls   -la\n  rm -rf ./x")
        #expect(message.commandSummary == "ls -la")
        #expect(WatchMessage(id: "b", isUser: false, text: "").commandSummary == "")
        let nova = DemoWatchConversationSource().messages(in: "nova").first
        #expect(nova?.command?.contains("ls -la") == true)
    }
    @Test func approvalSheetKeepsItsDialogsAndFallsBackToTheSheet() {
        typealias P = WatchChatPresentation
        #expect(P.approvalSheet.isApprovalSheet && P.approvalOptions.isApprovalSheet && P.alwaysAllowConfirmation.isApprovalSheet)
        #expect(!P.none.isApprovalSheet && !P.phoneHint.isApprovalSheet)
        // Closing a dialog without a choice returns to the sheet; closing the sheet leaves the request pending.
        #expect(P.approvalOptions.dismissing(.approvalOptions) == .approvalSheet)
        #expect(P.alwaysAllowConfirmation.dismissing(.alwaysAllowConfirmation) == .approvalSheet)
        #expect(P.approvalSheet.dismissing(.approvalSheet) == .none)
        // A late dismissal of something no longer shown changes nothing.
        #expect(P.approvalSheet.dismissing(.approvalOptions) == .approvalSheet)
        #expect(P.none.dismissing(.alwaysAllowConfirmation) == .none)
    }
    @Test @MainActor func approvalChoicesUsePhoneWordingAndLeaveAReceipt() {
        #expect(WatchApprovalChoice.runOnce.buttonTitle == "Run")
        #expect(WatchApprovalChoice.reject.buttonTitle == "Reject")
        #expect(WatchApprovalChoice.allowForChat.buttonTitle == "Allow for This Chat")
        let store = WatchStore()
        #expect(store.pendingApproval(in: "nova") != nil)
        store.approve(.allowForChat, in: "nova")
        #expect(store.pendingApproval(in: "nova") == nil)
        #expect(store.messages(in: "nova").first?.text == "Demo decision: Allowed for This Chat. Nothing was run.")
    }
    @Test func silenceCountdownAndSpeechReset() {
        var countdown = WatchSilenceCountdown()
        countdown.apply(.silence(0.5))
        #expect(countdown.progress == 0)                          // the grace period: nothing fills
        countdown.apply(.silence(1.2))
        #expect(abs(countdown.progress - 0.5) < 0.0001)           // (1.7 - 0.7) / 2.0
        #expect(!countdown.shouldSend)
        countdown.apply(.speech(0.7))
        #expect(countdown.progress == 0)
        countdown.apply(.silence(3))
        #expect(countdown.shouldSend)
        #expect(countdown.progress == 1)
    }
    @Test func negativeSilenceDoesNotRewind() {
        var countdown = WatchSilenceCountdown()
        countdown.apply(.silence(-1))
        #expect(countdown.progress == 0)
    }
    @Test @MainActor func cancelDictationNeverSends() async throws {
        let dictation = WatchDictation()
        var sends = 0
        dictation.start(engine: DemoWatchDictationEngine()) { _ in sends += 1 }
        dictation.finish()
        dictation.cancel()
        try await Task.sleep(for: .milliseconds(1700))
        #expect(sends == 0)
        #expect(dictation.phase == .cancelled)
    }
    @Test @MainActor func manualDictationSendIsExactlyOnce() async throws {
        let dictation = WatchDictation()
        var sends: [String] = []
        dictation.start(engine: DemoWatchDictationEngine()) { sends.append($0) }
        dictation.finish()
        dictation.finish()
        try await Task.sleep(for: .milliseconds(1800))
        #expect(sends == ["Add a picnic stop to the plan."])
        #expect(dictation.phase == .sent)
    }
    @Test @MainActor func chatStateLifecycle() async throws {
        let store = WatchStore()
        #expect(store.state(in: "scout") == .idle)
        store.send("Demo request", in: "scout")
        #expect(store.state(in: "scout") == .working)
        try await Task.sleep(for: .milliseconds(3300))
        #expect(store.state(in: "scout") == .streaming)
        try await Task.sleep(for: .seconds(6))
        #expect(store.state(in: "scout") == .idle)
    }
    @Test @MainActor func pendingApprovalBlocksSendingUntilResolved() {
        let store = WatchStore()
        #expect(store.state(in: "nova") == .awaitingApproval)
        let count = store.messages(in: "nova").count
        store.send("Do not bypass approval", in: "nova")
        #expect(store.messages(in: "nova").count == count)
        store.approve("Rejected", in: "nova")
        #expect(store.state(in: "nova") == .idle)
    }
    @Test @MainActor func dictationTerminalStatesRestoreComposer() {
        #expect(WatchDictation.Phase.cancelled.showsComposer)
        #expect(WatchDictation.Phase.sent.showsComposer)
        #expect(WatchDictation.Phase.countingDown.isCapturing)
        #expect(WatchDictation.Phase.transcribing.hasBubble)
    }
    @Test @MainActor func streamingUpdatesOneReply() {
        let source = DemoWatchConversationSource()
        source.appendReply(.init(id: "reply", isUser: false, text: "One"), in: "empty-demo")
        source.appendReply(.init(id: "reply", isUser: false, text: "One two"), in: "empty-demo")
        #expect(source.messages(in: "empty-demo").count == 1)
        #expect(source.messages(in: "empty-demo").first?.text == "One two")
    }
    @Test func streamingNeverShowsUnclosedMarkers() {
        let show = WatchMessageFormatter.displayMarkdown
        #expect(show("**Demo") == "Demo")
        #expect(show("**Demo*") == "Demo")
        #expect(show("**Demo reply** and *more") == "**Demo reply** and more")
        #expect(show("Use `code") == "Use code")
        #expect(show("~~old") == "old")
        #expect(show("A __bold") == "A bold")
    }
    @Test func finishedMarkersAndPlainTextAreUntouched() {
        let show = WatchMessageFormatter.displayMarkdown
        #expect(show("**Demo reply**\n\nDone.") == "**Demo reply**\n\nDone.")
        #expect(show("*a* and `b` and ~~c~~") == "*a* and `b` and ~~c~~")
        #expect(show("snake_case_name stays") == "snake_case_name stays")
        #expect(show("* bullet\n* another") == "* bullet\n* another")
        #expect(show("`a *b` ok") == "`a *b` ok")
        #expect(show("2 * 3") == "2 * 3")
    }
    @Test func everyPrefixOfAReplyHidesRawBold() {
        let full = "**Demo reply**\n\nI have **added** your note."
        var prefix = ""
        for character in full {
            prefix.append(character)
            let shown = WatchMessageFormatter.displayMarkdown(prefix)
            #expect(shown.components(separatedBy: "**").count % 2 == 1, "odd marker count in \(prefix)")
            #expect(!shown.hasSuffix("*") || shown.hasSuffix("**"))
        }
    }
    @Test @MainActor func demoEnvironmentAndAvatars() {
        let source = DemoWatchConversationSource()
        #expect(source.environmentName == "Demo")
        #expect(WatchStore(source: source).environmentName == "Demo")
        #expect(source.bots.allSatisfy { if case .asset = $0.avatar { true } else { false } })
    }
    @Test func initialIsOnlyTheFallback() {
        let bot = WatchBot(id: "x", name: " ivy", avatar: nil, unread: 0, activity: 0)
        #expect(bot.initial == "I")
        let remote = WatchBot(id: "y", name: "Wren", avatar: .remote(URL(string: "https://example.com/wren.png")!), unread: 1, activity: 0)
        #expect(remote.avatar == .remote(URL(string: "https://example.com/wren.png")!))
    }
    @Test @MainActor func openedBotMovesToTop() {
        let store = WatchStore()
        store.markRead("scout")
        #expect(store.bots.first?.id == "scout")
    }
}
