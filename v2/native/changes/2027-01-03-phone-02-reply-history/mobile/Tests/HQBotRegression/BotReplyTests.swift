// [bot-reply] A turn another bot starts: its answer goes back to that bot, so the person's chat never shows it.
// Demo names and invented words only.

import Foundation
import os
import Testing
@testable import HermesHQNative

@Suite("Bot reply withheld", .serialized)
@MainActor
struct BotReplyTests {
    private static let answer = "Wren, the greenhouse vents are open and the log is saved."
    private static let ask: JSONValue = ["role": "user", "content": "How is the garden?", "row_id": 10, "timestamp": 1_791_590_010]
    private static let told: JSONValue = ["role": "assistant", "content": "All watered.", "row_id": 11, "timestamp": 1_791_590_011]

    private static func incoming(_ delivery: String) -> JSONValue {
        ["role": "user", "content": "Message from Wren: are the vents open?", "row_id": 12, "timestamp": 1_791_590_012,
         "display_kind": "internal_notification", "platform_message_id": .string(delivery)]
    }
    private static func marker(_ admission: String) -> JSONValue {
        ["role": "assistant", "content": "[SILENT]", "row_id": 13, "timestamp": 1_791_590_013,
         "display_metadata": ["bot_reply_withheld": true, "silence_admission_id": .string(admission)]]
    }
    private static var report: JSONValue {
        ["role": "assistant", "content": .string(answer), "row_id": 13, "timestamp": 1_791_590_013]
    }

    private func opened() async throws -> ChatHarness {
        let h = try ChatHarness()
        h.setPage("24", rows: [Self.ask, Self.told])
        let s = h.make()
        s.botReplyDelays = [.zero, .milliseconds(20)]
        #expect(await h.open())
        return h
    }

    private func words(_ h: ChatHarness) -> [String] {
        h.session.messages.filter { $0.role == .assistant }.map { m in
            m.parts.compactMap { if case .text(let t) = $0 { return t } else { return nil } }.joined()
        }
    }

    private func frame(_ h: ChatHarness, _ type: String, admission: String, _ payload: [String: JSONValue] = [:]) -> JSONValue {
        ["jsonrpc": "2.0", "method": "event",
         "params": ["type": .string(type), "session_id": .string(h.session.runtimeSessionId ?? ""),
                    "admission_id": .string(admission), "payload": .object(payload)]]
    }

    private func complete(_ h: ChatHarness, admission: String, delivery: String?, text: String = answer) -> JSONValue {
        var persisted: [String: JSONValue] = ["final_assistant_row_id": 13]
        if let delivery { persisted["submission_id"] = .string(delivery) }
        return frame(h, "message.complete", admission: admission,
                     ["status": "complete", "text": .string(text), "admission_id": .string(admission),
                      "persisted_turn": .object(persisted)])
    }

    @Test(arguments: [false, true]) func storedDisplayWinsOverTheFrame(null: Bool) async throws {
        let h = try await opened()
        let row: JSONValue = ["role": "assistant", "content": "Report", "row_id": 13, "timestamp": 1_791_590_013,
                              "display_content": null ? .null : .string("Summary")]
        let expected = null ? "Report" : "Summary"
        h.setPage("24", rows: [Self.ask, Self.told, Self.incoming("bot:0c"), row])
        var replies: [String] = []
        h.session.onReplyCompleted = { replies.append($0) }
        await h.emit([frame(h, "message.start", admission: "adm-c"), complete(h, admission: "adm-c", delivery: "bot:0c", text: "Raw frame")])
        #expect(await waitUntil { h.session.flushChanges(); return words(h).last == expected })
        #expect(replies == [expected])
        #expect(Hydration.fold([row]).messages.last?.plainText == expected)
        #expect(SessionLatestRules.latestMessage([row])?.text == expected)
    }

    @Test func pendingAdmissionsBelongToTheirConnection() throws {
        let a = try ChatHarness(), b = try ChatHarness()
        BotReply.note(client: a.client, pending: [["admission_id": "same", "input_id": "bot:abc", "status": "running"]])
        #expect(BotReply.known("same", client: a.client) == "bot:abc")
        #expect(BotReply.known("same", client: b.client) == nil)
    }

