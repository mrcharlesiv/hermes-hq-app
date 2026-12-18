// Send Again on a "Delivery unconfirmed" message: an authority gateway gets the same submission id back (the gateway
// replays that admission, no read); the plain sidecar is looked in first; a look that can't be made asks; a link that is
// away keeps the press and carries it out when the reconnect ends. Fixtures only.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("Send Again resubmits or looks first", .serialized)
@MainActor
struct SendAgainDeliveryTests {
    nonisolated private static let sidecar: JSONValue = ["heartbeat": true, "change_events": true, "replay_epoch": "e1"]
    nonisolated private static let authority: JSONValue = ["heartbeat": true, "change_events": true, "replay_epoch": "e1", "session_authority": true]
    private let text = "check the build logs"
    private let now = Date().timeIntervalSince1970

    private func earlier() -> [JSONValue] {
        [ChatRows.user(10, "hello", at: now - 600), ChatRows.assistant(11, "hi", at: now - 599)]
    }

    private func open(_ ready: JSONValue) async throws -> (ChatHarness, LiveChatSession, PagedChatStore) {
        let h = try ChatHarness(ready: ready)
        let store = PagedChatStore(stored: h.stored, rows: earlier(), cursors: true)
        h.client.onRest { _, query in try store.data(query) }
        let s = h.make()
        s.reconcileRetryDelay = .milliseconds(50)
        #expect(await h.open())
        return (h, s, store)
    }

    /// `prompt.submit` loses its answer the first `losses` times, then the gateway answers.
    private func losing(_ h: ChatHarness, losses: Int = 1) {
        let count = Mutex(0)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit":
                let n = count.withLock { $0 += 1; return $0 }
                if n <= losses { throw RPCError.timedOut("prompt.submit", after: .seconds(20)) }
                return ["status": "streaming", "user_row_id": 40]
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
    }

