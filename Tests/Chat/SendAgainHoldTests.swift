// Send Again: a resubmit goes through the normal send path under the original submission id (busy or not), a replay of a
// settled admission settles the chat without a stream (a failed one keeps the mark), and a press that waits for the link
// can be seen, cancelled and expires. Fixtures only.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("Send Again: replay, busy chat, waiting press", .serialized)
@MainActor
struct SendAgainHoldTests {
    nonisolated private static let authority: JSONValue = ["heartbeat": true, "change_events": true, "replay_epoch": "e1", "session_authority": true]
    nonisolated private static let sidecar: JSONValue = ["heartbeat": true, "change_events": true, "replay_epoch": "e1"]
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

    /// `prompt.submit` loses its answer the first time, then streams.
    private func losing(_ h: ChatHarness) {
        let count = Mutex(0)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit":
                let n = count.withLock { $0 += 1; return $0 }
                if n == 1 { throw RPCError.timedOut("prompt.submit", after: .seconds(20)) }
                return ["status": "streaming", "user_row_id": .number(Double(40 + n))]
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
    }

    private func marked(_ s: LiveChatSession) -> Bool { s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } }
    private func copies(_ s: LiveChatSession) -> [ChatMessage] { s.messages.filter { $0.role == .user && $0.plainText == text } }
    private func reads(_ h: ChatHarness) -> Int { h.client.restLog.filter { $0.path.hasSuffix("/messages") }.count }
    private func submissionIds(_ h: ChatHarness) -> [String] { h.client.calls("prompt.submit").compactMap { $0.params["submission_id"]?.string } }

    private func lose(_ h: ChatHarness, _ s: LiveChatSession) async -> String? {
        losing(h)
        s.send(text)
        guard await waitUntil({ marked(s) }), await waitUntil({ s.reconcilingSends.isEmpty }) else { return nil }
        return copies(s).first?.id
    }

    private func linkAway(_ h: ChatHarness, _ s: LiveChatSession) async {
        h.client.setConnection(.reconnecting(attempt: 1))
        _ = await waitUntil { s.linkIsAway }
    }

    // MARK: S2: the replay

    /// The first copy ran to its end while the answer was lost. The replay comes back `terminal`: no stream will follow, so
    /// the chat settles at once and reads the stored turn instead of showing Stop for ever.
    @Test func aReplayOfACompletedTurnWithNoStreamSettlesTheChat() async throws {
        let (h, s, _) = try await open(Self.authority)
        let count = Mutex(0)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit":
                let n = count.withLock { $0 += 1; return $0 }
                if n == 1 { throw RPCError.timedOut("prompt.submit", after: .seconds(20)) }
                return ["admission_id": "adm1", "status": "terminal", "outcome": "completed", "seq": 1]
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first).id
        let readsBefore = reads(h)
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        #expect(await waitUntil { copies(s).first?.isPending == false })
        #expect(await waitUntil { !s.isRunning }, "no stream will come: the chat is not left busy")
        #expect(!s.awaitingTurnComplete)
        #expect(!marked(s))
        let ids = submissionIds(h)
        #expect(ids.count == 2 && ids[0] == ids[1])
        #expect(await waitUntil { reads(h) > readsBefore }, "the stored turn is read")
    }

    /// A replay of a turn that failed or was cancelled is not a delivery: the mark stays, the failure card says so, and the
    /// chat is not left busy.
    @Test func aReplayOfAFailedTurnKeepsTheMarkAndShowsTheFailureCard() async throws {
        let (h, s, _) = try await open(Self.authority)
        let count = Mutex(0)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit":
                let n = count.withLock { $0 += 1; return $0 }
                if n == 1 { throw RPCError.timedOut("prompt.submit", after: .seconds(20)) }
                return ["admission_id": "adm1", "status": "terminal", "outcome": "failed", "seq": 1]
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first).id
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        #expect(await waitUntil { !s.isRunning })
        #expect(await waitUntil { marked(s) }, "a failed replay is not a delivery")
        #expect(s.messages.contains { $0.id.hasPrefix("local-error-") && $0.error != nil }, "the failure card")
        #expect(!s.awaitingTurnComplete)
    }

    /// Another message's reply is running: Send Again is a no-op with a notice (a send would take that turn over).
    @Test func aSendAgainWhileAForeignReplyRunsIsRefusedAndLeavesItsTurnAlone() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        s.send("another question")
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 && s.isRunning })
        let anchor = s.turn.userAnchorId
        let stream = s.turn.streamId
        let messagesBefore = s.messages.map(\.id)
        #expect(anchor != id)
        var notice: String?
        s.onNotice = { notice = $0 }
        s.sendAgain(id)
        #expect(notice == "Wait for the reply to finish.")
        #expect(s.pendingSendAgain.isEmpty, "nothing is held")
        #expect(h.client.calls("prompt.submit").count == 2, "nothing is submitted over the running reply")
        #expect(s.turn.userAnchorId == anchor, "its anchor stays")
        #expect(s.turn.streamId == stream)
        #expect(s.isRunning && s.turn.busy)
        #expect(s.messages.map(\.id) == messagesBefore, "no bubble moved")
        #expect(marked(s), "the mark stays")
    }

    /// The message's own turn is the one running: it is resubmitted in place under its id, the bubble stays and the reply
    /// is not split.
    @Test func aSendAgainDuringItsOwnRunningTurnResubmitsInPlace() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        s.turn.busy = true
        s.turn.userAnchorId = id
        let order = s.messages.map(\.id)
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        let ids = submissionIds(h)
        #expect(ids[1] == ids[0], "the original submission id")
        #expect(s.messages.map(\.id) == order, "the bubble does not move")
        #expect(s.turn.userAnchorId == id, "the anchor stays")
        #expect(s.isRunning, "the chat keeps running")
        #expect(copies(s).count == 1 && !marked(s))
    }

    /// A replay refusal does not establish that the original send failed. In particular a failed
    /// resume after 4001/4007 must not remove the running message or offer its words as a new send.
    @Test(arguments: [4001, 4007, 4064])
    func aRefusedInPlaceResubmitKeepsTheBubbleAndTurn(code: Int) async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        s.turn.busy = true
        s.turn.userAnchorId = id
        let order = s.messages.map(\.id)
        h.client.onCall { method, _ in
            if method == "prompt.submit" {
                throw RPCError(code: code, message: "session no longer live", data: nil)
            }
            if method == "session.resume" { throw RPCError.connectionLost("session.resume") }
            return [:]
        }
        s.sendAgain(id)
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 && marked(s) })
        #expect(s.messages.map(\.id) == order)
        #expect(copies(s).count == 1 && copies(s).first?.isPending == false)
        #expect(s.turn.userAnchorId == id && s.turn.busy)
        #expect(s.sendFailure == nil && h.drafts.isEmpty)
    }

    @Test func aStoppedInPlaceResubmitKeepsTheBubbleAndTurn() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        s.turn.busy = true
        s.turn.userAnchorId = id
        let order = s.messages.map(\.id)
        s.sendAgain(id)
        // Stop wins before the scheduled resubmit starts. Its withdrawal must not touch the live turn.
        s.stopEpoch += 1
        #expect(await waitUntil { marked(s) && copies(s).first?.isPending == false })
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(s.messages.map(\.id) == order)
        #expect(s.turn.userAnchorId == id && s.turn.busy)
        #expect(s.sendFailure == nil && h.drafts.isEmpty)
    }

    /// The chat closes while a read started by a held press is out: its answer sends nothing and holds nothing.
    @Test func aReadAnsweredAfterTheChatClosedSendsAndHoldsNothing() async throws {
        let (h, s, _) = try await open(Self.sidecar)
        let id = try #require(await lose(h, s))
        let calls = h.client.calls("prompt.submit").count
        s.sendAgain(id)               // the look starts (the stored chat does not hold it: the verdict is .absent)
        s.stopObserving()             // the chat closes before the answer is back
        #expect(await waitUntil(timeout: .seconds(1)) { h.client.calls("prompt.submit").count > calls } == false)
        #expect(s.pendingSendAgain.isEmpty)
    }

    /// The link drops while a reply ends: a press kept for the link is not carried out by the turn's end.
    @Test func aHeldPressIsNotSentAtATurnEndWhileTheLinkIsAway() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        s.send("another question")
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 && s.isRunning })
        await linkAway(h, s)
        s.sendAgain(id)
        #expect(s.pendingSendAgain == [id])
        await h.emit([h.event("message.complete", ["text": "Done.", "status": "complete"])])
        #expect(await waitUntil(timeout: .seconds(1)) { h.client.calls("prompt.submit").count > 2 } == false, "nothing is sent while offline")
        #expect(s.pendingSendAgain == [id])
    }

    /// A send older than the gateway's retention for an admission is looked for in the stored chat like the sidecar's.
    @Test func aSendOlderThanTheAdmissionRetentionReadsTheStoredChatFirst() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        s.sendPoints[id] = SendPoint(row: 11, at: Date().addingTimeInterval(-LiveChatSession.admissionRetention - 60))
        #expect(!s.canResubmitSameAdmission(id))
        let readsBefore = reads(h)
        s.sendAgain(id)
        #expect(await waitUntil(timeout: .seconds(10)) { h.client.calls("prompt.submit").count == 2 })
        #expect(reads(h) > readsBefore, "looked first")
        let ids = submissionIds(h)
        #expect(ids[0] != ids[1], "a new send, not a replay")
    }

    // MARK: S1: one retry at a time

    @Test func aFailedLookIsRetriedByOneRetryThatTheNextLookReplaces() async throws {
        let (h, s, _) = try await open(Self.sidecar)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": throw RPCError.timedOut("prompt.submit", after: .seconds(20))
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
        h.client.onRest { path, _ in throw HTTPError(status: 503, body: "down \(path)") }
        s.reconcileRetryDelay = .seconds(30)
        let before = reads(h)
        s.send(text)
        #expect(await waitUntil { marked(s) })
        #expect(await waitUntil { s.reconcilingSends.isEmpty && s.reconcileRetryTask != nil })
        #expect(reads(h) - before == 1)
        let first = try #require(s.reconcileRetryTask)
        s.reconcileUnconfirmedSends()                           // another look: replaces the waiting retry
        #expect(await waitUntil { reads(h) - before == 2 && s.reconcilingSends.isEmpty && s.reconcileRetryTask != nil })
        #expect(first.isCancelled, "one retry waits at a time")
        s.reconcileRetryDelay = .milliseconds(20)
        s.reconcileUnconfirmedSends()
        #expect(await waitUntil(timeout: .seconds(10)) { reads(h) - before == 5 && s.reconcileRetryTask == nil && s.reconcilingSends.isEmpty })
        #expect(await waitUntil(timeout: .milliseconds(500)) { reads(h) - before > 5 } == false, "the chain ended after its retries")
    }

    /// Leaving the screen cancels the waiting retry.
    @Test func leavingTheChatCancelsTheWaitingRetry() async throws {
        let (h, s, _) = try await open(Self.sidecar)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": throw RPCError.timedOut("prompt.submit", after: .seconds(20))
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
        h.client.onRest { path, _ in throw HTTPError(status: 503, body: "down \(path)") }
        s.reconcileRetryDelay = .seconds(30)
        s.send(text)
        #expect(await waitUntil { marked(s) && s.reconcilingSends.isEmpty && s.reconcileRetryTask != nil })
        let task = try #require(s.reconcileRetryTask)
        s.stopObserving()
        #expect(task.isCancelled)
        #expect(s.reconcileRetryTask == nil)
    }

    // MARK: S4: a press that waits for the link

    @Test func aHeldPressIsShownCancelledByATapAndNotCarriedOutLater() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        await linkAway(h, s)
        s.sendAgain(id)
        #expect(s.heldSendAgain == [id: "Waiting for connection"], "read from the chat, so a rebuilt screen shows it too")
        let notices = h.notices.count
        s.sendAgain(id)                                         // a second tap is not lost silently
        #expect(h.notices.count == notices + 1)
        #expect(h.notices.last == "Waiting for connection. Tap the message to cancel.")
        #expect(s.pendingSendAgain == [id])
        var states: [Bool] = []
        s.onSendAgainChecking = { _, on in states.append(on) }
        s.cancelSendAgain(id)                                   // a tap on the waiting bubble
        #expect(s.heldSendAgain.isEmpty && s.pendingSendAgain.isEmpty)
        #expect(states == [false])
        #expect(marked(s))
        h.client.setConnection(.ready)
        h.client.setReady(Self.authority)
        #expect(await waitUntil(timeout: .seconds(1)) { h.client.calls("prompt.submit").count > 1 } == false, "a cancelled press is not carried out")
        #expect(marked(s))
    }

    @Test func aHeldPressExpiresAfterItsLimit() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        s.sendAgainHoldLimit = .milliseconds(150)
        await linkAway(h, s)
        s.sendAgain(id)
        #expect(s.heldSendAgain[id] != nil)
        #expect(await waitUntil { s.heldSendAgain.isEmpty })
        #expect(h.notices.contains { $0.hasPrefix("Send Again didn’t go out") })
        #expect(marked(s))
        h.client.setConnection(.ready)
        h.client.setReady(Self.authority)
        #expect(await waitUntil(timeout: .seconds(1)) { h.client.calls("prompt.submit").count > 1 } == false)
    }

    @Test func leavingTheChatDropsAHeldPress() async throws {
        let (h, s, _) = try await open(Self.authority)
        let id = try #require(await lose(h, s))
        await linkAway(h, s)
        s.sendAgain(id)
        #expect(s.heldSendAgain[id] != nil)
        s.stopObserving()
        #expect(s.heldSendAgain.isEmpty && s.pendingSendAgain.isEmpty)
        #expect(marked(s))
    }

    /// The bubble says what it waits for, and a tap on it is live.
    @Test func theWaitingBubbleSaysWaitingForConnectionAndIsTappable() {
        var message = ChatMessage(id: "local-user-1", role: .user, parts: [.text("lost ack")], timestamp: Date(), rowId: nil)
        message.error = LiveChatSession.unconfirmedMark
        var input = ChatRowBuilder.Input(messages: [message], isRunning: false, botName: "Hermes", expanded: [])
        input.waitingSends = [message.id: "Waiting for connection"]
        guard case .sendState(let state)? = ChatRowBuilder.build(input).last?.kind else { Issue.record("expected the caption"); return }
        #expect(state.text == "Waiting for connection")
        #expect(state.actionable)
    }
}
