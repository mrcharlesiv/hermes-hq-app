// A send marked "Delivery unconfirmed" is looked for in the stored chat the way the chat stores it: a tool-heavy turn puts
// more rows than one read holds between the prompt and the newest row, a byte-capped page holds fewer than asked, and two
// sends with the same words are two rows. Only fixtures: no real chat text anywhere.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

/// A stored chat served the way the gateway pages it: newest first, `limit` rows (fewer when `cap` says the page is
/// byte-capped), with `has_more`, `next_offset` and (the core route) `next_cursor`.
nonisolated final class PagedChatStore: Sendable {
    private struct State { var rows: [JSONValue] = []; var cap: Int?; var cursors = false; var failOlder = false }
    private let state = Mutex(State())
    private let stored: String

    init(stored: String, rows: [JSONValue], cap: Int? = nil, cursors: Bool = false) {
        self.stored = stored
        state.withLock { $0.rows = rows; $0.cap = cap; $0.cursors = cursors }
    }

    func set(_ rows: [JSONValue]) { state.withLock { $0.rows = rows } }
    func failOlderPages(_ on: Bool) { state.withLock { $0.failOlder = on } }

    func data(_ query: [URLQueryItem]) throws -> Data {
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        let limit = Int(value("limit") ?? "500") ?? 500
        let offset = Int(value("offset") ?? "0") ?? 0
        let cursor = value("before_cursor")
        return try state.withLock { st in
            if st.failOlder, offset > 0 || cursor != nil { throw HTTPError(status: 503, body: "older pages unavailable") }
            let total = st.rows.count
            let end = cursor.flatMap { Int($0.dropFirst()) } ?? max(0, total - offset)
            let count = min(limit, st.cap ?? limit, end)
            var pagination: [String: JSONValue] = [
                "limit": .number(Double(limit)), "offset": .number(Double(offset)), "order": "latest",
                "returned": .number(Double(count)), "has_more": .bool(end - count > 0),
                "next_offset": .number(Double(total - (end - count)))]
            if st.cursors, end - count > 0 { pagination["next_cursor"] = .string("c\(end - count)") }
            return encodeJSON(["session_id": .string(stored), "profile": "default",
                               "messages": .array(Array(st.rows[(end - count)..<end])), "pagination": .object(pagination)])
        }
    }
}

enum ChatRows {
    static func user(_ id: Int, _ text: String, at time: Double) -> JSONValue {
        ["role": "user", "content": .string(text), "row_id": .number(Double(id)), "timestamp": .number(time)]
    }

    static func assistant(_ id: Int, _ text: String, at time: Double) -> JSONValue {
        ["role": "assistant", "content": .string(text), "row_id": .number(Double(id)), "timestamp": .number(time), "finish_reason": "stop"]
    }

    /// An assistant tool call and its result: two stored rows, `id` and `id + 1`.
    static func toolPair(_ id: Int, at time: Double) -> [JSONValue] {
        [["role": "assistant", "content": "", "row_id": .number(Double(id)), "timestamp": .number(time), "finish_reason": "tool_calls",
          "tool_calls": [["id": .string("t\(id)"), "type": "function", "function": ["name": "terminal", "arguments": "{\"command\":\"ls\"}"]]]],
         ["role": "tool", "content": "{\"output\":\"ok\",\"exit_code\":0}", "tool_call_id": .string("t\(id)"), "row_id": .number(Double(id + 1)),
          "timestamp": .number(time + 0.1)]]
    }
}

@Suite("A marked send is looked for past the first page", .serialized)
@MainActor
struct UnconfirmedAfterReconnectReadTests {
    nonisolated private static let ready: JSONValue = ["heartbeat": true, "change_events": true, "replay_epoch": "e1"]
    nonisolated private static let pluginReady: JSONValue = [
        "heartbeat": true, "change_events": true, "replay_epoch": "e1",
        "performance": ["version": 1, "history_path": "hermes-hq-performance.v1", "history_display": 1]]
    private let text = "check the build logs"
    private let now = Date().timeIntervalSince1970

    private func earlier() -> [JSONValue] {
        [ChatRows.user(10, "hello", at: now - 600), ChatRows.assistant(11, "hi", at: now - 599)]
    }

    /// The stored chat once Hermes took the prompt: its row, then `pairs` tool steps (two rows each), still running.
    private func toolOnlyTurn(prompt: String? = nil, pairs: Int) -> [JSONValue] {
        var rows = earlier() + [ChatRows.user(12, prompt ?? text, at: now + 1)]
        for index in 0..<pairs { rows += ChatRows.toolPair(13 + index * 2, at: now + 2 + Double(index)) }
        return rows
    }

