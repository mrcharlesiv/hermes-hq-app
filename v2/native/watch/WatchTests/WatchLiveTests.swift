import Foundation
import Testing
@testable import HermesWatch

// Made-up gateways, sessions and messages only (example.com, tail1234).

private let base = "https://hermes.example.com"

private func account(bots: [WatchRosterBot] = [.init(profile: "otto", name: "Otto", session: "20260101_090000_aa0001")],
                     cookies: [WatchCookie] = [.init(name: "hermes_session_at", value: "cookie-1", domain: "hermes.example.com", path: "/")],
                     bearer: String? = nil, expires: Double? = nil, ssh: Bool = false) -> WatchAccount {
    WatchAccount(id: "acct-1", label: "Studio", url: base, cookies: cookies, bearer: bearer, bearerExpiresAt: expires,
                 access: nil, overSSH: ssh, bots: bots)
}

private func row(_ id: Int, _ role: String, _ content: Any) -> [String: Any] { ["id": id, "role": role, "content": content] }

private func pageData(_ rows: [[String: Any]], session: String = "20260101_090000_aa0002") -> Data {
    try! JSONSerialization.data(withJSONObject: ["session_id": session, "messages": rows,
                                                 "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": rows.count]])
}

@Suite("Watch handoff from the iPhone") struct WatchHandoffTests {
    @Test func aHandoffSurvivesTheTrip() throws {
        var handoff = WatchHandoff(current: "acct-1", accounts: [account()])
        handoff.accounts[0].access = CloudflareAccess(clientId: "id.access", clientSecret: "secret-1")
        let decoded = try #require(WatchHandoff.decode(try handoff.encoded()))
        #expect(decoded == handoff)
        #expect(decoded.active?.label == "Studio")
        #expect(decoded.active?.bots.first?.session == "20260101_090000_aa0001")
    }

    @Test func anotherVersionOrDamagedBytesAreIgnored() throws {
        var handoff = WatchHandoff(current: nil, accounts: [account()])
        handoff.version = 99
        #expect(WatchHandoff.decode(try handoff.encoded()) == nil)
        #expect(WatchHandoff.decode(Data("{".utf8)) == nil)
    }

    @Test func theCurrentGatewayWinsAndAMissingOneFallsBackToTheFirst() {
        var other = account()
        other.id = "acct-2"
        #expect(WatchHandoff(current: "acct-2", accounts: [account(), other]).active?.id == "acct-2")
        #expect(WatchHandoff(current: "gone", accounts: [account(), other]).active?.id == "acct-1")
        #expect(WatchHandoff(current: nil, accounts: [account(), account(ssh: true)]).routes == [.direct, .sshOnPhone])
    }

    @Test func aRelayMessageRoundTripsAndRefusesEmptyText() {
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hello")
        #expect(WatchRelayMessage(message.dictionary) == message)
        #expect(WatchRelayMessage(["watchRelay": "send", "profile": "otto", "text": "  "]) == nil)
        #expect(WatchRelayMessage(["profile": "otto", "text": "Hi"]) == nil)
        #expect(WatchRelayMessage.error(in: WatchRelayMessage.reply(error: "Not sent.")) == "Not sent.")
        #expect(WatchRelayMessage.error(in: WatchRelayMessage.reply(error: nil)) == nil)
    }

    @Test func aRelayMessageCarriesTheWatchsNameAndStaysCompatible() {
        let named = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hello", deviceName: "  Demo watch ")
        #expect(named.deviceName == "Demo watch")
        #expect(named.dictionary["deviceName"] as? String == "Demo watch")
        #expect(WatchRelayMessage(named.dictionary) == named)
        // An older watch sends no name; an empty one is the same as none.
        let plain = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hello")
        #expect(plain.deviceName == nil)
        #expect(plain.dictionary["deviceName"] == nil)
        #expect(WatchRelayMessage(plain.dictionary)?.deviceName == nil)
        #expect(WatchRelayMessage(["watchRelay": "send", "profile": "otto", "text": "Hi", "deviceName": "  "])?.deviceName == nil)
        #expect(WatchRelayMessage(["watchRelay": "send", "profile": "otto", "text": "Hi", "deviceName": 7])?.deviceName == nil)
        // An older iPhone reads the same dictionary by the keys it knows.
        #expect(named.dictionary["profile"] as? String == "otto" && named.dictionary["text"] as? String == "Hello")
    }
}

