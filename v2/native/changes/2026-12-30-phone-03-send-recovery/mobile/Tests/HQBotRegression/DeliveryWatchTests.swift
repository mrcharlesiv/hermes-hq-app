import Foundation
import Synchronization
import Testing
import UIKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct DeliveryWatchTests {
    @Test func restoredBatchSpendsFiveReadsThenOnePerWake() async throws {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        let s = h.make()
        let journal = LostSends(base: BotsTest.tempDirectory())
        s.lostSends = journal
        #expect(s.deliveryTimes == [.milliseconds(1500), .seconds(4), .seconds(10), .seconds(25), .seconds(60)])
        s.deliveryTimes = [200, 320, 450, 570, 700].map { .milliseconds($0) }
        for id in ["one", "two"] {
            let entry = LostSends.Entry(id: id, text: "Kite", at: Date(), ordinary: true)
            #expect(entry.notDeliveredText == nil)
            journal.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored, entry: entry)
        }
        h.setPage("24", rows: [])
        try #require(await h.open())
        let reads = Mutex(0)
        let store = PagedChatStore(stored: h.stored, rows: [
            ["role": "user", "content": "Kite", "row_id": 1, "input_id": "hq-one", "archived": true],
            ["role": "user", "content": "Kite", "row_id": 2, "input_id": "hq-one", "display_metadata": "{\"model_only\":true}"],
            ["role": "user", "content": "Kite", "row_id": 3, "input_id": "hq-two", "display_kind": "hidden"],
            ["role": "user", "content": "Kite", "row_id": 4, "input_id": "hq-two", "row_kind": "compaction"],
            ["role": "user", "content": "Kite", "row_id": 5, "input_id": "hq-two "]])
        h.client.onRest { _, q in
            guard q.contains(where: { $0.name == "limit" }) else { return encodeJSON([:]) }
            reads.withLock { $0 += 1 }
            return try store.data(q)
        }
        try #require(s.messages.filter { $0.delivery == .awaitingProof }.count == 2)
        #expect(!s.deliveryHeld)
        try #require(await waitUntil { s.messages.filter { $0.delivery == .unknown }.count == 2 })
        #expect(reads.withLock { $0 } == 5)
        s.scheduleDeliveryChecks(wake: true)
        s.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { reads.withLock { $0 } == 6 && !s.deliveryReading })
        let first = try #require(s.messages.first { $0.delivery == .unknown })
        s.sendAgain(first.id)
        s.sendAnyway(first.id)
        s.deleteUndelivered(first.id)
        #expect(journal.count(accountId: h.client.account.id) == 1)
        store.set([["role": "user", "row_id": 7, "content": "Kite", "display_metadata": ["submission_ids": ["hq-one", "hq-two"]]]])
        s.reconcileUnconfirmedSends(reconnectEnd: true)
        try #require(await waitUntil { journal.count(accountId: h.client.account.id) == 0 })
        #expect(h.client.calls("prompt.submit").isEmpty)
        #expect(h.client.calls("prompt.receipt").isEmpty)
        #expect(s.deliveryWatches.isEmpty)
    }

    @Test func restoredQueueDoesNotDrainOrKeepASecondClaim() async throws {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        let s = h.make()
        let journal = LostSends(base: BotsTest.tempDirectory())
        s.lostSends = journal
        s.adoptStashedQueue([QueuedMessage(id: "queued-one", text: "One"), QueuedMessage(id: "queued-two", text: "Two")], parked: true)
        let entry = LostSends.Entry(id: "local-user-queued-one", text: "One", at: Date(), ordinary: true)
        journal.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored, entry: entry)
        h.setPage("24", rows: [])
        try #require(await h.open())
        #expect(s.queuedMessages.map(\.text) == ["Two"])
        h.setPage("24", rows: [["role": "user", "row_id": 9, "input_id": .string(entry.submission), "content": "One"]])
        s.reconcileUnconfirmedSends(reconnectEnd: true)
        try #require(await waitUntil { journal.count(accountId: h.client.account.id) == 0 })
        s.drainQueueHead()
        #expect(s.isQueueParked && s.queuedMessages.map(\.text) == ["Two"])
        #expect(s.messages.filter { $0.role == .user }.count == 1)
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    @Test func busySnapshotOnlyProvidesTheAdmission() async throws {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.lostSends = LostSends(base: BotsTest.tempDirectory())
        try #require(await h.open())
        let sid = try #require(s.runtimeSessionId)
        let gate = AsyncStream<Void>.makeStream()
        h.client.onCall { method, _ in
            if method == "prompt.submit" {
                for await _ in gate.stream { break }
                throw RPCError.connectionLost(method)
            }
            if method == "prompt.receipt" { return ["status": "queued", "admission_id": "kite", "ref": ["session_id": .string(sid)]] }
            return [:]
        }
        s.applyServerQueue(from: ["pending": [], "queue_held": false])
        await h.emit([h.event("message.start", ["admission_id": "running"]), h.event("message.delta", ["text": "Blue"])])
        s.queuesNextSend = true
        s.send("Yellow kite")
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        s.applyServerQueue(from: ["pending": [["admission_id": "kite", "input_id": input, "text": "Yellow kite", "status": "queued"]]])
        gate.continuation.finish()
        try #require(await waitUntil { s.deliveryHeld && s.submittingQueueId == nil })
        #expect(h.lastUser?.delivery == .awaitingProof)
        s.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { !s.deliveryHeld })
        #expect(h.client.calls("prompt.receipt").map { $0.params["admission_id"]?.string } == ["kite"])
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(s.queuedMessages.isEmpty && s.isRunning)
    }

    @Test func restartDuringDispatchIsReadOnly() async throws {
        let dir = BotsTest.tempDirectory()
        let journal = LostSends(base: dir)
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        h.make().lostSends = journal
        try #require(await h.open())
        h.client.onCall { method, _ in
            if method == "prompt.submit" { try await Task.sleep(for: .seconds(1)); throw RPCError.connectionLost(method) }
            return [:]
        }
        h.session.send("Blue kite")
        try #require(await waitUntil { !h.client.calls("prompt.submit").isEmpty })
        let input = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        journal.flush()
        h.session.stopObserving()
        let replay = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        let restored = LostSends(base: dir)
        replay.make().lostSends = restored
        #expect(restored.first(accountId: h.client.account.id, profile: h.profile, chatId: h.stored)?.submission == input.string)
        replay.setPage("24", rows: [["role": "user", "content": "Blue kite", "row_id": 9, "input_id": input]])
        try #require(await replay.open())
        #expect(restored.count(accountId: replay.client.account.id) == 0)
        #expect(replay.session.messages.filter { $0.role == .user }.count == 1)
        #expect(replay.client.calls("prompt.submit").isEmpty)
    }

    @Test(arguments: ["switch", "replace", "close", "purge"])
    func revokedDuringReceiptCannotReleaseTheQueue(_ action: String) async throws {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        let journal = LostSends(base: BotsTest.tempDirectory())
        s.lostSends = journal
        s.deliveryTimes = [.milliseconds(100)]
        try #require(await h.open())
        let sid = try #require(s.runtimeSessionId)
        h.client.onCall { method, _ in
            if method == "prompt.submit" { return ["admission_id": "kite"] }
            if method == "prompt.receipt" {
                try? await Task.sleep(for: .milliseconds(150))
                return ["admission_id": "kite", "status": "started", "ref": ["session_id": .string(sid), "profile_id": "default"]]
            }
            return [:]
        }
        s.send("Blue kite")
        s.send("Yellow kite", mode: .queue)
        try #require(await waitUntil { !h.client.calls("prompt.receipt").isEmpty })
        switch action {
        case "switch": s.deliveryOwner = { false }
        case "replace": s.runtimeSessionId = "other"
        case "close": s.stopObserving()
        default: journal.purge(accountId: h.client.account.id)
        }
        try await Task.sleep(for: .milliseconds(400))
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(s.queuedMessages.count == 1)
        #expect(h.lastUser?.delivery != nil)
    }

    @Test func decisions() {
        let joined: JSONValue = ["role": "user", "row_id": 9, "submission_ids": ["one", "two"], "display_metadata": ["input_id": "one"]]
        #expect(Set(SendDelivery.visibleInputs(joined)) == ["one", "two"])
        #expect(SendDelivery.failure(RPCError.notSent(.offline)) == .notSubmitted)
        #expect(SendDelivery.failure(RPCError.timedOut("prompt.submit", after: .seconds(20))) == .awaitingProof)
        #expect(SendDelivery.failure(RPCError(code: 4064, message: "Example", data: nil)) == .refused)
        let cancelled: JSONValue = ["ref": ["session_id": "chat"], "status": "terminal", "outcome": "cancelled", "admission_id": "kite"]
        #expect(SendDelivery.receipt(cancelled, admission: "kite", session: "chat", profile: "default") == .unknown)
    }

    @Test func deliveryIsQuietAndNeverOffersAnotherCopy() throws {
        var message = ChatMessage(id: "local-user-kite", role: .user, parts: [.text("Blue kite")], timestamp: Date(), rowId: nil)
        message.error = LiveChatSession.unconfirmedMark
        let cell = ChatLineCell(style: .default, reuseIdentifier: nil)
        for status in [SendDelivery.unknown, .awaitingProof] {
            message.delivery = status
            let row = try #require(ChatRowBuilder.build(.init(messages: [message], isRunning: false, botName: "Example", expanded: [])).last)
            guard case .sendState(let line) = row.kind else { Issue.record("Missing delivery line"); return }
            #expect(line.actionable == (status == .unknown))
            #expect(line.text == (status == .unknown ? "Couldn’t tell if this arrived. · Dismiss" : "Sending…"))
            let layout = TextLayout.make(row, width: 320, style: ChatStyleCache.shared.style(for: .large))
            cell.configure(row, layout: layout)
            #expect(cell.accessibilityIdentifier == (status == .unknown ? "chat.delivery-dismiss" : nil))
            #expect(cell.accessibilityHint == nil)
        }
    }
}
