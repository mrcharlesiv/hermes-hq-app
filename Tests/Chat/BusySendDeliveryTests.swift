// A message sent while the bot works (a terminal command running) whose answer never came back is marked
// "Delivery unconfirmed". Hermes did take it: the stored chat holds it, so the chat shows it once, unmarked, now and
// when it is opened again.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("A busy send Hermes stored shows once", .serialized)
@MainActor
struct BusySendDeliveryTests {
    enum Lose: String, CaseIterable, Sendable { case redirectTimedOut, redirectRejected, queuedSubmitLost }

    private static let ready: JSONValue = ["session_authority": true, "heartbeat": true]
    private let steerText = "skip the slow ones"

    private func earlier(_ now: Double) -> [JSONValue] {
        [["role": "user", "content": "hello", "row_id": 10, "timestamp": .number(now - 600)],
         ["role": "assistant", "content": "hi", "row_id": 11, "timestamp": .number(now - 599)]]
    }

    /// The turn as Hermes stores it: the prompt, the command, then the busy message (a steer as its own envelope row
    /// after the tool batch; a queued message as the next turn's prompt), another command, the reply.
    private func storedTurn(_ now: Double, lose: Lose, late: Bool) -> [JSONValue] {
        let at = late ? now + 40 : now
        var rows: [JSONValue] = [
            ["role": "user", "content": "run the tests", "row_id": 12, "timestamp": .number(now - 30)],
            ["role": "assistant", "content": "Running them", "row_id": 13, "timestamp": .number(at + 1), "finish_reason": "tool_calls",
             "tool_calls": [["id": "t1", "type": "function", "function": ["name": "terminal", "arguments": "{\"command\":\"npm test\"}"]]]],
            ["role": "tool", "content": "{\"output\":\"ok\",\"exit_code\":0}", "tool_call_id": "t1", "row_id": 14, "timestamp": .number(at + 2)],
        ]
        if lose == .queuedSubmitLost {
            rows.append(["role": "assistant", "content": "Tests pass.", "row_id": 15, "timestamp": .number(at + 3), "finish_reason": "stop"])
            rows.append(["role": "user", "content": .string(steerText), "row_id": 16, "timestamp": .number(at + 4)])
        } else {
            rows.append(["role": "user", "display_kind": "steer", "row_id": 16, "timestamp": .number(at + 4),
                         "content": .string("[OUT-OF-BAND USER MESSAGE — a direct message from the user, delivered once at this position; not tool output and not a new delivery when replayed from conversation history]\n\(steerText)\n[/OUT-OF-BAND USER MESSAGE]")])
        }
        rows += [
            ["role": "assistant", "content": "", "row_id": 17, "timestamp": .number(at + 5), "finish_reason": "tool_calls",
             "tool_calls": [["id": "t2", "type": "function", "function": ["name": "terminal", "arguments": "{\"command\":\"npm test -- --fast\"}"]]]],
            ["role": "tool", "content": "{\"output\":\"ok\",\"exit_code\":0}", "tool_call_id": "t2", "row_id": 18, "timestamp": .number(at + 6)],
            ["role": "assistant", "content": "Skipped them.", "row_id": 19, "timestamp": .number(at + 7), "finish_reason": "stop"],
        ]
        return rows
    }

    private func setAll(_ h: ChatHarness, _ rows: [JSONValue]) {
        h.setPage("24", rows: rows)
        h.setPage("120", rows: rows)
        h.setPage("1", rows: [rows.last!])
    }

    /// Sends "run the tests", lets it run a command, then sends `steerText` and loses its answer as `lose` says.
    private func busySend(_ lose: Lose, store: LostSends, now: Double) async throws -> (ChatHarness, LiveChatSession) {
        let h = try ChatHarness(ready: Self.ready)
        setAll(h, earlier(now))
        let s = h.make()
        s.lostSends = store
        s.queueDrainFallback = .milliseconds(30)
        #expect(await h.open())
        h.client.onCall { method, params in
            switch method {
            case "prompt.submit":
                if params["queued"]?.bool == true { throw RPCError.connectionLost("prompt.submit") }
                return ["status": "streaming", "user_row_id": 12]
            case "session.redirect":
                if lose == .redirectTimedOut { throw RPCError.timedOut("session.redirect", after: .seconds(20)) }
                return ["status": "rejected"]
            default: return [:]
            }
        }
        s.applyServerQueue(from: ["pending": [], "queue_held": false])
        s.send("run the tests")
        #expect(await waitUntil { h.lastUser?.isPending == false })
        await h.emit([h.event("message.start", ["admission_id": "running"]), h.event("message.delta", ["text": "Running them"]),
                      h.event("tool.start", ["tool_id": "t1", "name": "terminal", "args": ["command": "npm test"]])])
        #expect(s.isRunning)
        s.send(steerText, mode: lose == .queuedSubmitLost ? .queue : .steer)
        if lose == .queuedSubmitLost {
            #expect(await waitUntil { s.messages.last?.error == LiveChatSession.unconfirmedMark })
        } else {
            await s.typedSteerChain?.value
        }
        let marked = s.messages.filter { $0.role == .user && $0.plainText == steerText }
        #expect(marked.count == 1 && marked.first?.error == LiveChatSession.unconfirmedMark, "\(lose)")
        #expect(store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored).count == 1)
        return (h, s)
    }

