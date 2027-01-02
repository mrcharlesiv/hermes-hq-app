import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct OrdinaryDeliveryTests {
    private func open(_ store: LostSends? = nil) async throws -> ChatHarness {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        h.make().lostSends = store ?? LostSends(base: BotsTest.tempDirectory())
        try #require(await h.open())
        return h
    }

    private func lose(_ h: ChatHarness) {
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError.connectionLost(method) }
            return [:]
        }
        h.session.send("Blue kite")
    }

    @Test func earlySuccessfulReadThenJoinedRowWithoutAnotherSubmit() async throws {
        let h = try await open()
        let s = h.session!
        let reads = Mutex(0)
        let store = PagedChatStore(stored: h.stored, rows: [])
        let client = h.client
        client.onRest { _, query in
            guard query.contains(where: { $0.name == "limit" }) else { return encodeJSON([:]) }
            let count = reads.withLock { $0 += 1; return $0 }
            let input = client.calls("prompt.submit").first?.params["submission_id"] ?? .null
            if count == 2 {
                store.set([["role": "user", "content": "Joined", "row_id": 9,
                            "display_metadata": ["submission_ids": ["other", input]]]])
            }
            return try store.data(query)
        }
        lose(h)
        try #require(await waitUntil(timeout: .seconds(8)) { h.lastUser?.rowId == 9 })
        #expect(reads.withLock { $0 } >= 2)
        #expect(client.calls("prompt.submit").count == 1)
        #expect(s.messages.filter { $0.role == .user }.count == 1)
        #expect(s.lostSends?.count(accountId: client.account.id) == 0)
    }

    @Test func olderWordsAndTurnWatermarkAreNotProof() async throws {
        let h = try await open()
        let s = h.session!
        h.setPage("24", rows: [["role": "user", "content": "Blue kite", "display_kind": "steer", "row_id": 7,
                               "timestamp": .number(Date().timeIntervalSince1970)]])
        lose(h)
        try #require(await waitUntil { !h.client.calls("prompt.submit").isEmpty && h.lastUser?.isPending == false })
        s.turn.userAnchorId = h.lastUser?.id
        s.settleMarksAtTurnEnd(userRow: 8)
        try await Task.sleep(for: .seconds(2))
        #expect(h.lastUser?.error != nil)
        #expect(h.lastUser?.rowId == nil)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test(arguments: ["correct", "wrongSession", "wrongProfile", "signedOut"])
    func scopedAdmissionOnly(_ scope: String) async throws {
        let h = try await open()
        let s = h.session!
        let sid = try #require(s.runtimeSessionId)
        let client = h.client
        client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError.connectionLost(method) }
            if method == "prompt.receipt" {
                if scope == "signedOut" { client.setConnection(.signedOut(reason: "Example")); try await Task.sleep(for: .milliseconds(100)) }
                return ["status": "terminal", "outcome": "completed", "admission_id": "admit",
                        "ref": ["session_id": .string(scope == "wrongSession" ? "other" : sid),
                                "profile_id": .string(scope == "wrongProfile" ? "other" : "default")]]
            }
            return [:]
        }
        s.send("Blue kite")
        try #require(await waitUntil { h.lastUser?.error != nil })
        let input = try #require(client.calls("prompt.submit").first?.params["submission_id"])
        s.applyServerQueue(from: ["pending": [["admission_id": "admit", "input_id": input, "status": "started",
                                              "ref": ["session_id": .string(sid), "profile_id": "default"]]]])
        try #require(await waitUntil(timeout: .seconds(4)) { !client.calls("prompt.receipt").isEmpty })
        try await Task.sleep(for: .milliseconds(200))
        #expect(client.calls("prompt.receipt").first?.params["admission_id"] == "admit")
        #expect((h.lastUser?.error == nil) == (scope == "correct"))
        #expect(client.calls("prompt.submit").count == 1)
    }

    @Test func reopeningTwiceKeepsOriginalIdAndOnlyReads() async throws {
        let root = BotsTest.tempDirectory()
        let first = LostSends(base: root)
        let h = try await open(first)
        lose(h)
        try #require(await waitUntil { h.lastUser?.error != nil })
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        h.session.stopObserving()
        first.flush()
        let second = LostSends(base: root)
        let again = try await open(second)
        try #require(again.lastUser?.error != nil)
        again.session.stopObserving()
        second.flush()
        let third = LostSends(base: root)
        #expect(third.first(accountId: h.client.account.id, profile: h.profile, chatId: h.stored)?.submission == input.string)
        let last = try await open(third)
        last.setPage("24", rows: [["role": "user", "content": "Blue kite", "row_id": 11, "display_metadata": ["input_id": input]]])
        #expect(await waitUntil(timeout: .seconds(5)) { last.lastUser?.rowId == 11 && last.lastUser?.error == nil })
        #expect(last.client.calls("prompt.submit").isEmpty && again.client.calls("prompt.submit").isEmpty)
        #expect(third.count(accountId: h.client.account.id) == 0)
    }

    @Test(arguments: [false, true]) func orderedAfterProofUnlessStopped(_ stopped: Bool) async throws {
        let h = try await open()
        let s = h.session!
        let stored = Mutex<[String]>([])
        h.client.onCall { method, params in
            guard method == "prompt.submit" else { return [:] }
            let word = params["text"]?.string ?? ""
            stored.withLock { $0.append(word) }
            if word == "First" { try await Task.sleep(for: .milliseconds(100)); throw RPCError.connectionLost(method) }
            return ["admission_id": "next", "status": "started"]
        }
        s.send("First")
        s.send("Second", mode: .queue)
        try #require(await waitUntil { !h.client.calls("prompt.submit").isEmpty })
        if stopped { s.stop() }
        try #require(await waitUntil { h.lastUser?.error != nil })
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        #expect(stored.withLock { $0 } == ["First"])
        h.setPage("24", rows: [["role": "user", "row_id": 8, "input_id": input, "content": "First"]])
        #expect(await waitUntil(timeout: .seconds(6)) { s.messages.contains { $0.rowId == 8 && $0.error == nil } })
        try await Task.sleep(for: .milliseconds(250))
        #expect(stored.withLock { $0 } == (stopped ? ["First"] : ["First", "Second"]))
        #expect(s.isQueueParked == stopped)
    }

    @Test(arguments: ["internal", "empty", "refused", "cancelled", "otherChat"]) func dispatchBoundary(_ answer: String) async throws {
        let h = try await open()
        h.client.onCall { method, _ in
            guard method == "prompt.submit", answer != "empty" else { return [:] }
            if answer == "cancelled" { return ["status": "terminal", "outcome": "cancelled", "admission_id": "kite"] }
            if answer == "otherChat" { return ["status": "started", "admission_id": "kite", "ref": ["session_id": "other"]] }
            throw RPCError(code: answer == "refused" ? 4064 : -32603, message: "Example", data: nil)
        }
        h.session.send("Blue kite")
        #expect(await waitUntil { h.lastUser?.isPending != true })
        #expect((h.lastUser?.delivery == .awaitingProof) == (answer != "refused"))
        #expect((h.lastUser?.error != nil) == (answer != "refused"))
        #expect(h.drafts.isEmpty == (answer != "refused"))
        #expect(h.client.calls("prompt.submit").count == 1)
    }
}
