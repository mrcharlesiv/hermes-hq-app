import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct FollowUpRecoveryTests {
    private let prompt: JSONValue = ["role": "user", "content": "First", "row_id": 21]

    private func running() async throws -> ChatHarness {
        let h = try ChatHarness(ready: ["session_authority": true])
        for size in ["1", "24", "120"] { h.setPage(size, rows: [prompt]) }
        let s = h.make()
        s.lostSends = LostSends(base: BotsTest.tempDirectory())
        s.deliveryTimes = [.seconds(30)]
        try #require(await h.open())
        s.applyServerQueue(from: ["queue_held": false, "pending": []])
        await h.emit([h.event("message.start", ["admission_id": "first"])])
        return h
    }

    private func reopen(_ h: ChatHarness) async throws -> LiveChatSession {
        let chat = h.session!
        chat.settleFlags()
        chat.stopObserving()
        let reopened = h.make()
        reopened.lostSends = chat.lostSends
        reopened.deliveryTimes = [.seconds(30)]
        try #require(await h.open())
        return reopened
    }

    @Test(arguments: ["redirected", "queued"])
    func acceptedRedirectIsReplacedByOneStoredRow(_ status: String) async throws {
        let h = try await running()
        let resume = try ChatFixtures.json("perf-resume.json")["result"] ?? .null
        h.client.onCall { method, _ in method == "session.redirect" ? ["status": .string(status)] : resume }
        h.session.send("Blue", mode: .auto)
        await h.session.typedSteerChain?.value
        let id = try #require(h.lastUser?.id)
        let s = try await reopen(h)
        defer { s.stopObserving() }
        #expect(s.acceptedFollowUps == [id])
        #expect(h.lastUser?.id == id && h.lastUser?.rowId == nil)
        let stored: JSONValue = ["role": "user", "row_id": 22, "content": "Blue"]
        for _ in 0..<2 { s.replaceTranscript(with: Hydration.fold([prompt, stored]), replaceAll: true) }
        #expect(s.messages.filter { $0.plainText == "Blue" }.map(\.rowId) == [22])
        #expect(s.acceptedFollowUps.isEmpty && s.inlineFollowUps.isEmpty)
        s.stopObserving()
        #expect(h.make().messages.filter { $0.plainText == "Blue" }.map(\.rowId) == [22])
        #expect(h.client.calls("session.redirect").count == 1 && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func oneStoredSteerCannotConfirmTwoEqualFollowUps() async throws {
        let h = try await running()
        let resume = try ChatFixtures.json("perf-resume.json")["result"] ?? .null
        h.client.onCall { method, _ in method == "session.redirect" ? ["status": "redirected"] : resume }
        h.session.send("Blue", mode: .auto)
        await h.session.typedSteerChain?.value
        let accepted = try #require(h.lastUser?.id)
        h.client.onCall { method, _ in
            if method == "session.redirect" { throw RPCError.connectionLost(method) }
            return resume
        }
        h.session.send("Blue", mode: .auto)
        await h.session.typedSteerChain?.value
        try #require(h.lastUser?.error == LiveChatSession.unconfirmedMark)
        let s = try await reopen(h)
        defer { s.stopObserving() }
        try #require(s.acceptedFollowUps == [accepted])
        let lost = try #require(s.messages.first { $0.error == LiveChatSession.unconfirmedMark }?.id)
        #expect(lost != accepted && s.lostSendEntry(lost) != nil)
        let stored: JSONValue = ["role": "user", "display_kind": "steer", "row_id": 22, "content": "Blue",
                                 "timestamp": .number(Date().timeIntervalSince1970)]
        h.setPage("24", rows: [prompt, stored])
        // A delivery check can see the row before the next transcript refresh.
        #expect(await s.checkDelivery(lost) != true)
        s.replaceTranscript(with: Hydration.fold([prompt, stored]), replaceAll: true)
        #expect(await s.checkDelivery(lost) != true)
        #expect(s.messages.filter { $0.plainText == "Blue" }.count == 2)
        #expect(s.messages.first { $0.id == accepted }?.rowId == 22)
        #expect(s.messages.first { $0.id == lost }?.error == LiveChatSession.unconfirmedMark)
        #expect(s.lostSendEntry(lost) != nil && s.acceptedFollowUps.isEmpty)
        let next = try await reopen(h)
        defer { next.stopObserving() }
        let pending = try #require(next.messages.first { $0.error == LiveChatSession.unconfirmedMark }?.id)
        let second: JSONValue = ["role": "user", "display_kind": "steer", "row_id": 23, "content": "Blue",
                                 "timestamp": .number(Date().timeIntervalSince1970)]
        h.setPage("24", rows: [prompt, stored, second])
        #expect(await next.checkDelivery(pending) == true)
        #expect(next.lostSendEntry(pending) == nil)
        #expect(h.client.calls("session.redirect").count == 2 && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func withdrawnAutoDoesNotReturnFromCacheOrJournal() async throws {
        let h = try await running()
        let resume = try ChatFixtures.json("perf-resume.json")["result"] ?? .null
        let chat = h.session!
        chat.turn.reportingHelper = true
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": return ["admission_id": "blue"]
            case "prompt.cancel": return ["status": "terminal", "outcome": "cancelled", "execution_generation": 0, "admission_id": "blue"]
            default: return resume
            }
        }
        chat.send("Blue", mode: .auto)
        try #require(await waitUntil { chat.deliveryHeld })
        let id = try #require(h.lastUser?.id)
        chat.saveCache()
        chat.withdraw(id)
        try #require(await waitUntil { h.drafts.count == 1 && !chat.withdrawingIds.contains(id) })
        let s = try await reopen(h)
        defer { s.stopObserving() }
        #expect(s.messages.allSatisfy { $0.plainText != "Blue" })
        #expect(s.acceptedFollowUps.isEmpty && s.inlineFollowUps.isEmpty && !s.deliveryHeld)
        #expect(s.lostSendEntry(id) == nil && h.drafts.map(\.0) == ["Blue"])
        #expect(h.client.calls("prompt.submit").count == 1 && h.client.calls("prompt.cancel").count == 1)
    }
}
