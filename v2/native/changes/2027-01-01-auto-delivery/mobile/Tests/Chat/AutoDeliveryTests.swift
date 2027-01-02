import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct AutoDeliveryTests {
    private func linked() async throws -> (ChatHarness, LiveChatSession) {
        let h = try ChatHarness(stored: UUID().uuidString, ready: ["session_authority": true])
        h.setPage("24", rows: [])
        let chat = h.make()
        chat.usesLinkedDraft = true
        try #require(await h.open())
        chat.applyServerQueue(from: ["queue_held": false, "pending": []])
        await h.emit([h.event("message.start", ["admission_id": "first"])])
        chat.activeExecutionGeneration = 7
        chat.linkedCanSubmit = { true }
        return (h, chat)
    }

    @Test(arguments: [SendWhileBusy.auto, .steer, .queue])
    func linkedFollowUpSettlesOnlyItsOwnReceipt(mode: SendWhileBusy) async throws {
        let (h, chat) = try await linked()
        defer { chat.stopObserving() }
        h.client.onCall { method, _ in
            switch method {
            case "session.redirect", "session.steer": return ["status": "rejected", "delivered": false]
            case "prompt.submit": return ["status": "queued", "admission_id": "second"]
            default: return [:]
            }
        }
        try #require(chat.acceptsLinkedFollowUp)
        chat.sendLinked("Use green paper", attachments: [], mode: mode, target: chat.linkedReply)
        let row = try #require(chat.linkedSubmission)
        try #require(await waitUntil { chat.linkedAccepted == row })
        #expect(h.client.calls("session.redirect").count == (mode == .queue ? 0 : 1))
        #expect(h.client.calls("prompt.submit").count == 1)
        let prompt = try #require(h.client.calls("prompt.submit").first?.params)
        #expect(prompt["submission_id"] == .string("hq-" + row))
        #expect(prompt["queued"] == true && (prompt["api_text"] != nil) == (mode == .auto))
        #expect(chat.isRunning && chat.queuedMessages.isEmpty && chat.isServerQueueItem("second"))
    }

    @Test(arguments: [SendWhileBusy.auto, .queue])
    func linkedFollowUpRechecksAccessBeforeDelivery(mode: SendWhileBusy) async throws {
        let (h, chat) = try await linked()
        defer { chat.stopObserving() }
        chat.sendLinked("Use blue paper", attachments: [], mode: mode, target: chat.linkedReply)
        chat.linkedCanSubmit = { false }
        try #require(await waitUntil { h.drafts.count == 1 })
        #expect(h.drafts.first?.0 == "Use blue paper")
        #expect(h.client.calls("session.redirect").isEmpty && h.client.calls("prompt.submit").isEmpty)
        #expect(chat.queuedMessages.isEmpty && chat.linkedAccepted == nil)
    }

    @Test(arguments: [false, true])
    func linkedAutoQueuesWhenTheTargetChangedOrWasUnknown(unknown: Bool) async throws {
        let (h, chat) = try await linked()
        defer { chat.stopObserving() }
        if unknown { chat.activeExecutionGeneration = nil }
        let target = chat.linkedReply
        if !unknown { chat.activeExecutionGeneration = 8 }
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            return ["status": "queued", "admission_id": "next"]
        }
        chat.sendLinked("Use blue paper", attachments: [], mode: .auto, target: target)
        let row = try #require(chat.linkedSubmission)
        try #require(await waitUntil { chat.linkedAccepted == row })
        #expect(h.client.calls("session.redirect").isEmpty && h.client.calls("session.steer").isEmpty)
        #expect(h.client.calls("prompt.submit").first?.params["api_text"] != nil)
    }

    @Test(arguments: [false, true])
    func linkedQueueProofSurvivesALostReceipt(history: Bool) async throws {
        let (h, chat) = try await linked()
        defer { chat.stopObserving() }
        let gate = Latch()
        defer { gate.open() }
        h.client.onCall { method, _ in
            guard method == "prompt.submit" else { return [:] }
            try await gate.wait()
            throw RPCError.connectionLost(method)
        }
        chat.sendLinked("Same words", attachments: [], mode: .queue, target: chat.linkedReply)
        let row = try #require(chat.linkedSubmission)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        if history {
            var stored = ChatMessage(id: "stored-12", role: .user, parts: [.text("Same words")], timestamp: Date(), rowId: 12)
            stored.storedInputIds = ["hq-" + row]
            chat.appendMessage(stored)
        } else {
            chat.applyServerQueue(from: ["pending": [["admission_id": "next", "input_id": .string("hq-" + row), "text": "Same words"]]])
            #expect(chat.linkedAccepted == row)
        }
        gate.open()
        try #require(await waitUntil { chat.submittingQueueId == nil })
        chat.acceptLinkedSubmission("earlier-message")
        #expect(chat.linkedAccepted == row && chat.queuedMessages.isEmpty && h.drafts.isEmpty)
        #expect(chat.indexById[row] == nil && h.client.calls("prompt.submit").count == 1)
    }

    @Test(arguments: [false, true])
    func linkedAutoNeverQueuesAfterAnAcceptedOrUncertainRedirect(lost: Bool) async throws {
        let (h, chat) = try await linked()
        defer { chat.stopObserving() }
        h.client.onCall { method, _ in
            guard method == "session.redirect" else { return [:] }
            if lost { throw RPCError.connectionLost(method) }
            return ["status": "redirected"]
        }
        chat.sendLinked("Check the title", attachments: [], mode: .auto, target: chat.linkedReply)
        await chat.typedSteerChain?.value
        let row = try #require(chat.messages.first { $0.id == chat.linkedSubmission })
        #expect(!row.isPending && row.error == (lost ? LiveChatSession.unconfirmedMark : nil))
        #expect(h.client.calls("session.redirect").count == 1)
        #expect(h.client.calls("session.steer").isEmpty && h.client.calls("prompt.submit").isEmpty)
    }

    @Test func followUpBeforeTheFirstReplyStartsGoesToHermesOnce() async throws {
        let h = try ChatHarness(stored: UUID().uuidString, ready: ["session_authority": true])
        h.setPage("24", rows: [])
        let chat = h.make()
        defer { chat.stopObserving() }
        try #require(await h.open())
        chat.applyServerQueue(from: ["queue_held": false, "pending": []])
        let gate = Latch()
        defer { gate.open() }
        h.client.onCall { method, params in
            if method == "session.redirect" { return ["status": "rejected"] }
            guard method == "prompt.submit" else { return [:] }
            if params["queued"] == true { return ["status": "queued", "admission_id": "second"] }
            try await gate.wait()
            return ["status": "started", "admission_id": "first"]
        }
        chat.send("Review the proof", mode: .auto)
        try #require(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        chat.send("Include page numbers", mode: .auto)
        await chat.typedSteerChain?.value
        #expect(h.client.calls("session.redirect").isEmpty)
        #expect(h.client.calls("session.steer").isEmpty)
        #expect(h.client.calls("prompt.submit").count == 1)
        let item = try #require(chat.queuedMessages.first)
        #expect(item.isAuto && item.text == "Include page numbers")
        gate.open()
        await h.emit([h.event("message.start", ["admission_id": "first"])])
        try #require(await waitUntil { chat.isServerQueueItem("second") })
        let calls = h.client.calls("prompt.submit")
        #expect(calls.count == 2)
        let prompt = try #require(calls.last?.params)
        #expect(prompt["queued"] == true && prompt["text"] == .string(item.text))
        #expect(prompt["submission_id"] == .string("hq-" + item.bubbleID))
        #expect(prompt["api_text"]?.string?.hasPrefix("[Hermes HQ Auto]") == true)
        #expect(chat.queuedMessages.isEmpty && chat.isRunning)
    }
}