    /// Both shapes of a teammate turn: the words only in `message.complete`, or streamed first. With the turn listed in
    /// `session.info`'s pending, no word of it is ever in the chat.
    @Test(arguments: [false, true]) func theAnswerIsNeverShown(streamed: Bool) async throws {
        let h = try await opened()
        var completed: [String] = []
        h.session.onReplyCompleted = { completed.append($0) }
        let admission = "adm-\(streamed)", delivery = "bot:0a\(streamed ? 1 : 0)f"
        h.setPage("24", rows: [Self.ask, Self.told, Self.incoming(delivery), Self.marker(admission)])
        await h.emit([h.event("session.info", ["running": true, "pending": [["admission_id": .string(admission),
                                                                             "input_id": .string(delivery), "status": "running"]]]),
                      frame(h, "message.start", admission: admission)])
        if streamed {
            await h.emit([frame(h, "message.delta", admission: admission, ["text": .string(Self.answer)])])
            #expect(!words(h).contains { $0.contains("vents") })
        }
        h.client.emit(frame: complete(h, admission: admission, delivery: delivery))
        for _ in 0..<40 {
            h.session.flushChanges()
            #expect(!words(h).contains { $0.contains("vents") })
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(words(h) == ["All watered."])
        #expect(completed.isEmpty)
        #expect(h.session.messages.allSatisfy { $0.heldReply == nil })
    }

    /// The turn wasn't listed before it ran: what streamed goes as soon as it ends.
    @Test func aStreamedAnswerGoesWhenTheTurnEnds() async throws {
        let h = try await opened()
        h.setPage("24", rows: [Self.ask, Self.told, Self.incoming("bot:0b"), Self.marker("adm-b")])
        await h.emit([frame(h, "message.start", admission: "adm-b"),
                      frame(h, "message.delta", admission: "adm-b", ["text": .string(Self.answer)])])
        await h.emit([complete(h, admission: "adm-b", delivery: "bot:0b")])
        #expect(await waitUntil { h.session.flushChanges(); return words(h) == ["All watered."] })
    }

    /// `bot:` alone hides nothing: a scheduled report delivered that way shows once its stored row is read.
    @Test func aReportDeliveredLikeABotShows() async throws {
        let h = try await opened()
        h.setPage("24", rows: [Self.ask, Self.told, Self.incoming("bot:0c"), Self.report])
        await h.emit([frame(h, "message.start", admission: "adm-c")])
        await h.emit([complete(h, admission: "adm-c", delivery: "bot:0c")])
        #expect(await waitUntil { h.session.flushChanges(); return words(h) == ["All watered.", Self.answer] })
    }

    /// Any other turn is shown from the frame itself, with no read to wait for.
    @Test func yourOwnTurnIsNotDelayed() async throws {
        let h = try await opened()
        h.pages.map.withLock { $0 = [:] }
        await h.emit([frame(h, "message.start", admission: "adm-d"), complete(h, admission: "adm-d", delivery: "turn-9")])
        #expect(words(h) == ["All watered.", Self.answer])
    }

    @Test(arguments: [true, false]) func aFailedReadSaysSoAndCanBeTriedAgain(withheld: Bool) async throws {
        let h = try await opened()
        let admission = "adm-e\(withheld)"
        h.pages.map.withLock { $0 = [:] }
        await h.emit([frame(h, "message.start", admission: admission)])
        await h.emit([complete(h, admission: admission, delivery: "bot:0e")])
        #expect(await waitUntil { h.session.flushChanges(); return h.session.messages.last?.heldReply == .failed })
        #expect(!words(h).contains { $0.contains("vents") })
        let held = try #require(h.session.messages.last?.id)
        let rows = ChatRowBuilder.build(ChatRowBuilder.Input(messages: h.session.messages, isRunning: false, botName: "Otto", expanded: [], scope: "t"))
        #expect(rows.contains { if case .sendState(let s) = $0.kind { return s.actionable && s.leading } else { return false } })
        h.setPage("24", rows: [Self.ask, Self.told, Self.incoming("bot:0e"), withheld ? Self.marker(admission) : Self.report])
        h.session.retryHeldReply(held)
        #expect(await waitUntil {
            h.session.flushChanges()
            return words(h) == (withheld ? ["All watered."] : ["All watered.", Self.answer])
        })
    }

    /// Steps of the turn stay; its words don't.
    @Test func aTurnWithStepsKeepsThemWithoutWords() async throws {
        let h = try await opened()
        h.pages.map.withLock { $0 = [:] }
        await h.emit([frame(h, "message.start", admission: "adm-f"),
                      frame(h, "tool.start", admission: "adm-f", ["tool_id": "t1", "name": "terminal", "args": [:]]),
                      frame(h, "tool.complete", admission: "adm-f", ["tool_id": "t1", "name": "terminal", "result": "ok"]),
                      frame(h, "message.delta", admission: "adm-f", ["text": .string(Self.answer)])])
        await h.emit([complete(h, admission: "adm-f", delivery: "bot:0f")])
        #expect(!words(h).contains { $0.contains("vents") })
        #expect(h.session.messages.contains { $0.parts.contains(where: TranscriptMerge.isTool) })
    }

    /// A turn that didn't say it was a bot's (no submission on the frame): the history read still takes the live
    /// words away instead of keeping them over the silent row.
    @Test func theStoredRowRemovesALiveAnswer() async throws {
        let h = try await opened()
        h.setPage("24", rows: [Self.ask, Self.told, Self.incoming("bot:0g"), Self.marker("adm-g")])
        await h.emit([frame(h, "message.start", admission: "adm-g"),
                      frame(h, "message.delta", admission: "adm-g", ["text": .string(Self.answer)])])
        await h.emit([complete(h, admission: "adm-g", delivery: nil)])
        #expect(await waitUntil { h.session.flushChanges(); return words(h) == ["All watered."] })
    }

    /// The saved copy and a short page that starts inside the other bot's turn: nothing of the exchange is a bubble.
    @Test func aShortPageInsideTheTurnShowsNoAnswer() {
        let folded = Hydration.fold([Self.marker("adm-h")])
        let rows = ChatRowBuilder.build(ChatRowBuilder.Input(messages: folded.messages, isRunning: false, botName: "Otto", expanded: [], scope: "t"))
        #expect(rows.filter(\.isBubble).isEmpty)
    }

    @Test func theVerdictComesFromStoredFields() {
        let identity = BotReply.Identity(finalRow: nil, admission: "adm-i", submission: "bot:0i")
        #expect(BotReply.verdict(rows: [Self.incoming("bot:0i"), Self.marker("adm-i")], identity: identity) == .withheld)
        #expect(BotReply.verdict(rows: [Self.incoming("bot:0i"), Self.report], identity: identity)
                == .visible(row: 13, text: Self.answer))
        #expect(BotReply.verdict(rows: [Self.incoming("bot:0i")], identity: identity) == .unknown)
        #expect(BotReply.verdict(rows: [Self.ask, Self.told], identity: identity) == .unknown)
        // The words alone decide nothing.
        let quoted: JSONValue = ["role": "assistant", "content": "[SILENT]", "row_id": 13]
        #expect(!BotReply.isWithheld(quoted))
    }

    /// The row an event names must be the turn's answer: a step that calls tools, or one without words, proves nothing.
    @Test func aToolStepRowProvesNoAnswer() {
        let identity = BotReply.Identity(finalRow: 13, admission: "adm-t", submission: "bot:0t")
        let step: JSONValue = ["role": "assistant", "content": "Looking at the vents.", "row_id": 13,
                               "tool_calls": [["id": "call_1", "type": "function"]]]
        let empty: JSONValue = ["role": "assistant", "content": "  ", "row_id": 13]
        #expect(BotReply.verdict(rows: [Self.incoming("bot:0t"), step], identity: identity) == .unknown)
        #expect(BotReply.verdict(rows: [Self.incoming("bot:0t"), empty], identity: identity) == .unknown)
        #expect(BotReply.verdict(rows: [Self.incoming("bot:0t"), Self.report], identity: identity)
                == .visible(row: 13, text: Self.answer))
    }

    /// A saved gateway beside the one on screen: the alert that waited for the stored row is dropped when that gateway
    /// was signed out or switched away meanwhile.
    @Test(arguments: ["stays", "signedOut", "removed", "promoted"]) func aWaitingAlertKeepsToItsSignIn(after: String) async throws {
        let client = FakeGatewayClient()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let row = try JSONEncoder().encode(JSONValue.object(["messages": .array([Self.incoming("bot:0p"), Self.report])]))
        client.onRest { path, _ in
            guard path.hasSuffix("/messages") else { return Data("{}".utf8) }
            return reads.withLock { $0 += 1; return $0 } == 1 ? Data(#"{"messages":[]}"#.utf8) : row   // decided on the retry
        }
        var alerts: [String?] = []
        let context = SecondaryGatewayContext(account: client.account, cacheDirectory: BotsTest.tempDirectory(),
                                              readOnlyGateway: false, hasSession: true, isSleepingCloud: false,
                                              isParkedAuth: false, onUpdate: {}, onAuthParked: { _ in },
                                              onTurnEnd: { _, event, _, _ in alerts.append(event.payload["text"]?.string) })
        defer { context.tearDown(shutdownClient: true) }
        context.attachLive(client: client, active: true, occluded: false, powerSaving: false, listVisible: false)
        #expect(await waitUntil { client.subscriberCount > 0 })
        client.emit(GatewayEvent(type: "message.complete", sessionId: "r1", seq: nil,
                                 payload: ["status": "complete", "text": "Raw frame", "stored_session_id": "s1",
                                           "persisted_turn": ["submission_id": "bot:0p", "final_assistant_row_id": 13]]))
        #expect(await waitUntil { reads.withLock { $0 } == 1 })
        switch after {
        case "signedOut": client.setConnection(.signedOut(reason: "revoked"))
        case "removed": context.stopLive(shutdownClient: true)
        case "promoted": _ = context.detachForPromotion()
        default: break
        }
        try await Task.sleep(for: .milliseconds(1800))
        #expect(alerts == (after == "stays" ? [Self.answer] : []))
    }
}
