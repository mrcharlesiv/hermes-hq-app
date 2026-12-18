// Second review of the "Delivery unconfirmed" look: a gateway clock behind the phone's must not make Send Again send a
// second copy (B1); the look costs few reads (S1); a turn's end only clears the mark it is the end of (S3); the "already
// has this message" notice is for a bubble that is still there (S5). Fixtures only: no real chat text anywhere.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("A look at a marked send: clock skew, cost, turn end", .serialized)
@MainActor
struct UnconfirmedSecondRoundTests {
    nonisolated private static let ready: JSONValue = ["heartbeat": true, "change_events": true, "replay_epoch": "e1"]
    private let text = "check the build logs"
    private let now = Date().timeIntervalSince1970
    /// The gateway's clock runs five minutes behind the phone's.
    private let behind = 300.0

    private func earlier(skew: Double = 0) -> [JSONValue] {
        [ChatRows.user(10, "hello", at: now - skew - 600), ChatRows.assistant(11, "hi", at: now - skew - 599)]
    }

    private func tools(_ pairs: Int, skew: Double = 0) -> [JSONValue] {
        (0..<pairs).flatMap { ChatRows.toolPair(13 + $0 * 2, at: now - skew + 2 + Double($0)) }
    }

    private func open(rows: [JSONValue], cap: Int? = nil, lostSends: LostSends? = nil) async throws -> (ChatHarness, LiveChatSession, PagedChatStore) {
        let h = try ChatHarness(ready: Self.ready)
        let paged = PagedChatStore(stored: h.stored, rows: rows, cap: cap, cursors: true)
        h.client.onRest { _, query in try paged.data(query) }
        let s = h.make()
        s.lostSends = lostSends
        s.reconcileRetryDelay = .milliseconds(50)
        #expect(await h.open())
        return (h, s, paged)
    }

