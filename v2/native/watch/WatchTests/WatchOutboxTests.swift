import Foundation
import Testing
@testable import HermesWatch

// Words never disappear (#1149): what was typed or dictated stays in its own bot's chat until it is sent, and a retry
// never sends twice. Made-up data only.

private let nextSession = "20260101_090000_bb0002"

@MainActor private final class ScriptedRelay: WatchRelay {
    var sent: [WatchRelayMessage] = []
    var failure: WatchRelayError?
    /// The iPhone has the message and has not answered yet.
    var held = false
    func send(_ message: WatchRelayMessage) async throws {
        sent.append(message)
        while held { try? await Task.sleep(for: .milliseconds(5)) }
        if let failure { throw failure }
    }
}

@MainActor private struct Rig {
    let gateway = CacheStubGateway()
    let relay = ScriptedRelay()
    let defaults = UserDefaults(suiteName: "WatchOutboxTests-\(UUID().uuidString)")!

    init() { gateway.set(cacheMessagesPath, cachePage(1...4)) }

    func store(cache: WatchChatCache? = nil) -> WatchStore {
        WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults,
                   live: { account in
                       let source = LiveWatchConversationSource(account: account, relay: relay, fetch: gateway.fetch, cache: cache)
                       source.isActive = { true }
                       source.pollInterval = .milliseconds(20)
                       source.askInterval = .seconds(60)
                       source.idleRefresh = .seconds(60)
                       source.replyTimeout = .milliseconds(100)
                       // Each source asks the gateway for itself (the app's cache is shared).
                       source.stream.capabilities = WatchCapabilityCache()
                       source.stream.sendRetryDelay = .milliseconds(5)
                       return source
                   })
    }

    func opened(_ account: WatchAccount = cacheAccount()) async -> WatchStore {
        let store = store()
        store.take(WatchHandoff(current: account.id, accounts: [account]))
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        return store
    }
}

private func handoff(_ account: WatchAccount) -> WatchHandoff { WatchHandoff(current: account.id, accounts: [account]) }
private let moved = [WatchRosterBot(profile: "otto", name: "Otto", session: nextSession)]

@Suite("Watch: words are never lost") @MainActor struct WatchOutboxTests {
    private func bubble(_ store: WatchStore, _ text: String) -> WatchMessage? {
        store.messages(in: "otto").first { $0.text == text && $0.isUser }
    }

    private func uncertain(_ rig: Rig, id: String = "watch-auto-0001", profile: String = "otto",
                           gateway: String = "acct-1") -> String {
        var box = WatchOutbox.load(rig.defaults)
        box.add(WatchUnsent(id: id, gateway: gateway, url: cacheAccount().url, profile: profile,
                           session: cacheSession, text: "Same words", state: .unknown, maybeSent: true))
        box.save(rig.defaults)
        return id
    }

