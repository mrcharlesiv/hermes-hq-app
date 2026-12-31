import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct RetryOrderTests {
    func open() async throws -> ChatHarness {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.lostSends = LostSends(base: BotsTest.tempDirectory())
        s.deliveryTimes = [.milliseconds(180)]
        try #require(await h.open())
        return h
    }

    @Test(arguments: ["proof", "dismiss", "stop", "switch", "replace", "rebound"]) func unknownReleasesOnlyItsOwnHold(_ mode: String) async throws {
        let h = try await open(), saved = Mutex<[String]>([])
        let s = h.session!
        h.client.onCall { method, params in
            guard method == "prompt.submit", let text = params["text"]?.string else { return [:] }
            saved.withLock { $0.append(text) }
            if text == "First" { throw RPCError.connectionLost(method) }
            return ["status": "started", "admission_id": .string(text)]
        }
        s.send("First")
        try #require(await waitUntil { s.deliveryHeld && h.lastUser?.delivery == .awaitingProof })
        let id = try #require(h.lastUser?.id)
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        s.send("Second", mode: .queue)
        s.send("Third", mode: .queue)
        if mode == "stop" { s.stop() }
        if mode == "switch" { s.deliveryOwner = { false } }
        if mode == "replace" { s.runtimeSessionId = "other" }
        if mode == "rebound" {
            let runtime = s.runtimeSessionId
            s.runtimeSessionId = nil
            s.runtimeSessionId = runtime
        }
        try await Task.sleep(for: .milliseconds(350))
        if ["stop", "switch", "replace", "rebound"].contains(mode) {
            #expect(saved.withLock { $0 } == ["First"])
            #expect(s.queuedMessages.map(\.text) == ["Second", "Third"])
            if mode != "switch" { #expect(s.isQueueParked) }
            return
        }
        try #require(!s.deliveryHeld && !s.isQueueParked)
        #expect(s.messages.first { $0.id == id }?.delivery == .unknown)
        try #require(await waitUntil { saved.withLock { $0.count } >= 2 })
        await h.emit([h.event("message.start", ["admission_id": "Second"]),
                      h.event("message.delta", ["text": "Done"]),
                      h.event("message.complete", ["admission_id": "Second", "text": "Done"]),
                      h.event("session.info", ["running": false])])
        try #require(await waitUntil { saved.withLock { $0.count } == 3 })
        if mode == "dismiss" {
            s.deleteUndelivered(id)
            #expect(!s.messages.contains { $0.id == id })
            #expect(!s.isQueueParked)
        } else {
            h.setPage("24", rows: [["role": "user", "row_id": 9, "input_id": input, "content": "First"]])
            s.scheduleDeliveryChecks(wake: true)
            try #require(await waitUntil { s.messages.contains { $0.rowId == 9 && $0.delivery == nil } })
            try await Task.sleep(for: .milliseconds(100))
            #expect(s.messages.filter { $0.role == .user && $0.plainText == "First" }.count == 1)
        }
        #expect(saved.withLock { $0 } == ["First", "Second", "Third"])
    }

    @Test func releasingTheDeliveryHoldCannotReleaseAStoredPause() async throws {
        let h = try await open(), s = h.session!
        s.keepQueue()
        defer { s.releaseStashedQueue() }
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        s.send("Blue")
        try #require(await waitUntil { s.deliveryHeld })
        s.adoptStashedQueue([QueuedMessage(id: "restored", text: "Green")], parked: true)
        try #require(await waitUntil { h.lastUser?.delivery == .unknown })
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(100))
        #expect(!s.deliveryHeld && s.isQueueParked)
        #expect(s.queuedMessages.map(\.text) == ["Green"])
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func reconnectClaimsOnceThenAmbiguityOnlyReads() async throws {
        let h = try await open(), saved = Mutex<[String]>([])
        let s = h.session!, client = h.client
        h.client.onCall { method, params in
            guard method == "prompt.submit" else { return [:] }
            if client.calls(method).count == 1 { throw RPCError.notSent(.offline) }
            saved.withLock { $0.append(params["text"]!.string!) }
            throw RPCError.connectionLost(method)
        }
        s.send("Blue")
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        s.scheduleDeliveryChecks(wake: true)
        s.reconcileUnconfirmedSends(reconnectEnd: true)
        try #require(await waitUntil { h.lastUser?.delivery == .awaitingProof })
        for _ in 0..<4 { s.scheduleDeliveryChecks(wake: true) }
        try await Task.sleep(for: .milliseconds(350))
        #expect(h.lastUser?.delivery == .unknown)
        #expect(saved.withLock { $0 } == ["Blue"])
        #expect(client.calls("prompt.submit").count == 2)
    }
}
