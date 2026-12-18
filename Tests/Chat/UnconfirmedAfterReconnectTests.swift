// An idle send whose answer is lost because the link closed (1001) under it. The gateway took the message and started
// a turn, so after the link is back the chat shows it once, unmarked, and Send Again does not send it a second time.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("An idle send Hermes took across a reconnect shows once", .serialized)
@MainActor
struct UnconfirmedAfterReconnectTests {
    /// What the gateway says when the app asks again after the link is back.
    enum Server: String, CaseIterable, Sendable {
        case runningWithPrompt      // the snapshot names the turn's prompt
        case runningToolsOnly       // running, nothing streamed yet, the snapshot carries no prompt
        case runningOtherPrompt     // running, but the snapshot's prompt is a different, earlier one
        case turnEnded              // the whole turn finished meanwhile
        case runtimeGone            // the runtime was reaped: resume answers
    }

    nonisolated private static let ready: JSONValue = ["heartbeat": true, "change_events": true, "replay_epoch": "e1"]
    nonisolated private static let text = "check the build logs"
    private let now = Date().timeIntervalSince1970

    private func earlier() -> [JSONValue] {
        [["role": "user", "content": "hello", "row_id": 10, "timestamp": .number(now - 600)],
         ["role": "assistant", "content": "hi", "row_id": 11, "timestamp": .number(now - 599), "finish_reason": "stop"]]
    }

    /// The chat as Hermes stores it once it took the message: the prompt, then a tool step (and, ended, the reply).
    private func stored(ended: Bool) -> [JSONValue] {
        var rows = earlier() + [
            ["role": "user", "content": .string(Self.text), "row_id": 12, "timestamp": .number(now + 1)],
            ["role": "assistant", "content": "", "row_id": 13, "timestamp": .number(now + 2), "finish_reason": "tool_calls",
             "tool_calls": [["id": "t1", "type": "function", "function": ["name": "terminal", "arguments": "{\"command\":\"ls\"}"]]]],
            ["role": "tool", "content": "{\"output\":\"ok\",\"exit_code\":0}", "tool_call_id": "t1", "row_id": 14, "timestamp": .number(now + 3)],
        ]
        if ended { rows.append(["role": "assistant", "content": "All clean.", "row_id": 15, "timestamp": .number(now + 4), "finish_reason": "stop"]) }
        return rows
    }

    private func setAll(_ h: ChatHarness, _ rows: [JSONValue]) {
        h.setPage("24", rows: rows)
        h.setPage("120", rows: rows)
        h.setPage("1", rows: [rows.last!])
    }

    nonisolated private static func snapshot(_ server: Server) -> JSONValue {
        switch server {
        case .runningWithPrompt:
            return ["session_id": "5cc537d1", "running": true, "inflight": ["user": .string(Self.text), "assistant": "", "streaming": true]]
        case .runningToolsOnly:
            return ["session_id": "5cc537d1", "running": true]
        case .runningOtherPrompt:
            return ["session_id": "5cc537d1", "running": true, "inflight": ["user": "hello", "assistant": "", "streaming": true]]
        case .turnEnded, .runtimeGone:
            return ["session_id": "5cc537d1", "running": .bool(server == .runtimeGone)]
        }
    }

