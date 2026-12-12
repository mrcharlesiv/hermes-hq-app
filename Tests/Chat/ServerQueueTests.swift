import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite("Busy messages · authority queue", .serialized)
struct ServerQueueTests {
    private func busy(holdSupport: Bool = true) async throws -> (ChatHarness, LiveChatSession) {
        let h = try ChatHarness(ready: ["session_authority": true])
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        try #require(await h.open())
        h.client.onCall { method, p in
            switch method {
            case "prompt.submit":
                if let input = p["submission_id"]?.string {
                    return ["admission_id": .string("accepted-" + input), "status": "queued"]
                }
                return [:]
            case "session.redirect": return ["status": "redirected"]
            default: return [:]
            }
        }
        if holdSupport { s.applyServerQueue(from: ["pending": [], "queue_held": false]) }
        await h.emit([h.event("message.start", ["admission_id": "running"]), h.event("message.delta", ["text": "Thinking"])])
        return (h, s)
    }

    @Test func explicitQueueGoesToHermesInTypingOrderWhileSteerStillCorrects() async throws {
        let (h, s) = try await busy()
        for text in ["one", "one", "two"] {
            s.queuesNextSend = true
            s.send(text)
        }
        #expect(await waitUntil { s.queuedMessages.isEmpty })
        let calls = h.client.calls("prompt.submit")
        #expect(calls.compactMap { $0.params["text"]?.string } == ["one", "one", "two"])
        #expect(calls.allSatisfy { $0.params["queued"]?.bool == true && $0.params["profile"]?.string == "default" })
        #expect(Set(calls.compactMap { $0.params["submission_id"]?.string }).count == 3)
        #expect(s.serverQueuedMessages.map(\.text) == ["one", "one", "two"])
        #expect(h.client.calls("session.redirect").isEmpty)
        s.send("switch to Friday")
        await s.typedSteerChain?.value
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(s.isRunning)
        #expect(h.client.calls("session.interrupt").isEmpty)
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        #expect(h.client.calls("prompt.submit").count == 3)
    }

    @Test func olderGatewayKeepsTheLocalQueueAndDrainsOnlyAfterTheReply() async throws {
        let (h, s) = try await busy(holdSupport: false)
        s.queuesNextSend = true
        s.send("after")
        #expect(s.queuedMessages.map(\.text) == ["after"])
        #expect(h.client.calls("prompt.submit").isEmpty)
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        #expect(h.client.calls("prompt.submit").first?.params["queued"]?.bool == true)
    }