@Suite("Watch requests") struct WatchRequestTests {
    @Test func cookiesGoOnlyToTheirOwnHostAndPath() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let cookies = [WatchCookie(name: "a", value: "1", domain: ".example.com", path: "/"),
                       WatchCookie(name: "b", value: "2", domain: "hermes.example.com", path: "/api", expires: 1_700_000_000),
                       WatchCookie(name: "c", value: "3", domain: "other.example.org", path: "/"),
                       WatchCookie(name: "d", value: "4", domain: "hermes.example.com", path: "/api", secure: true)]
        let url = try #require(URL(string: base + "/api/auth/me"))
        #expect(WatchCookie.header(cookies, for: url, now: now) == "a=1; d=4")
        let plain = try #require(URL(string: "http://hermes.example.com/api/auth/me"))
        #expect(WatchCookie.header(cookies, for: plain, now: now) == "a=1")
    }

    @Test func aNousTokenReplacesTheCookiesAndCloudflareAccessRidesAlong() throws {
        var signedIn = account(bearer: "token-1", expires: 4_000_000_000)
        signedIn.access = CloudflareAccess(clientId: "id.access", clientSecret: "secret-1")
        let request = try #require(signedIn.request("/api/auth/me"))
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token-1")
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "CF-Access-Client-Id") == "id.access")
        #expect(request.httpShouldHandleCookies == false)
        let cookieRequest = try #require(account().request("/api/auth/me"))
        #expect(cookieRequest.value(forHTTPHeaderField: "Cookie") == "hermes_session_at=cookie-1")
    }

    @Test func onlyTheGatewaysOwnAddressIsCalled() {
        var bad = account()
        bad.url = "ftp://hermes.example.com"
        #expect(bad.request("/api/auth/me") == nil)
        #expect(account().endpoint("@evil.example.org/x") == nil)
        let query = account().endpoint("/api/sessions/x/messages", query: WatchWire.messagesQuery(profile: "otto", offset: 30))
        #expect(query?.query?.contains("offset=30") == true)
        #expect(query?.query?.contains("order=latest") == true)
    }

    @Test func anExpiredNousTokenIsNotUsed() {
        let now = Date(timeIntervalSince1970: 2_000)
        #expect(account(bearer: "token-1", expires: 1_000).bearerExpired(now: now))
        #expect(!account(bearer: "token-1", expires: 3_000).bearerExpired(now: now))
        #expect(!account().bearerExpired(now: now))
    }
}

@Suite("Watch gateway answers") struct WatchWireTests {
    @Test func refusalsMapToTheWatchScreens() {
        #expect(WatchWire.failure(status: 200, body: Data()) == nil)
        #expect(WatchWire.failure(status: 401, body: Data(#"{"detail":"Not authenticated"}"#.utf8)) == .signInExpired)
        #expect(WatchWire.failure(status: 401, body: Data(#"{"error":"session_expired"}"#.utf8)) == .signInExpired)
        // A proxy's or Cloudflare's 403 says nothing about the session.
        #expect(WatchWire.failure(status: 403, body: Data("<html>blocked</html>".utf8)) == .unreachable)
        #expect(WatchWire.failure(status: 403, body: Data(#"{"cloudflare_error":true,"detail":"x"}"#.utf8)) == .unreachable)
        #expect(WatchWire.failure(status: 302, body: Data()) == .unreachable)
        #expect(WatchWire.failure(status: 503, body: Data()) == .unreachable)
        #expect(WatchWire.failure(status: 404, body: Data()) == .gateway(404))
        #expect(WatchWire.failure(URLError(.notConnectedToInternet)) == .unreachable)
        #expect(WatchWire.failure(WatchFailure.signInExpired) == .signInExpired)
    }

    @Test func aPageKeepsWordsAndDropsToolsAndScaffolding() throws {
        let page = try WatchWire.page(pageData([
            row(10, "user", "Plan the week."),
            row(11, "assistant", ""),
            row(12, "tool", "{\"ok\":true}"),
            row(13, "assistant", [["type": "text", "text": "Here is"], ["type": "image_url", "image_url": "x"], ["type": "text", "text": "a plan."]]),
            row(14, "user", "[Background process proc_1 heartbeat #2 still running]"),
            row(15, "system", "You are helpful.")
        ]))
        #expect(page.messages.map(\.id) == ["row-10", "row-13"])
        #expect(page.messages[1].text == "Here isa plan.")   // the iPhone joins text parts without a break
        #expect(page.messages[0].isUser && !page.messages[1].isUser)
        #expect(page.rows == 6)
        #expect(page.rowIDs.max() == 15)
        #expect(page.session == "20260101_090000_aa0002")
        #expect(throws: WatchFailure.unreadable) { try WatchWire.page(Data("[]".utf8)) }
    }