    /// Sends, loses the answer to a close, and returns the chat with the link back and the gateway holding the message.
    private func lostIdleSend(_ server: Server, store: LostSends, reconnectFirst: Bool = false) async throws -> (ChatHarness, LiveChatSession) {
        let h = try ChatHarness(ready: Self.ready)
        setAll(h, earlier())
        let s = h.make()
        s.lostSends = store
        #expect(await h.open())
        let hold = Mutex(true)
        h.client.onCall { method, _ in
            switch method {
            case "prompt.submit":
                while hold.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
                throw RPCError.connectionLost("prompt.submit")
            case "session.activate":
                if server == .runtimeGone { throw RPCError(code: 4001, message: "session not found", data: nil) }
                return Self.snapshot(server)
            case "session.resume": return Self.snapshot(server)
            default: return [:]
            }
        }
        s.send(Self.text)
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        func comeBack() async {
            h.client.setConnection(.reconnecting(attempt: 1))
            _ = await waitUntil { s.linkIsAway }
            h.client.setConnection(.ready)
            h.client.setReady(Self.ready)
            let before = h.client.calls("session.activate").count
            _ = await waitUntil(timeout: .seconds(10)) { h.client.calls("session.activate").count > before }
            _ = await waitUntil(timeout: .seconds(10)) { !ChatReconnectState.of(s).running }       // the reconnect has ended
        }
        if reconnectFirst {
            // The reconnect lands first; the answer's loss is only noticed after it (the call waited on the new socket).
            setAll(h, stored(ended: server == .turnEnded))      // the gateway took it: stored, and a turn runs (or ran)
            await comeBack()
            hold.withLock { $0 = false }
        } else {
            hold.withLock { $0 = false }       // the close fails the call at once …
            #expect(await waitUntil { s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } })
            _ = await waitUntil { s.reconcilingSends.isEmpty }  // (the read at the mark finds nothing stored yet)
            setAll(h, stored(ended: server == .turnEnded))      // the gateway took it
            await comeBack()                   // … and the link comes back
        }
        _ = await waitUntil(timeout: .seconds(15)) { !s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } && s.reconcilingSends.isEmpty }
        s.flushChanges()
        return (h, s)
    }

    private func copies(_ s: LiveChatSession) -> [ChatMessage] { s.messages.filter { $0.role == .user && $0.plainText == Self.text } }

    @Test(arguments: Server.allCases, [false, true])
    func theGatewaysCopyClearsTheMark(server: Server, reconnectFirst: Bool) async throws {
        let store = LostSends(base: BotsTest.tempDirectory())
        let (h, s) = try await lostIdleSend(server, store: store, reconnectFirst: reconnectFirst)
        #expect(copies(s).count == 1, "\(server) first=\(reconnectFirst)")
        #expect(copies(s).first?.error == nil, "\(server) first=\(reconnectFirst)")
        #expect(store.entries(accountId: h.client.account.id, profile: h.profile, chatId: h.stored).isEmpty, "\(server) first=\(reconnectFirst)")
        #expect(h.client.calls("prompt.submit").count == 1)
    }

    /// Send Again on a mark that is still shown looks first and does not send what the gateway holds.
    @Test func sendAgainLooksFirst() async throws {
        let h = try ChatHarness(ready: Self.ready)
        setAll(h, earlier())
        let s = h.make()
        #expect(await h.open())
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError.connectionLost("prompt.submit") }
            return [:]
        }
        s.send(Self.text)
        #expect(await waitUntil { s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } })
        setAll(h, stored(ended: false))       // Hermes took it, nothing told this screen
        let bubble = try #require(h.lastUser)
        s.sendAgain(bubble.id)
        _ = await waitUntil(timeout: .seconds(15)) { copies(s).first?.error == nil && s.sendAgainChecking.isEmpty }
        #expect(h.client.calls("prompt.submit").count == 1, "no second copy sent")
        #expect(copies(s).count == 1 && copies(s).first?.error == nil)

        // Not stored: it goes out again, once.
        let h2 = try ChatHarness(ready: Self.ready)
        setAll(h2, earlier())
        let s2 = h2.make()
        #expect(await h2.open())
        let lose = Mutex(true)
        h2.client.onCall { method, _ in
            if method == "prompt.submit", lose.withLock({ $0 }) { throw RPCError.connectionLost("prompt.submit") }
            return method == "prompt.submit" ? ["status": "streaming", "user_row_id": 12] : [:]
        }
        s2.send(Self.text)
        #expect(await waitUntil { s2.messages.contains { $0.error == LiveChatSession.unconfirmedMark } })
        lose.withLock { $0 = false }
        s2.sendAgain(try #require(h2.lastUser).id)
        #expect(await waitUntil { h2.client.calls("prompt.submit").count == 2 })
        #expect(await waitUntil { h2.lastUser?.isPending == false })
        #expect(copies(s2).count == 1 && copies(s2).first?.error == nil)
    }

    /// A read that fails says nothing about delivery: the message is not sent a second time, and the person is told.
    @Test func sendAgainWaitsWhenTheStoredChatCannotBeRead() async throws {
        let h = try ChatHarness(ready: Self.ready)
        setAll(h, earlier())
        let s = h.make()
        #expect(await h.open())
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError.connectionLost("prompt.submit") }
            return [:]
        }
        s.send(Self.text)
        #expect(await waitUntil { s.messages.contains { $0.error == LiveChatSession.unconfirmedMark } })
        h.client.onRest { path, _ in throw HTTPError(status: 503, body: "down \(path)") }
        s.sendAgain(try #require(h.lastUser).id)
        #expect(await waitUntil { h.notices.contains { $0.hasPrefix("Couldn’t check") } })
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(copies(s).count == 1 && copies(s).first?.error == LiveChatSession.unconfirmedMark)
    }
}