    @Test func pendingSnapshotWinsOverLostAcknowledgementWithoutDoubleDrain() async throws {
        let (h, s) = try await busy()
        let gate = AsyncStream<Void>.makeStream()
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            for await _ in gate.stream { break }
            throw RPCError.connectionLost(method)
        }
        s.queuesNextSend = true
        s.send("follow-up")
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        await h.emit([h.event("session.info", ["running": true, "pending": [
            ["admission_id": "wait", "input_id": input, "text": "follow-up", "status": "queued", "controls": ["steer"]]
        ]])])
        #expect(s.queuedMessages.isEmpty)
        #expect(s.serverQueuedMessages.map(\.id) == ["wait"])
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false, "pending": []])])
        gate.continuation.finish()
        #expect(await waitUntil { s.submittingQueueId == nil })
        #expect(s.serverQueuedMessages.isEmpty)
        #expect(s.messages.allSatisfy { $0.error != LiveChatSession.unconfirmedMark })
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func uncertainQueueSendStaysCheckableUntilAnExactIdArrives() async throws {
        let (h, s) = try await busy()
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        s.queuesNextSend = true
        s.send("more")
        #expect(await waitUntil { s.messages.last?.error == LiveChatSession.unconfirmedMark })
        #expect(s.isRunning && s.queuedMessages.isEmpty)
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        s.applyServerQueue(from: ["pending": [["admission_id": "else", "input_id": "other", "text": "more", "status": "queued"]]])
        #expect(s.messages.last?.error == LiveChatSession.unconfirmedMark)
        s.applyServerQueue(from: ["pending": [["admission_id": "there", "input_id": input, "text": "more", "status": "queued"]]])
        #expect(s.messages.last?.error != LiveChatSession.unconfirmedMark)
        #expect(s.serverQueuedMessages.map(\.id) == ["there"])
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func resumeMatchesTheExactStoredSendBeforeItsBubbleIsRestored() async throws {
        let (h, s) = try await busy()
        let store = LostSends(base: BotsTest.tempDirectory())
        s.lostSends = store
        for id in ["local-user-queued-1", "local-user-queued-2"] {
            store.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored,
                       entry: .init(id: id, text: "yes", at: Date(), after: 20))
        }
        s.applyServerQueue(from: ["running": true, "pending": [
            ["admission_id": "current", "status": "started", "execution_generation": 17],
            ["admission_id": "next", "input_id": "hq-local-user-queued-1", "status": "queued", "text": "yes"]
        ]])
        #expect(s.activeAdmissionId == "current" && s.activeExecutionGeneration == 17)
        let kept = store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored)
        #expect(kept.map(\.id) == ["local-user-queued-2"])
        #expect(s.serverQueuedMessages.map(\.id) == ["next"])
    }

    @Test func startBeforeTheReceiptCannotPutRunningWorkBackInTheQueue() async throws {
        let (h, s) = try await busy()
        let gate = AsyncStream<Void>.makeStream()
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            for await _ in gate.stream { break }
            return ["admission_id": "next", "status": "queued"]
        }
        s.queuesNextSend = true
        s.send("next")
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        await h.emit([h.event("message.complete", ["admission_id": "running", "text": "Done"]),
                      h.event("message.start", ["admission_id": "next"])])
        gate.continuation.finish()
        #expect(await waitUntil { s.submittingQueueId == nil })
        #expect(s.isRunning && s.serverQueuedMessages.isEmpty && s.queuedMessages.isEmpty)
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    @Test func aHeldMessageStartsNormallyAfterResume() async throws {
        let (h, s) = try await busy()
        s.stop()
        await h.emit([h.event("message.complete", ["admission_id": "running", "status": "interrupted"]),
                      h.event("session.info", ["running": false, "queue_held": true, "pending": [
                        ["admission_id": "kept", "status": "queued", "text": "after"]
                      ]])])
        s.resumeQueue()
        #expect(await waitUntil { !s.serverQueueHeld })
        await h.emit([h.event("message.start", ["admission_id": "kept"]),
                      h.event("message.delta", ["text": "Working on it"])])
        #expect(s.isRunning && s.serverQueuedMessages.isEmpty)
        #expect(h.client.calls("session.interrupt").count == 1)
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    @Test func serverSteerAndDeleteTargetTheOriginalAdmissionAndNeverStopTheLiveTurn() async throws {
        let (h, s) = try await busy()
        s.applyServerQueue(from: ["pending": [
            ["admission_id": "first", "input_id": "hq-local-user-1", "status": "queued", "text": "extra", "controls": ["steer"]],
            ["admission_id": "next", "input_id": "hq-local-user-2", "status": "queued", "text": "other"],
            ["admission_id": "hidden", "status": "queued", "display_kind": "hidden", "text": "private"],
            ["admission_id": "active", "status": "started"], ["admission_id": "lost", "status": "unknown"]
        ]])
        h.client.onCall { method, p in
            ["admission_id": p["admission_id"] ?? .null, "status": method == "prompt.cancel" ? "terminal" : "started"]
        }
        #expect(s.serverQueuedMessages.map(\.id) == ["first", "next"])
        #expect(s.canSteer("first") && !s.canSteer("next"))
        #expect(await s.steerQueued("first"))
        #expect(!s.canSteer("first"))
        s.discardQueued("next")
        #expect(await waitUntil { h.client.calls("prompt.cancel").count == 1 })
        await h.emit([h.event("message.complete", ["admission_id": "first", "outcome": "steered"]),
                      h.event("message.complete", ["admission_id": "next", "outcome": "cancelled"])])
        #expect(s.serverQueuedMessages.isEmpty)
        #expect(s.isRunning)
        #expect(h.client.calls("prompt.steer_queued").first?.params["admission_id"]?.string == "first")
        #expect(h.client.calls("prompt.cancel").first?.params["admission_id"]?.string == "next")
        #expect(h.client.calls("session.interrupt").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func serverHoldIsVisibleAndSurvivesFailedResume() async throws {
        let (h, s) = try await busy()
        await h.emit([h.event("session.info", ["queue_held": true, "pending": [
            ["admission_id": "waiting", "status": "queued", "text": "later", "controls": ["steer"]]
        ]])])
        #expect(s.serverQueueHeld && !s.canSteer("waiting"))
        h.client.onCall { method, _ in throw RPCError.connectionLost(method) }
        s.resumeQueue()
        #expect(await waitUntil { !s.resumingServerQueue })
        #expect(s.serverQueueHeld)
        h.client.onCall { _, _ in [:] }
        s.resumeQueue()
        #expect(await waitUntil { !s.serverQueueHeld })
        #expect(h.client.calls("prompt.resume_queue").count == 2)
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    @Test func aServerHoldProtectsLocalWorkUntilResumeSucceeds() async throws {
        let (h, s) = try await busy()
        s.queuedMessages = [QueuedMessage(id: "local", text: "later")]
        await h.emit([h.event("session.info", ["running": false, "queue_held": true, "pending": []])])
        s.drainQueueHead()
        #expect(!s.sendNextQueued())
        #expect(h.client.calls("prompt.submit").isEmpty)
        s.resumeQueue()
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        #expect(h.client.calls("prompt.resume_queue").count == 1)
        #expect(h.client.calls("prompt.submit").first?.params["text"]?.string == "later")
    }

    @Test func stopRequestsAHoldWhileStopAndSendDoesNot() async throws {
        for explicitStop in [true, false] {
            let (h, s) = try await busy()
            s.queuedMessages = [QueuedMessage(id: "local", text: "later")]
            if explicitStop { s.stop() } else { s.sendQueuedNow("local") }
            #expect(await waitUntil { !h.client.calls("session.interrupt").isEmpty })
            let params = try #require(h.client.calls("session.interrupt").first?.params)
            #expect((params["hold_queue"]?.bool == true) == explicitStop)
            #expect(s.isQueueParked == explicitStop)
        }
    }

    @Test func persistentChatRetainsBusyTextAndRetriesWithItsOriginalIdentity() async throws {
        let h = try ChatHarness(stored: UUID().uuidString, ready: ["session_authority": true])
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        s.keepQueue()
        s.busyRetryWindow = .zero
        s.queueDrainFallback = .seconds(10)
        try #require(await h.open())
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError(code: 4009, message: "session busy", data: nil) }
            return [:]
        }
        s.send("stay here")
        #expect(await waitUntil { s.queuedMessages.first?.text == "stay here" })
        #expect(h.drafts.isEmpty && s.sendFailure == nil)
        h.client.onCall { _, _ in ["status": "started", "admission_id": "owner"] }
        s.drainQueueHead()
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        let calls = h.client.calls("prompt.submit")
        #expect(Set(calls.compactMap { $0.params["submission_id"]?.string }).count == 1)
        #expect(calls.last?.params["queued"]?.bool == true)
        #expect(h.client.calls("session.create").isEmpty)
    }

    @Test func afterRefusalQueueKeepsItsIdAndNeverBlocksTheCurrentReply() async throws {
        let (h, s) = try await busy()
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError(code: 4090, message: "queue_full", data: nil) }
            return [:]
        }
        s.queuesNextSend = true
        s.send("when ready")
        #expect(await waitUntil { s.submittingQueueId == nil })
        #expect(s.isRunning && s.queuedMessages.count == 1)
        h.client.onCall { _, _ in ["status": "started"] }
        await h.emit([h.event("message.complete", ["text": "Done"]), h.event("session.info", ["running": false])])
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 2 })
        let inputs = h.client.calls("prompt.submit").compactMap { $0.params["submission_id"]?.string }
        #expect(inputs.count == 2 && Set(inputs).count == 1)
    }
}