    @Test func theWorkingLedgerNamesTheChat() {
        let data = Data(#"{"sessions":[{"profile":"otto","id":"s-2","status":"running","kind":"chat"}]}"#.utf8)
        #expect(WatchWire.working(data, profile: "otto", sessions: ["s-1", "s-2"]) == true)
        #expect(WatchWire.working(data, profile: "ivy", sessions: ["s-2"]) == false)
        #expect(WatchWire.working(Data(#"{"sessions":[]}"#.utf8), profile: "otto", sessions: ["s-2"]) == false)
        #expect(WatchWire.working(Data("nope".utf8), profile: "otto", sessions: ["s-2"]) == nil)
    }
}

@Suite("Watch chat history") struct WatchHistoryTests {
    private func page(_ range: ClosedRange<Int>, limit: Int = 30) -> WatchHistoryPage {
        let messages = range.map { WatchMessage(id: "row-\($0)", isUser: $0 % 2 == 0, text: "Message \($0)") }
        return WatchHistoryPage(messages: messages, rows: range.count, session: "s", rowIDs: Array(range))
    }

    @Test func theNewestThirtyFirstThenOlderPagesAbove() {
        var history = WatchHistory()
        #expect(!history.canLoadOlder)
        history.takeLatest(page(71...100))
        #expect(history.messages.count == 30)
        #expect(history.messages.last?.id == "row-100")
        #expect(history.rowsRead == 30 && history.canLoadOlder)
        history.takeOlder(page(41...70))
        #expect(history.messages.first?.id == "row-41")
        #expect(history.rowsRead == 60)
        history.takeOlder(page(31...40))   // a short page: the start of the chat
        #expect(history.reachedStart && !history.canLoadOlder && !history.capped)
    }

    @Test func newRowsMoveTheOffsetAndAreNotRepeated() {
        var history = WatchHistory()
        history.takeLatest(page(71...100))
        history.takeLatest(page(73...102))      // two new rows arrived
        #expect(history.messages.count == 32)
        #expect(history.rowsRead == 32)
        // The older page overlaps what is shown when the offset moved under it: shown once.
        history.takeOlder(page(43...72))
        #expect(Set(history.messages.map(\.id)).count == history.messages.count)
        #expect(history.messages.first?.id == "row-43")
    }

    @Test func atTwoHundredTheNoteShowsAndNothingOlderIsAsked() {
        var history = WatchHistory()
        history.takeLatest(page(271...300))
        var low = 271
        while history.canLoadOlder {
            history.takeOlder(page((low - 30)...(low - 1)))
            low -= 30
        }
        #expect(history.messages.count == WatchHistory.cap)
        #expect(history.capped)
        #expect(history.messages.last?.id == "row-300")
        #expect(WatchHistory.cappedNote == "Older messages are on your iPhone")
        // New messages keep the newest 200.
        history.takeLatest(page(273...302))
        #expect(history.messages.count == WatchHistory.cap && history.messages.last?.id == "row-302")
    }

    @Test func moreNewRowsThanAPageStartAgainFromTheNewest() {
        var history = WatchHistory()
        history.takeLatest(page(71...100))
        history.takeOlder(page(41...70))
        history.takeLatest(page(201...230))
        #expect(history.messages.map(\.id).first == "row-201")
        #expect(history.rowsRead == 30)
    }
}

@Suite("Watch reply after a send") struct WatchReplyWatchTests {
    private func page(_ messages: [WatchMessage]) -> WatchHistoryPage {
        WatchHistoryPage(messages: messages, rows: messages.count, session: "s",
                         rowIDs: messages.compactMap { WatchHistory.row($0.id) })
    }
    private let earlier = WatchMessage(id: "row-5", isUser: false, text: "Earlier answer")

    @Test func waitsForTheMessageThenFollowsTheAnswerUntilTheTurnEnds() {
        var watch = WatchReplyWatch(baseline: 5)
        #expect(watch.step(page([earlier]), working: true) == .waiting)
        let sent = WatchMessage(id: "row-6", isUser: true, text: "Hi")
        #expect(watch.step(page([earlier, sent]), working: true) == .waiting)
        let first = WatchMessage(id: "row-8", isUser: false, text: "Checking…")
        #expect(watch.step(page([earlier, sent, first]), working: true) == .text("Checking…"))
        #expect(watch.step(page([earlier, sent, first]), working: true) == .waiting)
        let final = WatchMessage(id: "row-10", isUser: false, text: "Done.")
        #expect(watch.step(page([earlier, sent, first, final]), working: false) == .done("Done."))
    }