    private func timingOut(_ h: ChatHarness) {
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": throw RPCError.timedOut("prompt.submit", after: .seconds(20))
            case "session.active_list": return ["sessions": []]
            default: return [:]
            }
        }
    }

    private func copies(_ s: LiveChatSession) -> [ChatMessage] { s.messages.filter { $0.role == .user && $0.plainText == text } }
    private func marked(_ s: LiveChatSession) -> Bool { s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } }
    private func reads(_ h: ChatHarness) -> Int { h.client.restLog.filter { $0.path.hasSuffix("/messages") }.count }

    private func sendAndLose(_ h: ChatHarness, _ s: LiveChatSession) async -> Bool {
        timingOut(h)
        s.send(text)
        let drawn = await waitUntil { marked(s) }
        let settled = await waitUntil { s.reconcilingSends.isEmpty }
        return drawn && settled
    }

    // MARK: B1: a gateway clock behind the phone's

    /// The gateway wrote the row five minutes "earlier" than the phone sent it. Its clock is the one that counts: the row
    /// is stamped after the newest row the chat showed, so it is the send's, and the mark goes.
    @Test func aGatewayClockFiveMinutesBehindStillClearsTheMark() async throws {
        let (h, s, store) = try await open(rows: earlier(skew: behind))
        #expect(await sendAndLose(h, s))
        store.set(earlier(skew: behind) + [ChatRows.user(12, text, at: now - behind + 1)])
        s.reconcileUnconfirmedSends(retries: 0)
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) && s.reconcilingSends.isEmpty })
        #expect(copies(s).count == 1)
        #expect(copies(s).first?.rowId == 12)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    /// Send Again on such a chat finds the stored prompt and sends nothing a second time.
    @Test func sendAgainOnAChatWhoseGatewayClockIsBehindDoesNotDuplicate() async throws {
        let (h, s, store) = try await open(rows: earlier(skew: behind))
        #expect(await sendAndLose(h, s))
        store.set(earlier(skew: behind) + [ChatRows.user(12, text, at: now - behind + 1)])
        s.sendAgain(try #require(copies(s).first).id)
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) && s.sendAgainChecking.isEmpty })
        #expect(h.client.calls("prompt.submit").count == 1, "no second copy sent")
        #expect(copies(s).count == 1)
        #expect(h.notices.contains { $0.hasSuffix("already has this message.") })
    }

    /// A mark that carries no gateway time (kept by an older build) can't tell a stored row of a slow gateway clock from an
    /// old one: the words are there, past the send's rows, so it is "couldn't tell", and Send Again asks.
    @Test func aStoredRowWithTheWordsAndATimeThatDoesNotFitIsCouldntTellNotAbsent() async throws {
        let kept = LostSends(base: BotsTest.tempDirectory())
        let h0 = try ChatHarness(ready: Self.ready)
        kept.note(accountId: h0.client.account.id, profile: h0.profile, chatId: h0.stored,
                  entry: LostSends.Entry(id: "local-user-77", text: text, at: Date(), after: 11))
        let (h, s, store) = try await open(rows: earlier(skew: behind), lostSends: kept)
        _ = h0
        s.restoreLostSends()
        let restored = try #require(s.messages.first { $0.id.hasPrefix("local-user-lost-") })
        store.set(earlier(skew: behind) + [ChatRows.user(12, text, at: now - behind + 1)])
        #expect(await s.checkDelivery(restored.id) == nil, "stored past the send's rows, but its time doesn't fit: couldn't tell")
        var asked: [String] = []
        s.onSendAgainUncheckable = { asked.append($0) }
        s.sendAgain(restored.id)
        #expect(await waitUntil { !asked.isEmpty && s.sendAgainChecking.isEmpty })
        #expect(asked == [restored.id], "the person is asked")
        #expect(h.client.calls("prompt.submit").isEmpty, "nothing is sent on its own")
    }

    /// A copy of an older row (compaction writes them under higher ids) keeps its old time: not the send's.
    @Test func aCompactionCopyOfAnOlderRowIsNotTheSend() async throws {
        let (h, s, store) = try await open(rows: earlier())
        #expect(await sendAndLose(h, s))
        store.set(earlier() + [ChatRows.user(12, text, at: now - 700)])      // older than the newest row shown (row 11)
        let id = try #require(copies(s).first).id
        #expect(await s.checkDelivery(id) == false)
        #expect(marked(s))
    }

    /// With the gateway clock right, a row written after the send still counts (the rule did not turn off).
    @Test func aRowWrittenAfterTheSendStillClearsTheMarkOnAnAccurateClock() async throws {
        let (h, s, store) = try await open(rows: earlier())
        #expect(await sendAndLose(h, s))
        store.set(earlier() + [ChatRows.user(12, text, at: now + 1)])
        #expect(await s.checkDelivery(try #require(copies(s).first).id) == true)
    }

    /// A send whose words Hermes did not number and whose time is old or missing is a question for the person, never "not stored".
    @Test func aSameWordsRowWithNoOrAnOldTimeOnASendThatKnewNoRowIsDoubtful() {
        let point = SendPoint(row: nil, at: Date())
        #expect(point.judge(row: 5, timestamp: nil) == .doubtful)
        #expect(point.judge(row: 5, timestamp: Date().addingTimeInterval(-3600)) == .doubtful)
        #expect(point.judge(row: 5, timestamp: Date()) == .yes)
        #expect(SendPoint(row: nil, at: Date(), rowAt: Date()).judge(row: 5, timestamp: nil) == .no, "a gateway time is kept: that decides")
    }

    /// The gateway's time kept for a send is the LARGEST time of the rows shown, not the time of the newest row id: a
    /// compaction copy has the highest id and an old time.
    @Test func theSendPointKeepsTheLargestGatewayTimeNotTheNewestRowsTime() async throws {
        let (_, s, _) = try await open(rows: earlier() + [ChatRows.user(12, "an old question", at: now - 3000)])
        let rowAt = try #require(s.sendPoint().rowAt)
        #expect(s.sendPoint().row == 12)
        #expect(abs(rowAt.timeIntervalSince1970 - (now - 599)) < 1)
    }

    /// A reconnect long after the send, Hermes' own copy already on screen: the mark and its twin go with no read of the
    /// stored chat (the ten minutes bound only that read).
    @Test func aReconnectAfterTenMinutesWithTheTwinOnScreenLeavesOneBubbleAndNoMark() async throws {
        let (h, s, _) = try await open(rows: earlier())
        #expect(await sendAndLose(h, s))
        let id = try #require(copies(s).first).id
        s.sendPoints[id]?.at = Date().addingTimeInterval(-3600)       // sent an hour ago, as after a long sleep
        s.appendMessage(ChatMessage(id: "stored-12", role: .user, parts: [.text(text)], timestamp: Date(timeIntervalSince1970: now + 1), rowId: 12))
        #expect(copies(s).count == 2, "the twin: the stored copy and the marked bubble")
        let before = reads(h)
        s.reconcileUnconfirmedSends(reconnectEnd: true)
        #expect(await waitUntil { !marked(s) && s.reconcilingSends.isEmpty })
        #expect(copies(s).count == 1)
        #expect(copies(s).first?.rowId == 12)
        #expect(reads(h) == before, "no read of the stored chat for it")
    }

    // MARK: S1: what a look costs

    /// A restored mark older than ten minutes is left to Check and Send Again: tail reads and reconnects don't page back for it.
    @Test func anOldRestoredMarkCostsNoReadsOnRepeatedTailReads() async throws {
        let kept = LostSends(base: BotsTest.tempDirectory())
        let h0 = try ChatHarness(ready: Self.ready)
        kept.note(accountId: h0.client.account.id, profile: h0.profile, chatId: h0.stored,
                  entry: LostSends.Entry(id: "local-user-77", text: text, at: Date().addingTimeInterval(-3600), after: 11))
        let (h, s, _) = try await open(rows: earlier() + tools(30), lostSends: kept)
        _ = h0
        s.restoreLostSends()
        let restored = try #require(s.messages.first { $0.id.hasPrefix("local-user-lost-") })
        let before = reads(h)
        for _ in 0..<5 { s.reconcileUnconfirmedSends() }
        #expect(await waitUntil(timeout: .milliseconds(500)) { reads(h) > before } == false, "no read for an old mark unasked")
        #expect(s.reconcilingSends.isEmpty)
        // Asked for, it looks.
        #expect(await s.checkDelivery(restored.id) == false)
        #expect(reads(h) > before)
    }

    /// A mark remembers the newest row a read went through: the next look starts there.
    @Test func aSecondLookReadsOnlyTheRowsSinceTheFirst() async throws {
        let (h, s, store) = try await open(rows: earlier())
        #expect(await sendAndLose(h, s))
        let id = try #require(copies(s).first).id
        store.set(earlier() + tools(20))                        // 42 rows: row 11 is two pages back
        let first = reads(h)
        #expect(await s.checkDelivery(id) == false)
        let firstCost = reads(h) - first
        #expect(firstCost >= 2)
        store.set(earlier() + tools(21))
        let second = reads(h)
        #expect(await s.checkDelivery(id) == false)
        #expect(reads(h) - second == 1, "one page: it reaches the row the first look went through")
    }

    /// A read that stopped at the page cap is not repeated; only a read that failed is.
    @Test func aReadThatHitThePageCapIsNotRetried() async throws {
        let (h, s, store) = try await open(rows: earlier(), cap: 1)          // pages of one row
        store.set(earlier() + tools(30))
        let before = reads(h)
        #expect(await sendAndLose(h, s))
        #expect(reads(h) - before == LiveChatSession.deliveryMaxPages)
        #expect(await waitUntil(timeout: .seconds(1)) { reads(h) - before > LiveChatSession.deliveryMaxPages } == false, "no retry of a read that only hit the cap")
        #expect(marked(s))
    }

    // MARK: S3: a turn's end clears only its own send

    /// The end of an older (or another) turn names a row at or before the rows the send was made below: not this send's.
    @Test func aTurnEndNamingAnOlderRowDoesNotClearTheMark() async throws {
        let (h, s, _) = try await open(rows: earlier())
        #expect(await sendAndLose(h, s))
        await h.emit([h.event("message.complete", ["text": "Hi.", "status": "complete",
                                                   "persisted_turn": ["user_row_id": 10, "final_assistant_row_id": 11]])])
        #expect(await waitUntil(timeout: .seconds(1)) { !marked(s) } == false, "row 10 is an earlier turn's")
        #expect(copies(s).first?.rowId == nil)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    /// Its own end still does.
    @Test func aTurnEndNamingARowPastTheSendsPointClearsTheMark() async throws {
        let (h, s, store) = try await open(rows: earlier())
        #expect(await sendAndLose(h, s))
        store.set(earlier() + [ChatRows.user(12, text, at: now + 1), ChatRows.assistant(13, "Done.", at: now + 2)])
        await h.emit([h.event("message.complete", ["text": "Done.", "status": "complete",
                                                   "persisted_turn": ["user_row_id": 12, "final_assistant_row_id": 13]])])
        #expect(await waitUntil(timeout: .seconds(15)) { !marked(s) })
        #expect(copies(s).first?.rowId == 12)
    }

    // MARK: S5: the notice

    /// Hermes' copy replaced the bubble, or it is gone: nothing is said. A bubble that lost its mark says so.
    @Test func theAlreadyHasThisMessageNoticeIsForABubbleThatIsStillThere() async throws {
        let (h, s, _) = try await open(rows: earlier())
        s.finishSendAgain("local-user-gone", .delivered(row: nil))
        #expect(!h.notices.contains { $0.hasSuffix("already has this message.") })
        s.appendMessage(ChatMessage(id: "local-user-here", role: .user, parts: [.text("still here")], timestamp: Date(), rowId: nil))
        s.finishSendAgain("local-user-here", .delivered(row: nil))
        #expect(h.notices.filter { $0.hasSuffix("already has this message.") }.count == 1)
        var marks = ChatMessage(id: "local-user-marked", role: .user, parts: [.text("not cleared")], timestamp: Date(), rowId: nil)
        marks.error = LiveChatSession.unconfirmedMark
        s.appendMessage(marks)
        s.finishSendAgain("local-user-marked", .delivered(row: nil))
        #expect(h.notices.filter { $0.hasSuffix("already has this message.") }.count == 1, "its mark is still there: nothing is said")
    }
}