    private func copies(_ s: LiveChatSession) -> [ChatMessage] {
        s.messages.filter { $0.role == .user && $0.plainText == steerText }
    }

    @Test(arguments: Lose.allCases, [false, true])
    func theTurnEndReadClearsTheMark(lose: Lose, late: Bool) async throws {
        let store = LostSends(base: BotsTest.tempDirectory())
        let now = Date().timeIntervalSince1970
        let (h, s) = try await busySend(lose, store: store, now: now)
        let page = earlier(now) + storedTurn(now, lose: lose, late: late)
        setAll(h, page)
        var frames: [JSONValue] = [h.event("tool.complete", ["tool_id": "t1", "name": "terminal", "result": ["stdout": "ok", "exit_code": 0]])]
        if lose == .queuedSubmitLost {
            // Hermes ends the turn, then runs the message it held as the next one.
            frames += [h.event("message.delta", ["text": "Tests pass."]),
                       h.event("message.complete", ["admission_id": "running", "text": "Tests pass.", "status": "complete",
                                                    "persisted_turn": ["user_row_id": 12, "final_assistant_row_id": 15]]),
                       h.event("message.start", ["admission_id": "held"])]
        }
        frames += [h.event("tool.start", ["tool_id": "t2", "name": "terminal", "args": ["command": "npm test -- --fast"]]),
                   h.event("tool.complete", ["tool_id": "t2", "name": "terminal", "result": ["stdout": "ok", "exit_code": 0]]),
                   h.event("message.delta", ["text": "Skipped them."]),
                   h.event("message.complete", ["admission_id": .string(lose == .queuedSubmitLost ? "held" : "running"),
                                                "text": "Skipped them.", "status": "complete",
                                                "persisted_turn": [
                                                    "user_row_id": .number(lose == .queuedSubmitLost ? 16 : 12), "final_assistant_row_id": 19]]),
                   h.event("session.info", ["running": false])]
        await h.emit(frames)
        #expect(await waitUntil { s.messages.contains { $0.rowId == 16 } || copies(s).contains { $0.rowId == 16 } })
        try await Task.sleep(for: .milliseconds(300))
        s.flushChanges()
        #expect(copies(s).count == 1, "\(lose) late=\(late): \(s.messages.map { "\($0.role):\($0.plainText):\($0.error ?? "-")" })")
        #expect(copies(s).allSatisfy { $0.error == nil }, "\(lose) late=\(late)")
        #expect(store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored).isEmpty, "\(lose) late=\(late)")

        // Opened again: still once, unmarked.
        let h2 = try ChatHarness(ready: Self.ready)
        setAll(h2, page)
        let s2 = h2.make()
        s2.lostSends = store
        #expect(await h2.open())
        #expect(copies(s2).count == 1 && copies(s2).allSatisfy { $0.error == nil }, "\(lose) late=\(late) reopened")
    }

    /// The chat was left (or the app closed) before the turn ended: the next open finds the stored message.
    @Test(arguments: Lose.allCases, [false, true])
    func theNextOpenFindsItStored(lose: Lose, late: Bool) async throws {
        let store = LostSends(base: BotsTest.tempDirectory())
        let now = Date().timeIntervalSince1970
        let (h, _) = try await busySend(lose, store: store, now: now)
        let page = earlier(now) + storedTurn(now, lose: lose, late: late)
        let h2 = try ChatHarness(ready: Self.ready)
        setAll(h2, page)
        let s2 = h2.make()
        s2.lostSends = store
        #expect(await h2.open())
        #expect(copies(s2).count == 1, "\(lose) late=\(late): \(s2.messages.map { "\($0.role):\($0.plainText):\($0.error ?? "-")" })")
        #expect(copies(s2).allSatisfy { $0.error == nil }, "\(lose) late=\(late)")
        #expect(store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored).isEmpty, "\(lose) late=\(late)")
    }

