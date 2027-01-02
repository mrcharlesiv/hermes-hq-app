import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct AutoRecoveryTests {
    private func open(linked: Bool = false) async throws -> ChatHarness {
        let h = try ChatHarness(ready: ["session_authority": true])
        h.setPage("24", rows: [])
        let chat = h.make()
        chat.lostSends = LostSends(base: BotsTest.tempDirectory())
        chat.deliveryTimes = [.seconds(30)]
        if linked {
            chat.usesLinkedDraft = true
            chat.validateLinkedSend = { true }
            chat.linkedCanSubmit = { true }
        }
        try #require(await h.open())
        chat.applyServerQueue(from: ["queue_held": false, "pending": []])
        if linked { await h.emit([h.event("message.start", ["admission_id": "first"])]) }
        return h
    }

    @Test func earlyAutoWaitsForProofOfTheFirstSend() async throws {
        let h = try await open(), gate = Latch()
        let chat = h.session!
        defer { gate.open(); chat.stopObserving() }
        h.client.onCall { method, params in
            guard method == "prompt.submit" else { return [:] }
            if params["text"] == "First" {
                try await gate.wait()
                throw RPCError.connectionLost(method)
            }
            return ["status": "queued", "admission_id": "next"]
        }
        chat.send("First", mode: .auto)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let first = try #require(h.client.calls("prompt.submit").first?.params["submission_id"])
        chat.send("Second", mode: .auto)
        let item = try #require(chat.queuedMessages.first)
        #expect(item.isAuto)
        gate.open()
        try #require(await waitUntil { chat.deliveryHeld })
        chat.applyServerQueue(from: ["pending": [["input_id": first, "admission_id": "one", "status": "queued", "text": "First"]]])
        #expect(chat.deliveryHeld && h.client.calls("prompt.submit").count == 1)
        #expect(chat.queuedMessages.map(\.id) == [item.id])
        h.setPage("24", rows: [["role": "user", "content": "First", "row_id": 4, "input_id": first]])
        chat.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { !chat.deliveryHeld && chat.queuedMessages.isEmpty && h.client.calls("prompt.submit").count == 2 })
        let calls = h.client.calls("prompt.submit").map(\.params)
        #expect(calls.last?["session_id"] == calls.first?["session_id"])
        #expect(calls.last?["submission_id"] == .string("hq-" + item.bubbleID))
        #expect(calls.last?["api_text"] != nil && h.client.calls("session.redirect").isEmpty)
    }

    @Test(arguments: ["stored", "late", "refused", "conflict"])
    func linkedQueueNeedsItsOwnProof(_ answer: String) async throws {
        let h = try await open(linked: true), gate = Latch()
        let chat = h.session!
        defer { gate.open(); chat.stopObserving() }
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            try await gate.wait()
            if answer == "refused" { throw RPCError(code: 4001, message: "Refused", data: ["reason": "permission_denied"]) }
            if answer == "conflict" { throw RPCError(code: 4001, message: "Conflict", data: ["reason": "admission_conflict"]) }
            throw RPCError.connectionLost(method)
        }
        chat.sendLinked("Blue", attachments: [], mode: .auto, target: nil)
        let row = try #require(chat.linkedSubmission)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        let input = JSONValue.string("hq-" + row)
        #expect(h.client.calls("prompt.submit").first?.params["submission_id"] == input)
        if answer == "stored" || answer == "late" {
            chat.applyServerQueue(from: ["pending": [["input_id": input, "admission_id": "blue", "status": "queued", "text": "Blue"]]])
            #expect(chat.linkedAccepted == nil && chat.queuedMessages.first?.bubbleID == row)
            #expect(chat.lostSendEntry(row)?.ordinary == true)
        }
        if answer == "stored" {
            var copy = ChatMessage(id: "stored-4", role: .user, parts: [.text("Blue")], timestamp: Date(), rowId: 4)
            copy.storedInputIds = ["hq-" + row]
            chat.appendMessage(copy)
        }
        gate.open()
        try #require(await waitUntil { chat.submittingQueueId == nil })
        if answer == "late" {
            #expect(chat.linkedAccepted == nil && chat.deliveryHeld)
            h.setPage("24", rows: [["role": "user", "content": "Blue", "row_id": 4, "input_id": input]])
            chat.scheduleDeliveryChecks(wake: true)
            try #require(await waitUntil { !chat.deliveryHeld })
        }
        if answer == "conflict" {
            #expect(chat.deliveryHeld && chat.linkedAccepted == nil && h.drafts.isEmpty)
        } else {
            #expect(chat.linkedAccepted == (answer == "refused" ? nil : row))
            #expect(h.drafts.map(\.0) == (answer == "refused" ? ["Blue"] : []))
            #expect(chat.lostSendEntry(row) == nil)
        }
        #expect(chat.queuedMessages.isEmpty && h.client.calls("prompt.submit").count == 1)
    }

    @Test func restoredLinkedAutoNeedsFreshPermissionBeforeDispatch() async throws {
        let h = try await open(linked: true), root = BotsTest.tempDirectory()
        let chat = h.session!
        defer { chat.stopObserving() }
        chat.linkedCanSubmit = nil
        chat.validateLinkedSend = { false }
        chat.queueStash = QueueStash(base: root)
        chat.keepQueue()
        let item = QueuedMessage(id: chat.nextQueuedId(inline: true, auto: true), text: "Blue")
        chat.queuedMessages = [item]
        try #require(chat.stashQueue(immediate: true))
        chat.releaseStashedQueue()
        chat.queuedMessages = []
        chat.queueStash = QueueStash(base: root)
        chat.claimStashedQueue()
        try #require(chat.queuedMessages == [item] && chat.turn.busy && chat.turn.turnLive)
        chat.unparkQueue()
        chat.drainQueueHead()
        #expect(chat.submittingQueueId == nil && chat.queuedMessages == [item])
        chat.turn.busy = false
        chat.turn.turnLive = false
        chat.drainQueueHead()
        try #require(await waitUntil { !h.drafts.isEmpty })
        chat.drainQueueHead()
        #expect(h.drafts.map(\.0) == ["Blue"])
        #expect(chat.linkedAccepted == nil && chat.queuedMessages.isEmpty)
        #expect(h.client.calls("prompt.submit").isEmpty && h.client.calls("session.redirect").isEmpty)
        #expect(QueueStash.load(accountId: chat.account.id, base: root)[chat.layoutScope]?.items.isEmpty != false)
    }

    @Test(arguments: ["after", "refused"])
    func linkedComposerKeepsNewerWordsOnTheSource(_ outcome: String) async throws {
        let pair = try await LinkedDeliveryTests.Pair(.linked, outcome)
        defer { pair.done() }
        let chat = pair.chat!
        chat.deliveryTimes = [.seconds(30)]
        chat.applyServerQueue(from: ["queue_held": false, "pending": []])
        chat.turn.busy = true
        chat.turn.turnLive = true
        chat.activeExecutionGeneration = nil
        try #require(chat.acceptsLinkedFollowUp)
        chat.linkedSend?("Blue", .auto)
        pair.model.draft = "Green"
        try #require(await waitUntil { pair.calls.count == 1 && chat.submittingQueueId == nil })
        chat.flushChanges()
        let input = try #require(pair.calls.first?.params)
        #expect(input["queued"] == true && input["api_text"] != nil)
        #expect(input["session_id"] == .string(pair.id))
        #expect(pair.peer.calls("session.redirect").isEmpty)
        #expect(pair.model.draft == (outcome == "refused" ? "Blue\nGreen" : "Green"))
        #expect(chat.deliveryHeld == (outcome == "after"))
        #expect(chat.queuedMessages.isEmpty && chat.linkedAccepted == nil)
    }

    @Test func withdrawalWinsWhileTheReceiptReadIsInFlight() async throws {
        let h = try await open(), receipt = Latch(), cancel = Latch()
        let chat = h.session!, sid = try #require(chat.runtimeSessionId)
        defer { receipt.open(); cancel.open(); chat.stopObserving() }
        await h.emit([h.event("message.start", ["admission_id": "first", "display_kind": "async_delegation_complete"])])
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit": return ["admission_id": "blue"]
            case "prompt.receipt":
                try await receipt.wait()
                return ["status": "queued", "admission_id": "blue", "ref": ["session_id": .string(sid)]]
            case "prompt.cancel":
                try await cancel.wait()
                return ["status": "terminal", "outcome": "cancelled", "execution_generation": 0, "admission_id": "blue"]
            default: return [:]
            }
        }
        chat.send("Blue", mode: .auto)
        try #require(await waitUntil { chat.deliveryHeld })
        let row = try #require(h.lastUser?.id)
        #expect(row.hasPrefix("local-user-queued-inline-auto-"))
        chat.scheduleDeliveryChecks(wake: true)
        try #require(await waitUntil { h.client.calls("prompt.receipt").count == 1 })
        chat.withdraw(row)
        try #require(await waitUntil { h.client.calls("prompt.cancel").count == 1 })
        receipt.open()
        try #require(await waitUntil { !chat.deliveryReading })
        #expect(chat.deliveryHeld && chat.withdrawingIds.contains(row) && h.drafts.isEmpty)
        cancel.open()
        try #require(await waitUntil { !chat.withdrawingIds.contains(row) })
        #expect(h.drafts.map(\.0) == ["Blue"] && chat.indexById[row] == nil && chat.lostSendEntry(row) == nil)
        #expect(h.client.calls("prompt.submit").count == 1 && chat.activeAdmissionId == "first")
    }

    /// A linked Bot mid-reply whose gateway answers `held` only once the gate opens, and then loses the answer.
    private func replying(_ held: String?, gate: Latch, correcting: Bool) async throws -> LinkedDeliveryTests.Pair {
        let pair = try await LinkedDeliveryTests.Pair(.linked, "closing")
        let id = pair.id
        pair.peer.onCall { method, params in
            if method == held {
                try await gate.wait()
                throw RPCError.connectionLost(method)
            }
            switch method {
            case "profiles.list":
                return ["profiles": [["name": "default", "display_name": "Otto", "canonical_session": ["id": .string(id)]]]]
            case "session.resume", "session.activate":
                return ["session_id": .string(id), "stored_session_id": .string(id), "profile": "default",
                        "running": false, "messages": [], "info": [:]]
            case "session.redirect", "session.steer": return ["status": "rejected", "delivered": false]
            case "prompt.submit": return ["status": "started", "admission_id": params["submission_id"] ?? "ok"]
            default: return [:]
            }
        }
        let chat = pair.chat!
        chat.deliveryTimes = [.seconds(30)]
        chat.applyServerQueue(from: ["queue_held": false, "pending": []])
        chat.turn.busy = true
        chat.turn.turnLive = true
        chat.activeExecutionGeneration = correcting ? 7 : nil
        try #require(chat.acceptsLinkedFollowUp)
        return pair
    }

    @Test(arguments: [false, true])
    func closingDuringTheSourceCheckKeepsOneCopy(refusedFirst: Bool) async throws {
        let gate = Latch()
        let pair = try await replying(nil, gate: gate, correcting: refusedFirst)
        let opener = LinkedBotChat(links: pair.links, source: pair.source, row: pair.row, readOnly: false)
        defer { gate.open(); opener.stop(); pair.done() }
        let chat = pair.chat!, scope = chat.layoutScope, account = pair.peer.account.id
        var checking = false
        chat.validateLinkedSend = { checking = true; try await gate.wait(); return true }
        chat.linkedSend?("Blue", .auto)
        try #require(await waitUntil { checking && chat.submittingQueueId != nil })
        #expect(pair.peer.calls("session.redirect").count == (refusedFirst ? 1 : 0))
        #expect(chat.stashQueue(immediate: true))
        #expect(QueueStash.load(accountId: account)[scope]?.items.isEmpty != false)
        #expect(LostSends.shared.first(accountId: account, profile: "default", chatId: pair.id) == nil)
        pair.model.stop()
        gate.open()
        try #require(await waitUntil { chat.submittingQueueId == nil })
        await opener.start()
        let next = try #require(opener.live)
        try #require(await waitUntil { next.openSettled })
        #expect(opener.draft == "Blue" && next.queuedMessages.isEmpty && pair.calls.isEmpty)
        next.linkedSend?(opener.draft, .auto)
        try #require(await waitUntil { !pair.calls.isEmpty })
        try await Task.sleep(for: .milliseconds(200))
        #expect(Set(pair.calls.compactMap { $0.params["submission_id"]?.string }).count == 1)
        #expect(pair.words.allSatisfy { $0 == "Blue" } && opener.draft.isEmpty)
    }

    @Test(arguments: ["prompt.submit", "session.redirect"])
    func closingAfterDispatchLeavesOnlyNewerWordsInTheDraft(method: String) async throws {
        let gate = Latch()
        let pair = try await replying(method, gate: gate, correcting: method == "session.redirect")
        let opener = LinkedBotChat(links: pair.links, source: pair.source, row: pair.row, readOnly: false)
        defer { gate.open(); opener.stop(); pair.done() }
        let chat = pair.chat!, account = pair.peer.account.id
        chat.linkedSend?("Blue", .auto)
        pair.model.draft = "Green"
        try #require(await waitUntil { pair.peer.calls(method).count == 1 })
        #expect(LostSends.load(accountId: account).values.joined().map(\.text) == ["Blue"])
        pair.model.stop()
        gate.open()
        try #require(await waitUntil { chat.submittingQueueId == nil && chat.typedSteerCount == 0 })
        await opener.start()
        let next = try #require(opener.live)
        try #require(await waitUntil { next.openSettled && next.messages.contains { $0.role == .user } })
        #expect(opener.draft == "Green" && next.queuedMessages.isEmpty)
        let rows = next.messages.filter { $0.role == .user }
        #expect(rows.map(\.plainText) == ["Blue"] && rows.first?.error == LiveChatSession.unconfirmedMark)
        try await Task.sleep(for: .milliseconds(200))
        #expect(pair.peer.calls(method).count == 1)
        #expect(pair.peer.calls("prompt.submit").count + pair.peer.calls("session.redirect").count == 1)
    }
}
