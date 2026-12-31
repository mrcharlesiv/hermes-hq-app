import Foundation
import Testing
@testable import HermesHQNative

/// Legacy JSON-RPC responses have no receipt. Hermes removes the srq before
/// resolving its queue entry, so the answering socket need not get a cancel.
@MainActor struct LegacyApprovalClosureTests {
    private let client = PromptFakeClient()
    private let session = "runtime"
    private static let empty: JSONValue = ["open_requests": [], "truncated": false, "events": []]

    private func makeCenter() -> ServerRequestCenter {
        client.setReady(["desktop_contract": 8])
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        center.bound(runtime: session, previous: nil, profile: "default", profileParam: "default", storedId: session)
        return center
    }

    private func deliver(_ center: ServerRequestCenter, _ key: String) {
        center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: session, seq: nil, payload: [
            "id": .string("srq-" + key), "method": "approval", "epoch": 1,
            "params": ["session_id": .string(session), "request_id": .string(key),
                       "command": "echo demo", "choices": ["once", "deny"]]
        ]))
    }

    private func snapshot(_ open: JSONValue, pending: JSONValue = ["approvals": []]) {
        client.onCall { method, _ in
            if method == "session.events.since" { return open }
            if method == "approval.pending" { return pending }
            return [:]
        }
    }

    @Test(arguments: ["once", "deny", "peer"])
    func silentClosureLeavesOneNeutralReceiptAndNoSecondWrite(_ source: String) async throws {
        let center = makeCenter()
        defer { center.shutdown() }
        let live = LiveChatSession(client: client, account: client.account, profile: "default", storedSessionId: UUID().uuidString,
                                   title: "Demo", head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        live.runtimeSessionId = session
        live.attachPrompts(center)
        let chat = ChatViewController(session: live)
        // Use the installed controller: constructing another for the same view
        // would fold the same transition twice into their shared receipt store.
        chat.loadViewIfNeeded()
        let controller = try #require(chat.promptsUI)
        defer { withExtendedLifetime(chat) {} }
        deliver(center, "a")
        let logical = try #require(center.entry("srq-a")?.logicalId)
        let target = try #require(center.approvalTarget("srq-a"))
        if source != "peer" {
            #expect(try await center.answerApproval(target, source == "once" ? .once : .deny) == .unconfirmed)
            #expect(center.entry("srq-a")?.state == .unconfirmed)
        }
        snapshot(Self.empty)
        await center.probe(session)
        controller.refresh()
        #expect(center.prompts(for: [session]).approvals.isEmpty)
        #expect(controller.rowsInput?.receipts.map(\.id) == [logical])
        #expect(controller.rowsInput?.receipts.map(\.outcome) == [.closed])
        deliver(center, "a")
        controller.refresh()
        #expect(center.entry("srq-a") == nil)
        #expect(try await center.answerApproval(target, .once) == .gone)
        #expect(client.answers.count == (source == "peer" ? 0 : 1))
        #expect(client.calls("approval.respond").isEmpty)
    }

    @Test func distinctRequestsWithIdenticalCommandsSettleIndependently() async throws {
        let center = makeCenter()
        defer { center.shutdown() }
        deliver(center, "a")
        deliver(center, "b")
        #expect(center.prompts(for: [session]).approvals.count == 2)
        snapshot(["truncated": false, "events": [], "open_requests": [
            ["id": "srq-b", "method": "approval", "params": ["session_id": "runtime", "request_id": "b"]]
        ]], pending: ["approvals": [["request_id": "b"]]])
        await center.probe(session)
        #expect(center.prompts(for: [session]).approvals.map(\.id) == ["srq-b"])
        #expect(center.approvalTarget("srq-b") != nil)
        #expect(client.answers.isEmpty)
    }

    @Test func neitherHalfAloneProvesClosure() async throws {
        let center = makeCenter()
        defer { center.shutdown() }
        deliver(center, "a")
        let cases: [(JSONValue, JSONValue)] = [
            (["truncated": false], ["approvals": []]),
            (["truncated": true, "events": [], "open_requests": []], ["approvals": []]),
            (["profile": "other", "truncated": false, "events": [], "open_requests": []], ["approvals": []]),
            (["session_id": "other", "truncated": false, "events": [], "open_requests": []], ["approvals": []]),
            (["truncated": false, "events": [], "open_requests": [[:]]], ["approvals": []]),
            (["truncated": false, "events": [], "open_requests": [
                ["id": "srq-a", "method": "approval", "params": ["session_id": "runtime", "request_id": "a"]]
            ]], ["approvals": []]),
            (Self.empty, [:]), (Self.empty, ["approvals": [[:]]]),
            (Self.empty, ["approvals": [["request_id": "a"]]]),
            (Self.empty, ["truncated": true, "approvals": []])
        ]
        for (open, pending) in cases {
            snapshot(open, pending: pending)
            await center.probe(session)
            #expect(center.approvalTarget("srq-a") != nil)
        }
        #expect(try await center.answerApproval("srq-a", .deny) == .unconfirmed)
        snapshot([:], pending: [:])
        await center.probe(session)
        #expect(center.entry("srq-a")?.state == .unconfirmed)
        #expect(try await center.answerApproval("srq-a", .deny) == .gone)
        #expect(client.answers.count == 1)
    }

    @Test(arguments: [true, false])
    func recoversAfterACutOffTurnEndWithoutAnotherEvent(_ local: Bool) async throws {
        let center = makeCenter()
        defer { center.shutdown() }
        deliver(center, "a")
        snapshot([:], pending: [:])
        if local { #expect(try await center.answerApproval("srq-a", .deny) == .unconfirmed) }
        center.receive(GatewayEvent(type: "message.complete", sessionId: session, seq: nil, payload: [:]))
        #expect(await waitUntil { !client.calls("session.events.since").isEmpty })
        #expect(center.entry("srq-a")?.state == (local ? .unconfirmed : .open))
        snapshot(Self.empty)
        #expect(await waitUntil(timeout: .seconds(5)) { center.entry("srq-a") == nil })
        #expect(client.answers.count == (local ? 1 : 0))
    }

    @Test(arguments: ["new", "redelivery", "epoch", "pending"])
    func delayedReadCannotRetireALaterDelivery(_ race: String) async {
        let center = makeCenter()
        defer { center.shutdown() }
        if race != "new" { deliver(center, "a") }
        let gate = Locked(false)
        let open = Self.empty
        let delayed = race == "pending" ? "approval.pending" : "session.events.since"
        client.onCall { method, _ in
            if method == delayed {
                for _ in 0..<200 where !gate.value { try await Task.sleep(for: .milliseconds(5)) }
            }
            return method == "session.events.since" ? open : ["approvals": []]
        }
        let read = Task { await center.probe(session) }
        #expect(await waitUntil { !client.calls(delayed).isEmpty })
        if race == "epoch" { client.setEpoch(2) } else { deliver(center, "a") }
        gate.set(true)
        await read.value
        #expect(center.entry("srq-a") != nil)
        #expect(client.answers.isEmpty)
    }
}