    @Test func withoutTheLedgerAnUnchangedAnswerEndsIt() {
        var watch = WatchReplyWatch(baseline: 5)
        let messages = [earlier, WatchMessage(id: "row-6", isUser: true, text: "Hi"), WatchMessage(id: "row-7", isUser: false, text: "Hello!")]
        #expect(watch.step(page(messages), working: nil) == .text("Hello!"))
        #expect(watch.step(page(messages), working: nil) == .waiting)
        #expect(watch.step(page(messages), working: nil) == .done(nil))
    }
}

// MARK: The live source with a stub gateway

nonisolated private final class StubGateway: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: (Data, Int)] = [:]
    private(set) var paths: [String] = []
    func set(_ path: String, _ data: Data, _ status: Int = 200) { lock.withLock { routes[path] = (data, status) } }
    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            return self.lock.withLock {
                self.paths.append(path + (query.isEmpty ? "" : "?" + query))
                if let answer = self.routes[path] { return answer }
                return (Data(#"{"detail":"Not Found"}"#.utf8), 404)
            }
        }
    }
}

@MainActor private final class StubRelay: WatchRelay {
    var sent: [WatchRelayMessage] = []
    /// Every message handed to the relay, whether or not it was sent.
    var attempts: [WatchRelayMessage] = []
    var failure: Error?
    func send(_ message: WatchRelayMessage) async throws {
        attempts.append(message)
        if let failure { throw failure }
        sent.append(message)
    }
}