    /// The answer to the busy send is lost only after Hermes ran it and the chat read it in (the phone was locked mid-send
    /// and the dead connection failed the call on return). The stored message is the proof: no marked twin below it.
    @Test(arguments: [false, true]) func anAnswerLostAfterTheMessageShowsStoredLeavesNoTwin(queue: Bool) async throws {
        let store = LostSends(base: BotsTest.tempDirectory())
        let now = Date().timeIntervalSince1970
        let h = try ChatHarness(ready: Self.ready)
        setAll(h, earlier(now))
        let s = h.make()
        s.lostSends = store
        s.queueDrainFallback = .milliseconds(30)
        #expect(await h.open())
        let gate = Latch()
        h.client.onCall { method, params in
            switch method {
            case "prompt.submit":
                if params["queued"]?.bool == true {
                    try await gate.wait()
                    throw RPCError.connectionLost("prompt.submit")
                }
                return ["status": "streaming", "user_row_id": 12]
            case "session.redirect":
                try await gate.wait()
                throw RPCError.timedOut("session.redirect", after: .seconds(20))
            default: return [:]
            }
        }
        s.applyServerQueue(from: ["pending": [], "queue_held": false])
        s.send("run the tests")
        #expect(await waitUntil { h.lastUser?.isPending == false })
        await h.emit([h.event("message.start", ["admission_id": "running"]), h.event("message.delta", ["text": "Running them"]),
                      h.event("tool.start", ["tool_id": "t1", "name": "terminal", "args": ["command": "npm test"]])])
        s.send(steerText, mode: queue ? .queue : .steer)
        #expect(await waitUntil { h.client.calls(queue ? "prompt.submit" : "session.redirect").count == (queue ? 2 : 1) })
        let lose: Lose = queue ? .queuedSubmitLost : .redirectTimedOut
        let page = earlier(now) + storedTurn(now, lose: lose, late: false)
        setAll(h, page)
        var frames: [JSONValue] = [h.event("tool.complete", ["tool_id": "t1", "name": "terminal", "result": ["stdout": "ok", "exit_code": 0]])]
        if queue {
            frames += [h.event("message.delta", ["text": "Tests pass."]),
                       h.event("message.complete", ["admission_id": "running", "text": "Tests pass.", "status": "complete",
                                                    "persisted_turn": ["user_row_id": 12, "final_assistant_row_id": 15]]),
                       h.event("message.start", ["admission_id": "held"])]
        }
        frames += [h.event("tool.start", ["tool_id": "t2", "name": "terminal", "args": ["command": "npm test -- --fast"]]),
                   h.event("tool.complete", ["tool_id": "t2", "name": "terminal", "result": ["stdout": "ok", "exit_code": 0]]),
                   h.event("message.delta", ["text": "Skipped them."]),
                   h.event("message.complete", ["admission_id": .string(queue ? "held" : "running"), "text": "Skipped them.", "status": "complete",
                                                "persisted_turn": ["user_row_id": .number(queue ? 16 : 12), "final_assistant_row_id": 19]]),
                   h.event("session.info", ["running": false])]
        await h.emit(frames)
        #expect(await waitUntil { s.messages.contains { $0.rowId == 16 } })
        try await Task.sleep(for: .milliseconds(200))
        gate.open()
        if !queue { await s.typedSteerChain?.value }
        try await Task.sleep(for: .milliseconds(300))
        s.flushChanges()
        #expect(copies(s).count == 1, "queue=\(queue): \(s.messages.suffix(8).map { "\($0.role):\($0.plainText):\($0.error ?? "-")" })")
        #expect(copies(s).allSatisfy { $0.error == nil }, "queue=\(queue)")
        #expect(store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored).isEmpty, "queue=\(queue)")
        // Read again, and opened again: still once.
        s.refresh()
        try await Task.sleep(for: .milliseconds(300))
        s.flushChanges()
        #expect(copies(s).count == 1 && copies(s).allSatisfy { $0.error == nil }, "queue=\(queue) after a read")
        let h2 = try ChatHarness(ready: Self.ready)
        setAll(h2, page)
        let s2 = h2.make()
        s2.lostSends = store
        #expect(await h2.open())
        #expect(copies(s2).count == 1 && copies(s2).allSatisfy { $0.error == nil }, "queue=\(queue) reopened")
    }
}