    private func marked(_ s: LiveChatSession) -> Bool { s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } }
    private func copies(_ s: LiveChatSession) -> [ChatMessage] { s.messages.filter { $0.role == .user && $0.plainText == text } }

    private func submissionIds(_ h: ChatHarness) -> [String] {
        h.client.calls("prompt.submit").compactMap { $0.params["submission_id"]?.string }
    }

    private func reads(_ h: ChatHarness) -> Int { h.client.restLog.filter { $0.path.hasSuffix("/messages") }.count }

    private func cameBack(_ h: ChatHarness, _ s: LiveChatSession, ready: JSONValue) async {
        h.client.setConnection(.reconnecting(attempt: 1))
        _ = await waitUntil { s.linkIsAway }
        h.client.setConnection(.ready)
        h.client.setReady(ready)
    }

    // MARK: Authority

    /// The gateway keeps one admission per submission id: Send Again names the original, and reads nothing.
    @Test func anAuthorityGatewayGetsTheOriginalSubmissionId() async throws {
        let (h, s, _) = try await open(Self.authority)
        losing(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let first = try #require(submissionIds(h).first)
        #expect(first.hasPrefix("hq-local-user-"))
        let readsBefore = reads(h)
        let id = try #require(copies(s).first).id
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        #expect(submissionIds(h) == [first, first], "the same admission, replayed")
        #expect(reads(h) == readsBefore, "no look in the stored chat")
        #expect(await waitUntil { copies(s).first?.isPending == false })
        #expect(copies(s).count == 1 && copies(s).first?.id == id && copies(s).first?.rowId == 40)
        #expect(!marked(s))
    }

    /// Two quick taps are one send.
    @Test func aDoubleTapSendsOnce() async throws {
        let (h, s, _) = try await open(Self.authority)
        losing(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first).id
        s.sendAgain(id)
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        #expect(await waitUntil { copies(s).first?.isPending == false })
        #expect(h.client.calls("prompt.submit").count == 2)
        #expect(copies(s).count == 1)
    }

    /// With the link away the press is kept; the reconnect's end resubmits it under the same id.
    @Test func anAuthorityPressWhileTheLinkIsAwayWaitsForTheReconnect() async throws {
        let (h, s, _) = try await open(Self.authority)
        losing(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first).id
        var states: [Bool] = []
        s.onSendAgainChecking = { _, on in states.append(on) }
        h.client.setConnection(.reconnecting(attempt: 1))
        #expect(await waitUntil { s.linkIsAway })
        s.sendAgain(id)
        s.sendAgain(id)
        #expect(h.client.calls("prompt.submit").count == 1, "not while the link is away")
        #expect(s.pendingSendAgain == [id])
        #expect(states == [true])
        h.client.setConnection(.ready)
        h.client.setReady(Self.authority)
        #expect(await waitUntil(timeout: .seconds(15)) { h.client.calls("prompt.submit").count == 2 })
        let ids = submissionIds(h)
        #expect(ids.count == 2 && ids[0] == ids[1])
        #expect(s.pendingSendAgain.isEmpty)
        #expect(states == [true, false])
    }

    // MARK: The plain sidecar

    /// The plain sidecar takes no submission id: it is looked in first, and goes out once when it is not there.
    @Test func theSidecarLooksFirstThenSendsOnce() async throws {
        let (h, s, _) = try await open(Self.sidecar)
        losing(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        var states: [Bool] = []
        s.onSendAgainChecking = { _, on in states.append(on) }
        let readsBefore = reads(h)
        s.sendAgain(try #require(copies(s).first).id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        #expect(reads(h) > readsBefore, "looked first")
        #expect(states == [true, false], "a checking state while the read runs")
        #expect(await waitUntil { copies(s).first?.isPending == false })
        #expect(copies(s).count == 1 && !marked(s))
    }

    /// A read that fails: the person is asked; Send Anyway sends, Cancel (nothing) leaves the mark.
    @Test func aReadThatFailsAsksBeforeSending() async throws {
        let (h, s, _) = try await open(Self.sidecar)
        losing(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        h.client.onRest { path, _ in throw HTTPError(status: 503, body: "down \(path)") }
        var asked: [String] = []
        s.onSendAgainUncheckable = { asked.append($0) }
        let id = try #require(copies(s).first).id
        s.sendAgain(id)
        s.sendAgain(id)                                      // a double tap is one question
        #expect(await waitUntil { !asked.isEmpty && s.sendAgainChecking.isEmpty })
        #expect(asked == [id])
        #expect(h.client.calls("prompt.submit").count == 1, "nothing is sent until the person says so")
        #expect(marked(s))
        s.sendAnyway(id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        s.sendAnyway(id)                                     // the second answer finds no mark
        #expect(await waitUntil { copies(s).first?.isPending == false })
        #expect(h.client.calls("prompt.submit").count == 2)
        #expect(copies(s).count == 1)
    }

    /// Link away: the press is kept (a checking state on the bubble), and the reconnect's end looks, then sends.
    @Test func aPressWhileTheLinkIsAwayLooksAtTheReconnectsEnd() async throws {
        let (h, s, store) = try await open(Self.sidecar)
        losing(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first).id
        var states: [Bool] = []
        s.onSendAgainChecking = { _, on in states.append(on) }
        h.client.setConnection(.reconnecting(attempt: 1))
        #expect(await waitUntil { s.linkIsAway })
        let readsBefore = reads(h)
        s.sendAgain(id)
        #expect(reads(h) == readsBefore && h.client.calls("prompt.submit").count == 1, "no read, no send while away")
        #expect(states == [true])
        #expect(marked(s))
        _ = store
        h.client.setConnection(.ready)
        h.client.setReady(Self.sidecar)
        #expect(await waitUntil(timeout: .seconds(15)) { h.client.calls("prompt.submit").count == 2 })
        #expect(states == [true, false])
        #expect(copies(s).count == 1)
    }

    /// The same press, and Hermes took the message while the link was away: nothing is sent.
    @Test func aKeptPressFindsTheMessageStoredAndSendsNothing() async throws {
        let (h, s, store) = try await open(Self.sidecar)
        losing(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first).id
        h.client.setConnection(.reconnecting(attempt: 1))
        #expect(await waitUntil { s.linkIsAway })
        s.sendAgain(id)
        store.set(earlier() + [ChatRows.user(12, text, at: now + 1)])
        h.client.setConnection(.ready)
        h.client.setReady(Self.sidecar)
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) && s.pendingSendAgain.isEmpty && s.sendAgainChecking.isEmpty })
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(h.notices.contains { $0.hasSuffix("already has this message.") })
        #expect(copies(s).count == 1)
    }
}