@MainActor private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@Suite("Watch live source") @MainActor struct LiveWatchSourceTests {
    private let messagesPath = "/api/sessions/20260101_090000_aa0001/messages"

    @Test func theRosterIsTheBotsListAndAChatReadsItsNewestPage() async {
        let gateway = StubGateway()
        gateway.set("/api/auth/me", Data(#"{"user":"me"}"#.utf8))
        gateway.set(messagesPath, pageData([row(1, "user", "Hi"), row(2, "assistant", "Hello from Otto.")]))
        let source = LiveWatchConversationSource(account: account(), relay: StubRelay(), fetch: gateway.fetch)
        #expect(source.environmentName == "Studio")
        #expect(source.bots.map(\.name) == ["Otto"])
        #expect(source.history(in: "otto") == .loading)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        #expect(source.messages(in: "otto").map(\.text) == ["Hi", "Hello from Otto."])
        #expect(source.history(in: "otto") == .complete)
        #expect(gateway.paths.contains { $0.hasPrefix(messagesPath) && $0.contains("profile=otto") && $0.contains("limit=30") })
        source.close("otto")
        #expect(source.messages(in: "otto").isEmpty)
        #expect(source.history(in: "otto") == .loading)
    }

    @Test func onlyABotsOwnBotChatIsEverRead() async {
        let gateway = StubGateway()
        gateway.set(messagesPath, pageData([row(1, "assistant", "Main chat.")]))
        let source = LiveWatchConversationSource(account: account(), relay: StubRelay(), fetch: gateway.fetch)
        source.open("some-other-chat")
        await eventually { source.history(in: "some-other-chat") != .loading }
        #expect(source.messages(in: "some-other-chat").isEmpty)
        #expect(!gateway.paths.contains { $0.hasPrefix("/api/sessions/") })
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        #expect(gateway.paths.filter { $0.hasPrefix("/api/sessions/") }.allSatisfy { $0.hasPrefix(messagesPath) })
        #expect(source.messages(in: "otto").map(\.text) == ["Main chat."])
    }

    @Test func hermesRefusingTheSessionAsksForTheIPhone() async {
        let gateway = StubGateway()
        gateway.set("/api/auth/me", Data(#"{"detail":"Not authenticated"}"#.utf8), 401)
        gateway.set(messagesPath, Data(#"{"detail":"Not authenticated"}"#.utf8), 401)
        let source = LiveWatchConversationSource(account: account(), relay: StubRelay(), fetch: gateway.fetch)
        var failures: [WatchFailure] = []
        // Starting asks nothing; the first chat read (or Try Again) finds the refusal.
        source.start(changed: {}, failed: { failures.append($0) })
        #expect(gateway.paths.isEmpty)
        source.open("otto")
        await eventually { !failures.isEmpty }
        #expect(failures == [.signInExpired])
        #expect(await source.reconnect() == false)
        #expect(failures == [.signInExpired, .signInExpired])
        let expired = LiveWatchConversationSource(account: account(bearer: "token-1", expires: 1), relay: StubRelay(), fetch: gateway.fetch)
        var early: [WatchFailure] = []
        expired.start(changed: {}, failed: { early.append($0) })
        #expect(early == [.signInExpired])
    }

    @Test func noAnswerIsTheUnreachableScreen() async {
        let source = LiveWatchConversationSource(account: account(), relay: StubRelay(), fetch: { _ in throw URLError(.timedOut) })
        #expect(await source.reconnect() == false)
        var failures: [WatchFailure] = []
        source.start(changed: {}, failed: { failures.append($0) })
        source.open("otto")
        await eventually { !failures.isEmpty }
        #expect(failures.first == .unreachable)
    }

    @Test func aSendGoesThroughTheIPhoneAndTheReplyIsReadBack() async throws {
        let gateway = StubGateway()
        gateway.set(messagesPath, pageData([row(1, "assistant", "Earlier.")]))
        gateway.set("/api/plugins/hermes-hq-push/serve/working",
                    Data(#"{"sessions":[{"profile":"otto","id":"20260101_090000_aa0001","status":"running","kind":"chat"}]}"#.utf8))
        let relay = StubRelay()
        let source = LiveWatchConversationSource(account: account(), relay: relay, fetch: gateway.fetch)
        source.pollInterval = .milliseconds(20)
        source.isActive = { true }
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        source.send("What's next?", in: "otto")
        #expect(source.messages(in: "otto").last?.text == "What's next?")
        var yielded: [String] = []
        let reading = Task { @MainActor in
            for try await text in source.reply(to: "What's next?", in: "otto") { yielded.append(text) }
        }
        await eventually { !relay.sent.isEmpty }
        // The message carries the id the source made for it (the iPhone sends an id once).
        #expect(relay.sent.count == 1 && relay.sent[0].id?.isEmpty == false)
        #expect(relay.sent == [WatchRelayMessage(profile: "otto", name: "Otto", text: "What's next?", gateway: "acct-1", id: relay.sent[0].id,
                                                ownerBinding: source.account.reviewBinding, session: source.account.bots[0].session)])
        gateway.set(messagesPath, pageData([row(1, "assistant", "Earlier."), row(2, "user", "What's next?"), row(4, "assistant", "Lunch.")]))
        await eventually { yielded == ["Lunch."] }
        gateway.set("/api/plugins/hermes-hq-push/serve/working", Data(#"{"sessions":[]}"#.utf8))
        try await reading.value
        #expect(yielded == ["Lunch."])
        // The watch's own copy gave way to the gateway's.
        #expect(source.messages(in: "otto").map(\.text) == ["Earlier.", "What's next?", "Lunch."])
    }

    @Test func anIPhoneOutOfReachLeavesANote() async {
        let gateway = StubGateway()
        gateway.set(messagesPath, pageData([]))
        let relay = StubRelay()
        relay.failure = WatchRelayError.phoneAway
        let source = LiveWatchConversationSource(account: account(), relay: relay, fetch: gateway.fetch)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        source.send("Hello", in: "otto")
        var failed = false
        do { for try await _ in source.reply(to: "Hello", in: "otto") {} } catch { failed = true }
        #expect(failed)
        let note = source.messages(in: "otto").last
        #expect(note?.note == true)
        #expect(note?.text == "Not sent. Keep your iPhone nearby and try again.")
    }

    private func relayedSource(_ relay: StubRelay) async -> LiveWatchConversationSource {
        let gateway = StubGateway()
        gateway.set(messagesPath, pageData([]))
        let source = LiveWatchConversationSource(account: account(), relay: relay, fetch: gateway.fetch)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        return source
    }

    private func attempt(_ text: String, _ source: LiveWatchConversationSource) async {
        source.send(text, in: "otto")
        do { for try await _ in source.reply(to: text, in: "otto") {} } catch {}
    }

    @Test func aMessageCarriesAnIdAndTheSameWordsSentAgainAfterNoAnswerCarryTheSameOne() async {
        let relay = StubRelay()
        let source = await relayedSource(relay)
        relay.failure = WatchRelayError.phoneAway
        await attempt("Hello", source)
        relay.failure = WatchRelayError.unconfirmed
        await attempt("Hello", source)                       // Try again: the iPhone may have it already
        #expect(relay.attempts.count == 2 && relay.attempts.allSatisfy { $0.id != nil })
        #expect(relay.attempts[0].id == relay.attempts[1].id)
        relay.failure = WatchRelayError.phoneAway
        await attempt("Another", source)                     // other words: another message
        #expect(relay.attempts[2].id != nil && relay.attempts[2].id != relay.attempts[0].id)
    }

    @Test func aMessageTheIPhoneAnsweredIsDoneWithSoTheNextOneGetsANewId() async {
        let relay = StubRelay()
        let source = await relayedSource(relay)
        relay.failure = WatchRelayError.refused("Not sent. Switch to this gateway on your iPhone first.")
        await attempt("Hello", source)
        await attempt("Hello", source)
        #expect(relay.attempts.count == 2 && relay.attempts[0].id != relay.attempts[1].id)
    }

    @Test func aCancelledSendLeavesNoNote() async {
        let relay = StubRelay()
        let source = await relayedSource(relay)
        relay.failure = CancellationError()
        let before = source.messages(in: "otto").count
        source.send("Hello", in: "otto")
        var thrown: Error?
        do { for try await _ in source.reply(to: "Hello", in: "otto") {} } catch { thrown = error }
        #expect(thrown is CancellationError)
        #expect(source.messages(in: "otto").count == before + 1)           // the echo only
        #expect(source.messages(in: "otto").allSatisfy { !$0.note })
    }

    @Test func aMessageTheIPhoneCouldNotConfirmShowsTheWatchsNote() async {
        let relay = StubRelay()
        let source = await relayedSource(relay)
        relay.failure = WatchRelayError.unconfirmed
        await attempt("Hello", source)
        let note = source.messages(in: "otto").last
        #expect(note?.note == true && note?.text == "Not confirmed. Check the chat.")
    }

    @Test func scrollingUpReadsTheNextOlderPage() async {
        let gateway = StubGateway()
        gateway.set(messagesPath, pageData((71...100).map { row($0, $0 % 2 == 0 ? "user" : "assistant", "M\($0)") }))
        let source = LiveWatchConversationSource(account: account(), relay: StubRelay(), fetch: gateway.fetch)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        #expect(source.history(in: "otto") == .more)
        gateway.set(messagesPath, pageData((61...70).map { row($0, "assistant", "M\($0)") }))
        source.loadOlder(in: "otto")
        await eventually { source.messages(in: "otto").count == 40 }
        #expect(source.messages(in: "otto").first?.text == "M61")
        #expect(source.history(in: "otto") == .complete)
        #expect(gateway.paths.contains { $0.contains("offset=30") })
    }

    @Test func fetchedPageWaitsForCoastingAndDoesNotCrossAReopen() async {
        let gateway = StubGateway()
        let latest = pageData((71...100).map { row($0, "assistant", "M\($0)") })
        let earlier = pageData((61...70).map { row($0, "assistant", "M\($0)") })
        let source = LiveWatchConversationSource(account: account(), relay: StubRelay(), fetch: gateway.fetch)
        let gate = WatchScrollGate()
        source.pageGate = gate
        defer { gate.setBusy(false); source.close("otto") }
        for reopen in [true, false] {
            gateway.set(messagesPath, latest)
            source.open("otto")
            await eventually { source.history(in: "otto") == .more }
            gate.setBusy(true)
            gateway.set(messagesPath, earlier)
            source.loadOlder(in: "otto")
            await eventually { gate.waitingForIdle }
            #expect(gate.waitingForIdle)
            #expect(source.history(in: "otto") == .loadingOlder)
            #expect(source.messages(in: "otto").count == 30)
            if reopen {
                source.close("otto")
                gateway.set(messagesPath, latest)
                source.open("otto")
            }
            gate.setBusy(false)
            if reopen {
                try? await Task.sleep(for: .milliseconds(450))
                #expect(source.messages(in: "otto").count == 30)
                #expect(source.history(in: "otto") == .more)
            }
        }
        await eventually { source.history(in: "otto") == .complete }
        #expect(source.messages(in: "otto").count == 40)
        #expect(source.messages(in: "otto").first?.text == "M61")
    }

    @Test func anOlderPageThatFailsSaysSoAndTryAgainReadsItAgain() async {
        let gateway = StubGateway()
        gateway.set(messagesPath, pageData((71...100).map { row($0, $0 % 2 == 0 ? "user" : "assistant", "M\($0)") }))
        let source = LiveWatchConversationSource(account: account(), relay: StubRelay(), fetch: gateway.fetch)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        gateway.set(messagesPath, Data(#"{"detail":"boom"}"#.utf8), 500)
        source.loadOlder(in: "otto")
        await eventually { source.history(in: "otto") == .olderFailed }
        #expect(source.history(in: "otto") == .olderFailed)
        #expect(source.messages(in: "otto").count == 30)
        gateway.set(messagesPath, pageData((61...70).map { row($0, "assistant", "M\($0)") }))
        source.loadOlder(in: "otto")                                   // Try Again
        await eventually { source.messages(in: "otto").count == 40 }
        #expect(source.messages(in: "otto").first?.text == "M61")
        #expect(source.history(in: "otto") == .complete)
    }

    @Test func openingAnotherChatLetsTheFirstGoAndComingBackReadsTheNewestAgain() async {
        let gateway = StubGateway()
        let ivyPath = "/api/sessions/20260101_090000_aa0003/messages"
        gateway.set(messagesPath, pageData([row(1, "assistant", "From Otto.")]))
        gateway.set(ivyPath, pageData([row(2, "assistant", "From Ivy.")]))
        let source = LiveWatchConversationSource(account: account(bots: [
            .init(profile: "otto", name: "Otto", session: "20260101_090000_aa0001"),
            .init(profile: "ivy", name: "Ivy", session: "20260101_090000_aa0003")
        ]), relay: StubRelay(), fetch: gateway.fetch)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        source.open("ivy")
        #expect(source.messages(in: "otto").isEmpty)                   // only the chat on screen is kept
        await eventually { source.history(in: "ivy") != .loading }
        #expect(source.messages(in: "ivy").map(\.text) == ["From Ivy."])
        let reads = gateway.paths.filter { $0.hasPrefix(messagesPath) }.count
        gateway.set(messagesPath, pageData([row(1, "assistant", "From Otto."), row(3, "assistant", "Newer.")]))
        source.close("ivy")
        source.open("otto")
        // Seen a moment ago: on screen at once from memory; the newest page is merged in when the gateway answers.
        #expect(source.messages(in: "otto").map(\.text) == ["From Otto."])
        await eventually { source.messages(in: "otto").count == 2 }
        #expect(source.messages(in: "otto").map(\.text) == ["From Otto.", "Newer."])
        #expect(gateway.paths.filter { $0.hasPrefix(messagesPath) }.count == reads + 1)
        // The chat's last page read is its newest (the questions-and-approvals read may come after it).
        let newest = gateway.paths.last { $0.hasPrefix(messagesPath) }
        #expect(newest?.contains("offset=0") == true)
    }
}

@Suite("Watch demo long chat") @MainActor struct WatchDemoHistoryTests {
    private func source() -> DemoWatchConversationSource {
        let demo = DemoWatchConversationSource(longHistory: 250)
        demo.pageDelay = .zero
        return demo
    }

    private func loadOlder(_ demo: DemoWatchConversationSource) async {
        let before = demo.messages(in: "atlas").count
        demo.loadOlder(in: "atlas")
        await eventually { demo.history(in: "atlas") != .loadingOlder && demo.messages(in: "atlas").count != before }
    }

    @Test func opensAtTheNewestThirtyAndReadsThirtyOlderAtATime() async {
        let demo = source()
        #expect(demo.messages(in: "atlas").isEmpty)                     // nothing before the chat is open
        demo.open("atlas")
        #expect(demo.messages(in: "atlas").map(\.id).first == "long-221")
        #expect(demo.messages(in: "atlas").map(\.id).last == "long-250")
        #expect(demo.history(in: "atlas") == .more)
        await loadOlder(demo)
        #expect(demo.messages(in: "atlas").count == 60)
        #expect(demo.messages(in: "atlas").first?.id == "long-191")
        #expect(demo.messages(in: "atlas").last?.id == "long-250")
    }

    @Test func atTwoHundredItStopsWithTheNote() async {
        let demo = source()
        demo.open("atlas")
        for _ in 0..<10 where demo.history(in: "atlas") == .more { await loadOlder(demo) }
        #expect(demo.messages(in: "atlas").count == WatchHistory.cap)
        #expect(demo.messages(in: "atlas").first?.id == "long-51")
        #expect(demo.history(in: "atlas") == .capped)
        #expect(WatchHistory.cappedNote == "Older messages are on your iPhone")
        demo.loadOlder(in: "atlas")
        #expect(demo.history(in: "atlas") == .capped)                   // nothing more is read
        #expect(demo.messages(in: "atlas").count == WatchHistory.cap)
    }

    @Test func leavingLetsTheMessagesGoAndComingBackStartsAtTheNewest() async {
        let demo = source()
        demo.open("atlas")
        await loadOlder(demo)
        demo.close("atlas")
        #expect(demo.messages(in: "atlas").isEmpty)
        #expect(demo.history(in: "atlas") == .loading)
        demo.open("atlas")
        #expect(demo.messages(in: "atlas").count == 30)
    }

    @Test func aMessageSentWhileOpenIsAddedAtTheEnd() async {
        let demo = source()
        demo.open("atlas")
        await loadOlder(demo)
        demo.send("A new one", in: "atlas")
        #expect(demo.messages(in: "atlas").count == 61)
        #expect(demo.messages(in: "atlas").last?.text == "A new one")
        await loadOlder(demo)                                           // the new row moved the offset, no repeats
        #expect(Set(demo.messages(in: "atlas").map(\.id)).count == demo.messages(in: "atlas").count)
        #expect(demo.messages(in: "atlas").first?.id == "long-161")
    }

    @Test func theUsualDemoChatsAreNotPaged() {
        let demo = DemoWatchConversationSource()
        #expect(demo.history(in: "atlas") == .complete)
        #expect(!demo.messages(in: "atlas").isEmpty)
    }
}

@Suite("Watch store and the handoff") @MainActor struct WatchStoreHandoffTests {
    /// A store whose gateway never answers, without touching the network.
    private func store() -> WatchStore {
        WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, live: {
            LiveWatchConversationSource(account: $0, relay: StubRelay(), fetch: { _ in throw URLError(.cancelled) })
        })
    }

    @Test func theFirstScreenFollowsWhatTheIPhoneSent() {
        let store = store()
        store.take(nil)
        #expect(store.appState == .noGateway)
        store.take(WatchHandoff(current: "acct-1", accounts: [account(ssh: true)]))
        #expect(store.appState == .sshOnly)
        store.take(WatchHandoff(current: "acct-1", accounts: [account(cookies: [])]))
        #expect(store.appState == .signInExpired)
        #expect(store.appState.notice?.message == "Open HQ on your iPhone, then try again.")
        store.take(WatchHandoff(current: "acct-1", accounts: [account()]))
        #expect(store.appState == .bots)
        #expect(store.environmentName == "Studio")
        #expect(store.bots.map(\.id) == ["otto"])
        store.take(WatchHandoff(current: nil, accounts: []))
        #expect(store.appState == .noGateway)
        #expect(store.bots.isEmpty)
    }

    @Test func aRefusedSessionAndATailnetSilenceHaveTheirScreens() {
        var tailnet = account()
        tailnet.url = "https://studio.tail1234.ts.net"
        let store = store()
        store.take(WatchHandoff(current: "acct-1", accounts: [tailnet]))
        store.failed(.unreachable)
        #expect(store.appState == .unreachableTailscale)
        store.failed(.signInExpired)
        #expect(store.appState == .signInExpired)
    }
}

@Suite("Watch top of the history") @MainActor struct WatchHistoryTopTests {
    @Test func everyStatusHasItsOwnTopElement() {
        #expect(WatchHistoryTop.of(.loading, hasMessages: false) == .spinner)
        #expect(WatchHistoryTop.of(.loadingOlder, hasMessages: true) == .loadingEarlier)
        #expect(WatchHistoryTop.of(.more, hasMessages: true) == .loadEarlier)
        #expect(WatchHistoryTop.of(.capped, hasMessages: true) == .onPhone)
        #expect(WatchHistoryTop.of(.complete, hasMessages: true) == .start)
        #expect(WatchHistoryTop.of(.complete, hasMessages: false) == .empty)
        #expect(WatchHistoryTop.of(.unloaded, hasMessages: false) == .unloaded)
        #expect(WatchHistoryTop.of(.olderFailed, hasMessages: true) == .failed)
    }

    private func demo() -> DemoWatchConversationSource {
        let demo = DemoWatchConversationSource(longHistory: 250)
        demo.pageDelay = .milliseconds(1)
        demo.start(changed: {}, failed: { _ in })
        demo.open("atlas")
        return demo
    }

    private func settle(_ demo: DemoWatchConversationSource) async {
        for _ in 0..<200 where demo.history(in: "atlas") == .loadingOlder { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func aFailedOlderPageShowsTheErrorAndTryAgainReadsItAgain() async {
        let demo = demo()
        demo.failingPages = 1
        #expect(demo.history(in: "atlas") == .more)
        demo.loadOlder(in: "atlas")
        #expect(demo.history(in: "atlas") == .loadingOlder)
        await settle(demo)
        #expect(demo.history(in: "atlas") == .olderFailed)
        #expect(demo.messages(in: "atlas").count == 30)           // nothing was added or lost
        demo.loadOlder(in: "atlas")                                // Try Again
        await settle(demo)
        #expect(demo.history(in: "atlas") == .more)
        #expect(demo.messages(in: "atlas").count == 60)
    }

    @Test func theStartOfAShortChatIsReachedAndTheCapStopsReading() async {
        let short = DemoWatchConversationSource(longHistory: 45)
        short.pageDelay = .milliseconds(1)
        short.start(changed: {}, failed: { _ in })
        short.open("atlas")
        short.loadOlder(in: "atlas")
        for _ in 0..<200 where short.history(in: "atlas") == .loadingOlder { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(short.history(in: "atlas") == .complete)
        #expect(short.messages(in: "atlas").count == 45 && short.messages(in: "atlas").first?.id == "long-1")
        let long = demo()
        for _ in 0..<10 where long.history(in: "atlas") == .more { long.loadOlder(in: "atlas"); await settle(long) }
        #expect(long.history(in: "atlas") == .capped)
        #expect(WatchHistoryTop.of(.capped, hasMessages: true) == .onPhone)
    }
}