    private func open(ready: JSONValue = Self.ready, store: PagedChatStore? = nil, rows: [JSONValue]? = nil, cap: Int? = nil,
                      cursors: Bool = false, lostSends: LostSends? = nil) async throws -> (ChatHarness, LiveChatSession, PagedChatStore) {
        let h = try ChatHarness(ready: ready)
        let paged = store ?? PagedChatStore(stored: h.stored, rows: rows ?? earlier(), cap: cap, cursors: cursors)
        h.client.onRest { _, query in try paged.data(query) }
        let s = h.make()
        s.lostSends = lostSends
        s.reconcileRetryDelay = .milliseconds(50)
        #expect(await h.open())
        return (h, s, paged)
    }

    /// `prompt.submit` that never answers in time (the gateway may be taking it).
    private func timingOut(_ h: ChatHarness) {
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": throw RPCError.timedOut("prompt.submit", after: .seconds(20))
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
    }

    private func copies(_ s: LiveChatSession, _ words: String? = nil) -> [ChatMessage] {
        s.messages.filter { $0.role == .user && $0.plainText == (words ?? text) }
    }

    private func marked(_ s: LiveChatSession) -> Bool { s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } }

    // MARK: The send point can be many rows back

    enum Route: String, CaseIterable, Sendable {
        case coreCursor         // the core route pages by cursor
        case pluginByteCapped   // the performance route pages by offset, and a 64 KiB page holds only a few rows
    }

    /// More than 24 tool rows after the prompt: the newest 24 rows hold none of the user's, and neither does a page cut
    /// short by its byte cap. The read goes on until it passes the row the send was made below.
    @Test(arguments: Route.allCases)
    func aToolOnlyTurnLongerThanOnePageClearsTheMark(route: Route) async throws {
        let plugin = route == .pluginByteCapped
        let (h, s, store) = try await open(ready: plugin ? Self.pluginReady : Self.ready, cap: plugin ? 5 : nil, cursors: !plugin)
        timingOut(h)
        store.set(toolOnlyTurn(pairs: 16))                          // 32 tool rows after the prompt: row 12 is 33 back
        s.send(text)
        #expect(await waitUntil(timeout: .seconds(15)) { copies(s).first?.rowId == 12 && !marked(s) }, "\(route)")
        #expect(copies(s).count == 1)
        #expect(h.client.calls("prompt.submit").count == 1)
        let reads = h.client.restLog.filter { $0.path.hasSuffix("/messages") }
        #expect(reads.contains { $0.query.contains { $0.name == "offset" || $0.name == "before_cursor" } }, "paged back, \(route)")
        #expect(plugin == reads.contains { $0.path.contains("/api/plugins/") })
    }

    /// Send Again on a turn like that looks first and finds it: nothing is sent a second time.
    @Test func sendAgainFindsAPromptMoreThanOnePageBack() async throws {
        let (h, s, store) = try await open(cursors: true)
        timingOut(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        store.set(toolOnlyTurn(pairs: 16))
        let id = try #require(copies(s).first).id
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) && s.sendAgainChecking.isEmpty })
        #expect(h.client.calls("prompt.submit").count == 1, "no second copy sent")
        #expect(copies(s).count == 1)
        #expect(h.notices.contains { $0.hasSuffix("already has this message.") })
    }

    /// A read that stops before it reaches the send's point proves nothing: unknown, not "not stored".
    @Test func aReadThatNeverReachesTheSendIsUnknownNotAbsent() async throws {
        let (h, s, store) = try await open(cap: 5)
        timingOut(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        store.set(toolOnlyTurn(pairs: 16))
        store.failOlderPages(true)                                  // the first (newest) page reads, the older ones fail
        let id = try #require(copies(s).first).id
        let verdict = await s.checkDelivery(id)
        #expect(verdict == nil, "couldn't tell")
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(10)) { s.sendAgainChecking.isEmpty && h.notices.contains { $0.hasPrefix("Couldn’t check") } })
        #expect(h.client.calls("prompt.submit").count == 1, "nothing is sent on a read that didn't reach the send")
        #expect(marked(s))
    }

    /// The whole chat read and the words not in it: absent (false), so Send Again may send.
    @Test func aWholeChatReadWithoutTheWordsIsAbsent() async throws {
        let (h, s, _) = try await open(cursors: true)
        timingOut(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first).id
        #expect(await s.checkDelivery(id) == false)
        #expect(marked(s))
    }

    // MARK: Two sends with the same words are two rows

    /// Two lost "yes" with one stored: the older send takes the row, the newer stays marked.
    @Test func twoLostYesWithOneStoredRowClearsOnlyTheOlder() async throws {
        let (h, s, store) = try await open(cursors: true)
        timingOut(h)
        s.send("yes")
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        s.send("yes")
        #expect(await waitUntil { s.messages.filter { $0.error == LiveChatSession.unconfirmedMark }.count == 2 })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        store.set(earlier() + [ChatRows.user(12, "yes", at: now + 1)])
        s.reconcileUnconfirmedSends(retries: 0)
        let yes = { self.copies(s, "yes") }
        #expect(await waitUntil(timeout: .seconds(15)) { yes().filter { $0.error == LiveChatSession.unconfirmedMark }.count == 1 && s.reconcilingSends.isEmpty })
        #expect(await waitUntil { s.sendAgainChecking.isEmpty })
        let all = yes()
        let still = all.filter { $0.error == LiveChatSession.unconfirmedMark }
        #expect(still.count == 1, "one stored row answers one send")
        #expect(still.first?.rowId == nil)
        #expect(all.first { $0.error == nil }?.rowId == 12)
        #expect(all.firstIndex { $0.error == nil } ?? 99 < all.firstIndex { $0.error != nil } ?? -1, "the older send is the one that arrived")
    }

    /// An earlier "yes" whose answer carried no row number takes the stored "yes" that is its own: it is not the proof
    /// of a later, lost "yes".
    @Test func anEarlierYesWithoutARowIdIsNotTheProofOfALaterLostYes() async throws {
        let (h, s, store) = try await open(cursors: true)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": return ["status": "streaming"]                  // accepted, no user_row_id
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
        s.send("yes")
        #expect(await waitUntil { h.lastUser?.isPending == false })
        #expect(h.lastUser?.rowId == nil)
        await h.emit([h.event("message.complete", ["text": "Done.", "status": "complete"])])
        #expect(await waitUntil { !s.isRunning })
        store.set(earlier() + [ChatRows.user(12, "yes", at: now + 1), ChatRows.assistant(13, "Done.", at: now + 2)])   // the first one only
        timingOut(h)
        s.send("yes")
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil(timeout: .seconds(15)) { s.reconcilingSends.isEmpty })
        #expect(marked(s), "the stored row is the first send's, not the lost one's")
        let lost = try #require(s.messages.last { $0.error == LiveChatSession.unconfirmedMark })
        #expect(await s.checkDelivery(lost.id) == false)
        #expect(h.client.calls("prompt.submit").count == 2)
    }

    // MARK: The turn's end, the tail read, a restored bubble

    /// `prompt.submit` times out while the gateway is still taking the message: nothing stored at the mark, the turn
    /// runs and ends, its end names the prompt's row: the mark goes, with no second send.
    @Test func aTimeoutWhileTheGatewayStillTakesTheMessageClearsAtTheTurnEnd() async throws {
        let (h, s, store) = try await open(cursors: true)
        timingOut(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        #expect(marked(s), "not stored yet")
        store.set(toolOnlyTurn(pairs: 1) + [ChatRows.assistant(15, "All clean.", at: now + 4)])
        await h.emit([h.event("message.complete", ["text": "All clean.", "status": "complete",
                                                   "persisted_turn": ["user_row_id": 12, "final_assistant_row_id": 15]])])
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) && s.reconcilingSends.isEmpty })
        #expect(copies(s).count == 1)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    /// The mark clears while the chat still shows the running turn: busy, with Stop.
    @Test func theRunningTurnStaysBusyAfterTheMarkClears() async throws {
        let (h, s, store) = try await open(cursors: true)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": throw RPCError.connectionLost("prompt.submit")
            case "session.activate", "session.resume": return ["session_id": "5cc537d1", "running": true]
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        store.set(toolOnlyTurn(pairs: 1))
        h.client.setConnection(.reconnecting(attempt: 1))
        #expect(await waitUntil { s.linkIsAway })
        let before = h.client.calls("session.activate").count
        h.client.setConnection(.ready)
        h.client.setReady(Self.ready)
        #expect(await waitUntil(timeout: .seconds(15)) { h.client.calls("session.activate").count > before && !marked(s) })
        #expect(await waitUntil { s.isRunning }, "the tool-only turn is still running: Stop stays")
        #expect(copies(s).count == 1)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    /// A bubble put back from an earlier visit (its entry kept) clears when the reconnect finds the row.
    @Test func aRestoredLostSendClearsAtTheNextReconnect() async throws {
        let store = LostSends(base: BotsTest.tempDirectory())
        let h0 = try ChatHarness(ready: Self.ready)
        store.note(accountId: h0.client.account.id, profile: h0.profile, chatId: h0.stored,
                   entry: LostSends.Entry(id: "local-user-77", text: text, at: Date(), after: 11))
        let (h, s, paged) = try await open(cursors: true, lostSends: store)
        _ = h0
        s.lostSends = store
        s.restoreLostSends()
        let restored = try #require(s.messages.first { $0.id.hasPrefix("local-user-lost-") })
        #expect(restored.error == LiveChatSession.unconfirmedMark)
        paged.set(earlier() + [ChatRows.user(12, text, at: Date().timeIntervalSince1970 + 1)])
        h.client.onCall { method, _ in method == "session.active_list" ? ["sessions": []] : [:] }
        h.client.setConnection(.reconnecting(attempt: 1))
        #expect(await waitUntil { s.linkIsAway })
        h.client.setConnection(.ready)
        h.client.setReady(Self.ready)
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) && s.reconcilingSends.isEmpty })
        #expect(copies(s).count == 1)
        #expect(store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored).isEmpty)
    }

    /// Two marked sends, one read.
    @Test func oneReadSettlesEveryMarkedSend() async throws {
        let (h, s, store) = try await open(cursors: true)
        timingOut(h)
        s.send("first words")
        #expect(await waitUntil { marked(s) })
        s.send("second words")
        #expect(await waitUntil { s.messages.filter { $0.error == LiveChatSession.unconfirmedMark }.count == 2 })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        store.set(earlier() + [ChatRows.user(12, "first words", at: now + 1), ChatRows.user(13, "second words", at: now + 2)])
        let ids = Set(s.messages.filter { $0.error == LiveChatSession.unconfirmedMark }.map(\.id))
        let before = h.client.restLog.count
        let verdicts = await s.settleDeliveries(ids)
        #expect(h.client.restLog.count - before == 1, "one read for both")
        #expect(verdicts.values.allSatisfy { if case .delivered = $0 { return true } else { return false } })
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) })
    }

    /// No stored id yet: nothing to look in, it goes out at once (and says so in the log).
    @Test func aChatWithNoStoredIdSendsAgainAtOnce() async throws {
        let h = try ChatHarness(ready: Self.ready)
        h.client.onCall { method, _ in method == "prompt.submit" ? ["status": "streaming", "user_row_id": 40] : [:] }
        let s = LiveChatSession(client: h.client, account: h.client.account, profile: "default", storedSessionId: nil, title: "New chat",
                                head: nil, cache: h.cache, resolveSessionId: nil, frameMode: .manual)
        var lost = ChatMessage(id: "local-user-5", role: .user, parts: [.text("Lost words")], timestamp: Date(), rowId: nil)
        lost.error = LiveChatSession.unconfirmedMark
        s.messages = [lost]
        s.rebuildIndex()
        #expect(s.readSessionId == nil)
        #expect(await s.checkDelivery("local-user-5") == nil)
        s.sendAgain("local-user-5")
        #expect(await waitUntil { !s.messages.contains { $0.id == "local-user-5" } })
        #expect(h.client.restLog.isEmpty, "nothing to read")
    }

    /// A busy send that went on in a thread is the thread's chat: its mark is looked for in the thread's stored chat.
    @Test func aThreadsSendIsLookedForInTheThreadsChat() async throws {
        let main = try ChatHarness(stored: "20261001_090000_main0001", ready: Self.ready)
        let thread = try ChatHarness(stored: "20261001_090500_thread01", ready: Self.ready)
        let mainStore = PagedChatStore(stored: main.stored, rows: earlier(), cursors: true)
        main.client.onRest { _, query in try mainStore.data(query) }
        let sm = main.make()
        #expect(await main.open())
        let mainReads = main.client.restLog.count
        let threadStore = PagedChatStore(stored: thread.stored, rows: earlier(), cursors: true)
        thread.client.onRest { _, query in try threadStore.data(query) }
        let st = thread.make()
        #expect(await thread.open())
        timingOut(thread)
        st.send("what time is the flight?")
        #expect(await waitUntil { marked(st) })
        #expect(await waitUntil { st.reconcilingSends.isEmpty })
        threadStore.set(earlier() + [ChatRows.user(12, "what time is the flight?", at: now + 1)])
        st.reconcileUnconfirmedSends(retries: 0)
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(st) })
        #expect(thread.client.restLog.contains { $0.path.hasSuffix("/messages") }, "read through the thread's own connection")
        #expect(main.client.restLog.count == mainReads, "the main chat was not read for the thread's send")
        #expect(!marked(sm))
    }
}