    private func arrived(_ id: String, phone: Bool = false, session: String = cacheSession) -> Data {
        try! JSONSerialization.data(withJSONObject: ["session_id": session, "messages": [
            ["id": 5, "role": "user", "content": "Same words",
             "display_metadata": ["submission_id": phone ? WatchSubmission.phone(id) : WatchSubmission.gateway(id)]]
        ], "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": 1]])
    }

    @Test func openingLooksForTheExactIdAndNotTheSameWordsSentTwice() async {
        let rig = Rig()
        let first = uncertain(rig)
        let second = uncertain(rig, id: "watch-auto-0002")
        rig.gateway.set(cacheMessagesPath, arrived(second))
        let store = await rig.opened()
        await cacheEventually { store.unsent(second) == nil }
        #expect(store.unsent(second) == nil)
        #expect(store.unsent(first)?.state == .unknown)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func returningToTheFrontLooksAgainWithoutResending() async {
        let rig = Rig()
        let id = uncertain(rig)
        let store = await rig.opened()
        rig.gateway.set(cacheMessagesPath, arrived(id))
        store.resumed()
        await cacheEventually { store.unsent(id) == nil }
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func aFreshChatPageClearsOnlyAnExactSubmissionId() async throws {
        let rig = Rig()
        let id = uncertain(rig)
        let store = await rig.opened()
        rig.gateway.set(cacheMessagesPath, arrived(id, phone: true))
        _ = try await (store.source as! LiveWatchConversationSource).fullPage("otto")
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func anotherChatOrGatewayWithTheSameSessionNeverClearsAnEntry() async {
        let rig = Rig()
        let otherChat = uncertain(rig, profile: "ivy")
        let otherGateway = uncertain(rig, id: "watch-auto-0002", gateway: "acct-2")
        rig.gateway.set(cacheMessagesPath, arrived(otherGateway))
        let store = rig.store()
        store.take(WatchHandoff(current: "acct-1", accounts: both))
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        rig.gateway.set(cacheMessagesPath, arrived(otherChat))
        store.resumed()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(store.unsent(otherChat) != nil)
        #expect(store.unsent(otherGateway) != nil)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func aFailedAutomaticLookKeepsTheUnknownOutcomeAndWords() async {
        let rig = Rig()
        let id = uncertain(rig)
        let store = await rig.opened()
        rig.gateway.set(cacheMessagesPath, Data(), 500)
        store.resumed()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(store.unsent(id)?.state == .unknown)
        #expect(store.unsent(id)?.text == "Same words")
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func signOutDuringALookCannotRestoreOrClearAnotherOwnersWords() async {
        let rig = Rig()
        let id = uncertain(rig)
        let store = await rig.opened()
        rig.gateway.hold(true)
        let before = rig.gateway.count(prefix: cacheMessagesPath)
        store.resumed()
        await cacheEventually { rig.gateway.count(prefix: cacheMessagesPath) > before }
        store.take(WatchHandoff(current: nil, accounts: []))
        rig.gateway.set(cacheMessagesPath, arrived(id))
        rig.gateway.hold(false)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(store.unsent(id) == nil)
        #expect(WatchOutbox.load(rig.defaults).items.isEmpty)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func aLatePhoneConfirmationAfterReplacementWaitsForItsOwnChatRead() async {
        let rig = Rig()
        rig.relay.held = true
        let store = await rig.opened()
        let id = store.post("Same words", in: "otto")
        await cacheEventually { rig.relay.sent.count == 1 }
        store.take(WatchHandoff(current: "acct-2", accounts: both))
        await cacheEventually { store.unsent(id)?.state == .unknown }
        rig.relay.held = false
        try? await Task.sleep(for: .milliseconds(100))
        #expect(store.unsent(id) != nil)
        rig.gateway.set(cacheMessagesPath, arrived(id, phone: true))
        store.take(WatchHandoff(current: "acct-1", accounts: both))
        store.open("otto")
        await cacheEventually { store.unsent(id) == nil }
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.count == 1)
    }

    @Test func overlappingLooksAndATapShareOneBoundedRead() async {
        let rig = Rig()
        let id = uncertain(rig)
        let store = await rig.opened()
        try? await Task.sleep(for: .milliseconds(100))
        let before = rig.gateway.count(prefix: cacheMessagesPath)
        rig.gateway.hold(true)
        store.lookForUnsent(in: "otto")
        await cacheEventually { rig.gateway.count(prefix: cacheMessagesPath) == before + 1 }
        store.lookForUnsent(in: "otto")
        store.lookForUnsent(in: "otto")
        #expect(await store.retry(id) == .checked)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.gateway.count(prefix: cacheMessagesPath) == before + 1)
        #expect(store.unsent(id)?.state == .unknown)
        rig.gateway.hold(false)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(rig.gateway.count(prefix: cacheMessagesPath) == before + 1)
        #expect(store.unsent(id)?.state == .unknown)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func sameWordsWithoutAnIdNeverSettleAnAutomaticLook() async {
        let rig = Rig()
        let id = uncertain(rig)
        rig.gateway.set(cacheMessagesPath, Data(#"{"messages":[{"id":9,"role":"user","content":"Same words"}]}"#.utf8))
        let store = await rig.opened()
        store.resumed()
        try? await Task.sleep(for: .milliseconds(150))
        #expect(store.unsent(id)?.state == .unknown)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func anOldSessionIsCheckedAsItselfNeverAsTheCurrentChat() async {
        let rig = Rig()
        let id = uncertain(rig)
        var box = WatchOutbox.load(rig.defaults)
        box.update(id) { $0.session = nextSession }
        box.save(rig.defaults)
        rig.gateway.set(cacheMessagesPath, arrived(id))
        let store = await rig.opened()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(store.unsent(id) != nil)
        rig.gateway.set("/api/sessions/\(nextSession)/messages", arrived(id, session: nextSession))
        store.resumed()
        await cacheEventually { store.unsent(id) == nil }
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func wordsThatCouldNotBeSentStayAsABubbleAfterLeavingTheChat() async {
        let rig = Rig()
        rig.relay.failure = .phoneAway
        let store = await rig.opened()
        store.post("Water the fern", in: "otto")
        await cacheEventually { bubble(store, "Water the fern")?.delivery == .failed }
        #expect(bubble(store, "Water the fern")?.delivery == .failed)
        store.close("otto")
        store.open("otto")
        #expect(bubble(store, "Water the fern")?.delivery == .failed)
    }

    @Test func aRetryCarriesTheSameIdAndTheBubbleGoesWhenItIsSent() async throws {
        let rig = Rig()
        rig.relay.failure = .phoneAway
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { bubble(store, "Water the fern")?.delivery == .failed && store.state(in: "otto") == .idle }
        rig.relay.failure = nil
        #expect(await store.retry(id) == .started)
        await cacheEventually { store.unsent(id) == nil }
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.map(\.id) == [id, id])
        #expect(rig.relay.sent.map(\.session) == [cacheSession, cacheSession])
    }

    @Test func anUnknownOutcomeIsCheckedBeforeAnotherSendIsOffered() async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        rig.relay.failure = nil
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id)?.state == .notFound)
        #expect(rig.relay.sent.count == 1)
        #expect(await store.retry(id) == .started)
        await cacheEventually { store.unsent(id) == nil }
        #expect(rig.relay.sent.map(\.id) == [id, id])
    }

    @Test func anUnknownOutcomeThatDidArriveIsNotSentAgain() async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Message 5", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        rig.gateway.set(cacheMessagesPath, arrived(id))
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.count == 1)
    }

    @Test func theSameWordsSaidEarlierDoNotCountAsArrived() async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Message 3", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id)?.state == .notFound)
    }

    @Test func wordsForAConversationThatMovedOnAreSentOnlyAfterAsking() async {
        let rig = Rig()
        rig.gateway.set("/api/sessions/\(nextSession)/messages", cachePage(101...102, session: nextSession))
        let store = await rig.opened()
        let owner = store.voiceOwner(in: "otto")
        store.take(handoff(cacheAccount(bots: moved)))
        let id = store.post("Water the fern", in: "otto", owner: owner)
        await cacheEventually { store.history(in: "otto") == .complete }
        #expect(store.unsent(id)?.state == .failed)
        #expect(await store.retry(id) == .askMoved)
        #expect(rig.relay.sent.isEmpty)
        #expect(await store.retry(id, moved: true) == .started)
        await cacheEventually { store.unsent(id) == nil }
        #expect(rig.relay.sent.map(\.session) == [nextSession])
    }

    @Test func wordsTypedWhileTheBotIsBusyWaitInTheChat() async {
        let rig = Rig()
        let store = await rig.opened()
        store.startReply(to: "First", in: "otto")
        let id = store.post("Water the fern", in: "otto")
        #expect(store.unsent(id)?.state == .failed)
        #expect(bubble(store, "Water the fern") != nil)
    }

    @Test func anotherPersonOrBotNeverSeesTheWords() async {
        let rig = Rig()
        rig.relay.failure = .phoneAway
        let store = await rig.opened()
        store.post("Water the fern", in: "otto")
        await cacheEventually { bubble(store, "Water the fern")?.delivery == .failed }
        store.close("otto")
        store.open("nova")
        #expect(!store.messages(in: "nova").contains { $0.text == "Water the fern" })
        store.close("nova")
        store.take(handoff(cacheAccount(id: "acct-2")))
        store.open("otto")
        #expect(bubble(store, "Water the fern") == nil)
    }

    @Test func wordsSurviveARelaunchAndASendCutShortIsUnknown() async {
        let rig = Rig()
        rig.gateway.hold(false)
        let store = await rig.opened()
        let id = store.hold("Water the fern", in: "otto")
        store.markSending(id)
        let again = await rig.opened()
        #expect(again.unsent(id)?.text == "Water the fern")
        #expect(again.unsent(id)?.state == .unknown)
    }

    @Test func aSendThatMayBeAtTheGatewayIsNeverRepeatedThroughTheIPhone() async {
        let rig = Rig()
        let posts = WatchEventsWire.messagesPath(session: cacheSession)
        rig.gateway.set(WatchEventsWire.capabilitiesPath,
                        Data(#"{"ok":true,"api":1,"authority":true,"features":{"send":true,"events_poll":true,"events_sse":true},"limits":{"wait_max":25.0}}"#.utf8))
        rig.gateway.set(posts, Data(), 500)
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown }
        #expect(store.unsent(id)?.road == .gateway)
        // Relaunched, and the gateway no longer offers the send: the iPhone must not be asked instead.
        rig.gateway.set(WatchEventsWire.capabilitiesPath, Data(), 404)
        let again = await rig.opened()
        #expect(await again.retry(id) == .checked)
        #expect(await again.retry(id) == .started)
        await cacheEventually { again.unsent(id)?.state == .unknown }
        #expect(again.unsent(id)?.state == .unknown)
        #expect(rig.relay.sent.isEmpty)
    }

    // No entry stays on "Sending…": every way a send can lose its watcher ends in a state a tap can act on.

    private var both: [WatchAccount] { [cacheAccount(), cacheAccount(id: "acct-2")] }

    @Test func aSendCancelledBeforeItStartedDoesNotStaySending() async {
        let rig = Rig()
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        #expect(store.unsent(id)?.state == .sending)
        // The source is replaced before the send's task ran.
        store.take(WatchHandoff(current: "acct-2", accounts: both))
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id)?.state == .unknown)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test func aSourceReplacedWhileTheIPhoneHasTheWordsDoesNotLeaveThemSending() async {
        let rig = Rig()
        rig.relay.held = true
        defer { rig.relay.held = false }
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { rig.relay.sent.count == 1 }
        store.take(WatchHandoff(current: "acct-2", accounts: both))
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id)?.state == .unknown)
    }

    @Test func aChatClosedAtOnceDoesNotLeaveItsWordsSending() async {
        let rig = Rig()
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        store.close("otto")
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id)?.state != .sending)
    }

    @Test func wordsTheIPhoneConfirmedAfterTheChatWasLeftAreNotKeptAsUnsent() async {
        let rig = Rig()
        rig.relay.held = true
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { rig.relay.sent.count == 1 }
        store.close("otto")
        store.open("nova")
        rig.relay.held = false
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id) == nil)
    }

    @Test func aSendInAnotherChatEndsBothSends() async {
        let rig = Rig()
        rig.relay.held = true
        let store = await rig.opened()
        let first = store.post("Water the fern", in: "otto")
        await cacheEventually { rig.relay.sent.count == 1 }
        store.close("otto")
        store.open("nova")
        let second = store.post("Feed the cat", in: "nova")
        rig.relay.held = false
        await cacheEventually { store.unsent(first)?.state != .sending && store.unsent(second)?.state != .sending }
        #expect(store.unsent(first)?.state != .sending)
        #expect(store.unsent(second)?.state != .sending)
    }

    @Test func aBubbleStopsSayingWaitingOnceNothingWaits() async {
        let rig = Rig()
        let store = await rig.opened()
        let id = store.hold("Water the fern", in: "otto")
        store.markWaiting(id)
        #expect(bubble(store, "Water the fern")?.delivery == .failed)
    }

    @Test func removingOneGatewayRemovesOnlyItsWordsFromTheDefaults() async {
        let rig = Rig()
        let store = await rig.opened()
        store.hold("Water the fern", in: "otto")
        store.take(WatchHandoff(current: "acct-2", accounts: both))
        #expect(rig.defaults.data(forKey: WatchOutbox.key) != nil)
        store.take(handoff(cacheAccount(id: "acct-2")))
        #expect(rig.defaults.data(forKey: WatchOutbox.key) == nil)
    }

    @Test func anIPhoneThatCannotReadItsSignInsDoesNotCostAnyWords() async {
        let rig = Rig()
        let store = await rig.opened()
        let id = store.hold("Water the fern", in: "otto")
        var unread = WatchHandoff(current: nil, accounts: [])
        unread.accountsUnread = true
        store.take(unread)
        #expect(store.unsent(id)?.text == "Water the fern")
        // The next handoff the iPhone could read, with nobody signed in: a real sign-out.
        store.take(WatchHandoff(current: nil, accounts: []))
        #expect(store.unsent(id) == nil)
    }

    @Test func unsentWordsOutliveAChangeOfTheSnapshotVersion() async throws {
        let rig = Rig()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WatchOutboxTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // The chat as an older build kept it: the next build drops the file, never the person's words.
        var history = WatchHistory()
        _ = history.takeLatest(WatchHistoryPage(messages: [WatchMessage(id: "row-1", isUser: true, text: "Old row")], rows: 1,
                                                session: cacheSession))
        var snapshot = try #require(WatchChatSnapshot(history, gateway: cacheAccount().id, profile: "otto", botSession: cacheSession))
        snapshot.version = WatchChatSnapshot.version - 1
        let old = WatchChatCache(folder: folder, delay: .zero)
        await old.save(snapshot)
        await old.flush()
        let first = rig.store()
        first.take(handoff(cacheAccount()))
        let id = first.hold("Water the fern", in: "otto", owner: nil)
        let cache = WatchChatCache(folder: folder, delay: .zero)
        let again = rig.store(cache: cache)
        again.take(handoff(cacheAccount()))
        again.open("otto")
        await cacheEventually { again.history(in: "otto") != .loading }
        #expect(again.unsent(id)?.text == "Water the fern")
        #expect(bubble(again, "Water the fern") != nil)
    }

    @Test func typedWordsNeverTravelAsAnAnswerAndStayAboveTheWaitingCard() async {
        let rig = Rig()
        let asks = WatchDemoLiveAsks.question.replacingOccurrences(of: "demo-scout", with: cacheSession)
        rig.gateway.set(WatchAsksWire.path, Data(asks.utf8))
        let store = await rig.opened()
        await cacheEventually { store.messages(in: "otto").contains { $0.askID != nil } }
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(rig.gateway.count(prefix: WatchAsksWire.path + "/") == 0)
        #expect(WatchChatView.transcriptOrder(store.messages(in: "otto")).last?.askID != nil)
    }

    /// A chat's page whose one row of the person's carries the id it was submitted with, its words changed on the way.
    private func page(submission: String) -> Data {
        let rows: [[String: Any]] = [["id": 9, "role": "user", "content": "Water the fern, please",
                                      "display_metadata": ["submission_id": submission]]]
        return try! JSONSerialization.data(withJSONObject: ["session_id": cacheSession, "messages": rows,
            "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": 1]])
    }

    @Test(arguments: ["hq-watch:", "hq-share-watch-"]) func aSendIsFoundByItsIdAndNotSentAgain(prefix: String) async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        rig.relay.failure = nil
        rig.gateway.set(cacheMessagesPath, page(submission: prefix + id))
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.count == 1)
    }

    @Test func aMessageNotFoundBeforeIsLookedForAgainBeforeItIsRepeated() async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        rig.relay.failure = nil
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id)?.state == .notFound)
        // It arrived after all (it was queued); the person taps "send again" much later.
        rig.gateway.set(cacheMessagesPath, page(submission: "hq-watch:" + id))
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id) == nil)
        #expect(rig.relay.sent.count == 1)
    }

    @Test func anotherMessagesIdIsNotThisOne() async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        rig.gateway.set(cacheMessagesPath, page(submission: "hq-watch:watch-someone-else"))
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id)?.state == .notFound)
    }

    /// A gateway that takes a watch's send itself.
    private func offersSend(_ rig: Rig) {
        rig.gateway.set(WatchEventsWire.capabilitiesPath,
                        Data(#"{"ok":true,"api":1,"authority":true,"features":{"send":true,"events_poll":true,"events_sse":true},"limits":{"wait_max":25.0}}"#.utf8))
    }

    private var posts: String { WatchEventsWire.messagesPath(session: cacheSession) }

    @Test(arguments: [200, 202], ["{}", #"{"ok":true,"admission_id":"","status":"terminal"}"#])
    func anAmbiguousSuccessObjectKeepsTheWordsAndTheSameRoad(status: Int, body: String) async {
        let rig = Rig()
        offersSend(rig)
        rig.gateway.set(posts, Data(body.utf8), status)
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id)?.state == .unknown)
        #expect(store.unsent(id)?.road == .gateway)
        #expect(rig.relay.sent.isEmpty)
    }

    @Test(arguments: ["", "<html>Unavailable</html>", "{}"])
    func aFirstOpaque503NeverSwitchesToThePhone(_ body: String) async {
        let rig = Rig()
        offersSend(rig)
        rig.gateway.set(posts, Data(body.utf8), 503)
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id)?.state == .unknown)
        #expect(store.unsent(id)?.road == .gateway)
        #expect(rig.relay.sent.isEmpty)
    }

    // Review finding 1: a POST that may have been admitted, then a refusal, in one try.
    @Test(arguments: [(0, 404), (500, 503), (0, 401), (502, 400)]) func aLostAnswerThenARefusalNeverGoesThroughTheIPhone(lost: Int, then: Int) async {
        let rig = Rig()
        offersSend(rig)
        rig.gateway.first(posts, [lost, then])
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id)?.state == .unknown)
        #expect(store.unsent(id)?.road == .gateway)
        #expect(rig.relay.sent.isEmpty)
    }

    // 401, and a 403 that is not the plugin's: the watch's sign-in ran out, the iPhone's may not have.
    @Test(arguments: [[404], [429, 404], [401], [429, 401], [403]]) func anUnsupportedRouteOrAnExpiredSignInStillGoesThroughTheIPhone(answers: [Int]) async {
        let rig = Rig()
        offersSend(rig)
        rig.gateway.first(posts, answers)
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id) == nil }
        #expect(rig.relay.sent.map(\.id) == [id])
    }

    @Test(arguments: [[400], [413], [429, 409]]) func anExplicitSendRefusalKeepsTheWordsInsteadOfSwitchingRoads(answers: [Int]) async {
        let rig = Rig()
        offersSend(rig)
        rig.gateway.first(posts, answers)
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .failed }
        #expect(store.unsent(id)?.text == "Water the fern")
        #expect(store.unsent(id)?.state == .failed)
        #expect(rig.relay.sent.isEmpty)
    }

    // Review finding 2: "maybe sent" before any road was taken, then a try that takes one.
    @Test func aRoadTakenByAnEntryThatMayHaveArrivedIsRecorded() async {
        let rig = Rig()
        let first = await rig.opened()
        let id = first.hold("Water the fern", in: "otto")
        first.markSending(id)
        offersSend(rig)
        rig.gateway.set(posts, Data(), 500)
        let store = await rig.opened()
        #expect(store.unsent(id)?.road == nil)
        #expect(await store.retry(id) == .checked)
        #expect(await store.retry(id) == .started)
        await cacheEventually { store.unsent(id)?.state == .unknown }
        #expect(store.unsent(id)?.road == .gateway)
        rig.gateway.set(WatchEventsWire.capabilitiesPath, Data(), 404)
        let again = await rig.opened()
        #expect(await again.retry(id) == .checked)
        #expect(await again.retry(id) == .started)
        await cacheEventually { again.unsent(id)?.state != .sending }
        #expect(rig.relay.sent.isEmpty)
    }

    // Review finding 3: the same words under another message's id are another message.
    @Test func theSameWordsUnderAnotherIdAreAnotherMessage() async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Water the fern, please", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        rig.gateway.set(cacheMessagesPath, page(submission: "hq-watch:watch-someone-else"))
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id)?.state == .notFound)
    }

    private func entry(_ n: Int, _ state: WatchDelivery = .failed) -> WatchUnsent {
        WatchUnsent(id: "watch-\(n)", gateway: "acct-1", url: "https://hermes.example.com", profile: "otto",
                    session: cacheSession, text: "Note \(n)", state: state)
    }

    // Review finding 4.
    @Test func aFullOutboxRefusesTheNewEntryWithoutEvictingAnyOldWords() {
        var box = WatchOutbox()
        for n in 1...51 { box.add(entry(n, n == 1 ? .sending : .failed)) }
        #expect(box.items.count == 51)
        for n in 52...201 { box.add(entry(n)) }
        #expect(box.items.count == 200)
        #expect(box["watch-1"] != nil)
        #expect(box["watch-2"] != nil)
        #expect(box["watch-201"] == nil)
    }

    @Test func aFullOutboxShowsTheExistingNotSentWordsAndNeverSendsTheRejectedEntry() async {
        let rig = Rig()
        var box = WatchOutbox()
        for n in 1...WatchOutbox.cap { box.add(entry(n)) }
        box.save(rig.defaults)
        let store = await rig.opened()
        let id = store.post("One more note", in: "otto")
        await cacheEventually { store.unsent(id)?.state != .sending }
        #expect(store.unsent(id) == nil)
        #expect(WatchOutbox.load(rig.defaults).items == box.items)
        #expect(store.messages(in: "otto").contains { $0.note && $0.text == WatchDictation.notSentNotice })
        #expect(rig.relay.sent.isEmpty)
    }

    // Review finding 5.
    @Test func oneUnreadableEntryDoesNotEmptyTheOutbox() throws {
        let rig = Rig()
        var box = WatchOutbox()
        box.add(entry(1))
        box.add(entry(2))
        box.save(rig.defaults)
        let data = try #require(rig.defaults.data(forKey: WatchOutbox.key))
        var saved = try #require(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        saved[0]["state"] = "from-a-newer-build"
        rig.defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: WatchOutbox.key)
        #expect(WatchOutbox.load(rig.defaults).items.map(\.id) == ["watch-2"])
    }

    @Test func twoQuickTapsSendOnce() async {
        let rig = Rig()
        rig.relay.failure = .phoneAway
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .failed && store.state(in: "otto") == .idle }
        rig.relay.failure = nil
        rig.relay.held = true
        #expect(await store.retry(id) == .started)
        #expect(await store.retry(id) == .checked)
        rig.relay.held = false
        await cacheEventually { store.unsent(id) == nil }
        #expect(rig.relay.sent.count == 2)
    }

    @Test func aTapDuringTheLookDoesNothing() async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        rig.gateway.hold(true)
        let look = Task { await store.retry(id) }
        await cacheEventually { store.unsent(id)?.state == .sending }
        #expect(await store.retry(id) == .checked)
        #expect(store.unsent(id)?.state == .sending)
        rig.gateway.hold(false)
        #expect(await look.value == .checked)
        #expect(store.unsent(id)?.state == .notFound)
        #expect(rig.relay.sent.count == 1)
    }

    @Test(arguments: [false, true]) func theGatewaySwitchedDuringTheLookChangesAndSendsNothing(moved: Bool) async {
        let rig = Rig()
        rig.relay.failure = .unconfirmed
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .unknown && store.state(in: "otto") == .idle }
        #expect(await store.retry(id) == .checked)
        rig.relay.failure = nil
        let other = cacheAccount(id: "acct-2", bots: [WatchRosterBot(profile: "otto", name: "Otto", session: nextSession)])
        rig.gateway.hold(true)
        let look = Task { await store.retry(id, moved: moved) }
        await cacheEventually { store.unsent(id)?.state == .sending }
        store.take(WatchHandoff(current: "acct-2", accounts: [cacheAccount(), other]))
        rig.gateway.hold(false)
        #expect(await look.value == .checked)
        #expect(store.unsent(id)?.session == cacheSession)
        #expect(store.unsent(id)?.state != .sending)
        #expect(rig.relay.sent.count == 1)
    }

    @Test func signingOutForgetsTheWords() async {
        let rig = Rig()
        rig.relay.failure = .phoneAway
        let store = await rig.opened()
        let id = store.post("Water the fern", in: "otto")
        await cacheEventually { store.unsent(id)?.state == .failed }
        store.take(WatchHandoff(current: nil, accounts: []))
        #expect(store.unsent(id) == nil)
    }
}
