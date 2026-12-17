import Foundation
import CoreGraphics
import UIKit
import Testing
@testable import HermesHQNative

/// Simulates an absent/stale published ready cache while retaining the exact owning socket.
nonisolated private final class ApprovalSocketClient: GatewayClient, Sendable {
    let inner: LiveGatewayClient
    init(_ inner: LiveGatewayClient) { self.inner = inner }
    var account: GatewayAccount { inner.account }
    var latestReady: JSONValue? { nil }
    var approvalSocket: ApprovalSocket? { inner.approvalSocket }
    func writeApproval(_ decision: ApprovalDecision, timeout: Duration) async throws -> JSONValue {
        try await inner.writeApproval(decision, timeout: timeout)
    }
    var connectionState: ConnectionState { inner.connectionState }
    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        try await inner.rest(method, path, query: query, body: body)
    }
    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        try await inner.call(method, params, timeout: timeout)
    }
    func events() -> AsyncStream<GatewayEvent> { inner.events() }
    func connectionStates() -> AsyncStream<ConnectionState> { inner.connectionStates() }
    func appDidBecomeActive() { inner.appDidBecomeActive() }
    func appDidEnterBackground() { inner.appDidEnterBackground() }
    func shutdown() { inner.shutdown() }
}

@MainActor struct ApprovalReceiptProvenanceTests {
    // Captured by executing register(), publish(), approvals() from hermes-agent
    // 750c82d8c6ea29fe0d431cd71d4baef86692eb64 (v1.0.2), not from our fake client.
    // gateway/session_pending_controls.py:19–39; session_events.py:159–188;
    // session_ancillary.py:203–225. v1.0.5 has the same approval contract.
    nonisolated static let upstreamApprovalEvent = #"{"jsonrpc":"2.0","method":"event","params":{"authority_epoch":"gateway-restarted","execution_generation":7,"admission_id":"turn-7","type":"approval.request","session_id":"runtime","payload":{"kind":"approval","prompt_id":"approval-A","execution_generation":7,"command":"echo demo","description":"fixture","choices":["once","deny"]},"replay_epoch":"new-replay-epoch","seq":819}}"#
    nonisolated static let upstreamApprovalPending = #"{"approvals":[{"request_id":"approval-A","command":"echo demo","description":"fixture","choices":["once","deny"],"allow_permanent":false}]}"#
    // CanonicalApprovalParams (tui_gateway/contracts/canonical_sessions.py:18,316,347)
    // requires these four fields (str/int/str/str), with optional profile from ProfileParams.
    // dispatch strips profile before the handler's exact-set check at session_controls.py:1143.
    nonisolated static let upstreamRespondFields: Set<String> = ["session_id", "execution_generation", "prompt_id", "choice"]

    // session_controls.resume (750c82d8c6:849-862 and e84079c395): the relevant fields,
    // with PendingControls.snapshot returning the same unmodified prompt as register().
    nonisolated static func upstreamResume(withPrompt: Bool) -> JSONValue {
        guard case .event(let event) = RPCFrame.parse(upstreamApprovalEvent) else { preconditionFailure() }
        return ["session_id": "runtime", "stored_session_id": "runtime", "subscription_id": "sub",
                "execution_generation": 7, "prompts": .array(withPrompt ? [event.payload] : []), "open_requests": []]
    }

    @Test(arguments: [0, 1, 2, 3])
    func upstreamApprovalAfterGatewayRestartValidatesActualAuthorityContract(shape: Int) async throws {
        // 0: exact event; 1: envelope-only compatibility; 2: resume only; 3: absent after restart.
        let pending = try JSONDecoder().decode(JSONValue.self, from: Data(Self.upstreamApprovalPending.utf8))
        let frames = Locked<[JSONValue]>([])
        let server = try LoopbackWebSocketServer(onOpen: { peer in
            peer.sendText(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
        }, onRPC: { peer, json in
            guard let id = json["id"]?.int else { return }
            var result: JSONValue = [:]
            if json["method"]?.string == "session.resume" {
                result = Self.upstreamResume(withPrompt: shape == 2)
            } else if json["method"]?.string == "fixture.emit" {
                peer.sendText(Self.upstreamApprovalEvent)
            } else if json["method"]?.string == "approval.pending" {
                result = pending
            } else if json["method"]?.string == "approval.respond" {
                frames.mutate { $0.append(json) }
                let p = json["params"] ?? .null
                guard Set(p.object?.keys.map { $0 } ?? []) == Self.upstreamRespondFields,
                      p["execution_generation"]?.int == 7, p["prompt_id"] == "approval-A", p["choice"] == "once" else {
                    peer.sendText("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":4001,\"message\":\"invalid_params\"}}")
                    return
                }
                result = ["status": "resolved", "prompt_id": "approval-A"]
            }
            let encoded = String(decoding: try! JSONEncoder().encode(result), as: UTF8.self)
            peer.sendText("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(encoded)}")
        })
        let port = try await server.start()
        defer { server.stop() }
        let vault = Fixtures.testVault("approval-hotfix3-\(UUID().uuidString)")
        defer { vault.removeAll() }
        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: "tester",
            cookies: [SavedCookie(name: "s", value: "1", domain: "127.0.0.1")])
        let client = LiveGatewayClient(stored: stored, transport: HTTPTransport(), vault: vault, verified: true, watchNetwork: false)
        defer { client.shutdown() }
        try await waitFor(client, .ready, within: 8)
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        // A restart drops replay cursor 705 and resets per-socket generation evidence.
        center.receive(GatewayEvent(type: "gateway.ready", sessionId: "", seq: nil, payload: [:]))
        let snapshot = try await client.call("session.resume", ["session_id": "runtime"], timeout: .seconds(2))
        if shape < 2 { _ = try await client.call("fixture.emit", [:], timeout: .seconds(2)) }
        guard case .event(let captured) = RPCFrame.parse(Self.upstreamApprovalEvent) else {
            Issue.record("upstream fixture did not parse"); return
        }
        if shape >= 2 {
            center.receive(GatewayEvent(type: "message.start", sessionId: "runtime", seq: 1, payload: [:], generation: 8))
            for event in OpenRequestsIntercept.events(method: "session.resume", params: [:], result: snapshot,
                                                       epoch: try #require(client.approvalSocket?.epoch)) { center.receive(event) }
            if shape == 3 {
                center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                                           payload: ["pending_approval": pending["approvals"]!.array!.first!]))
                #expect(center.approvalTarget("queue:approval-A") == nil)
                #expect(try await center.answerApproval("queue:approval-A", .once) == .gone)
                #expect(frames.value.isEmpty)
                return
            }
        } else if shape == 1 {
            var payload = captured.payload.object!
            payload["execution_generation"] = nil
            center.receive(GatewayEvent(type: captured.type, sessionId: captured.sessionId, seq: captured.seq,
                                       payload: .object(payload), generation: captured.generation))
        } else { center.receive(captured) }
        #expect(await waitUntil { center.entry("queue:approval-A") != nil })
        let card = try #require(center.entry("queue:approval-A"))
        #expect(card.params["execution_generation"] == 7)
        // A later turn map must not rewrite this displayed card's generation.
        center.receive(GatewayEvent(type: "message.start", sessionId: "runtime", seq: 820, payload: [:], generation: 8))
        #expect(try await center.answerApproval("queue:approval-A", .once) == .accepted)
        #expect(frames.value.count == 1)
        #expect(frames.value.first?["params"] == ["session_id": "runtime", "execution_generation": 7,
                                                 "prompt_id": "approval-A", "choice": "once"])
    }

    @Test(arguments: ["already_resolved", "resolved"])
    func authorityStatusReplyRequiresExactAcceptedPrompt(status: String) async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        client.onCall { _, _ in ["status": .string(status), "prompt_id": "different"] }
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.receive(GatewayEvent(type: "approval.request", sessionId: "runtime", seq: nil,
            payload: ["kind": "approval", "prompt_id": "A", "command": "echo demo", "choices": ["once", "deny"], "execution_generation": 7]))
        #expect(try await center.answerApproval("queue:A", .once) == .unconfirmed)
    }

    func deliver(_ center: ServerRequestCenter, id: String = "srq-live", request: String = "pending", session: String = "runtime", expires: Double? = nil, generation: Int? = nil) {
        if center.runtimes[session] == nil && center.client.approvalSocket?.dialect != .authority {
            center.bound(runtime: session, previous: nil, profile: "default", profileParam: nil, storedId: session)
        }
        var params: [String: JSONValue] = ["command": "echo demo", "request_id": .string(request), "choices": ["once", "deny"]]
        if let generation { params["execution_generation"] = .number(Double(generation)) }
        if let expires { params["expires_at"] = .number(expires) }
        center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: session, seq: nil,
                                   payload: ["id": .string(id), "method": "approval", "epoch": 1, "params": .object(params)]))
    }

    @Test func approvalDoesNotCrossEpochOrDialect() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                                    payload: ["pending_approval": ["request_id": "A", "command": "echo demo"]]))
        let target = try #require(center.approvalTarget("queue:A"))
        client.setEpoch(2)
        #expect(try await center.answerApproval(target, .once) == .gone)
        client.setReady(["session_authority": true])
        #expect(try await center.answerApproval(target, .deny) == .gone)
        #expect(client.calls("approval.respond").isEmpty)
    }

    @Test(arguments: [0, 1, 2, 3])
    func authoritySocketSendsDisplayedGenerationRegardlessOfTrackedTurn(scenario: Int) async throws {
        // nil map, mismatched map, missing ready cache with two cards, generation-less singleton.
        let tracked = scenario != 0
        let frames = Locked<[JSONValue]>([])
        let server = try LoopbackWebSocketServer(onOpen: { peer in
            peer.sendText(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
            if tracked {
                peer.sendText(#"{"jsonrpc":"2.0","method":"event","params":{"type":"message.start","session_id":"runtime","execution_generation":8,"payload":{}}}"#)
            }
        }, onRPC: { peer, json in
            guard let id = json["id"]?.int else { return }
            if json["method"]?.string == "approval.respond" { frames.mutate { $0.append(json) } }
            if json["method"] == "fixture.emit" { peer.sendText(Self.upstreamApprovalEvent) }
            let result: String
            switch json["method"]?.string {
            case "session.info": result = #"{"session_id":"runtime","execution_generation":8}"#
            case "session.resume": result = #"{"session_id":"runtime","subscription_id":"sub","prompts":[]}"#
            case "approval.respond": result = #"{"status":"resolved","prompt_id":"approval-A"}"#
            default: result = "{}"
            }
            peer.sendText("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(result)}")
        })
        let port = try await server.start()
        defer { server.stop() }
        let vault = Fixtures.testVault("approval-hotfix2-\(UUID().uuidString)")
        defer { vault.removeAll() }
        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: "tester",
            cookies: [SavedCookie(name: "s", value: "1", domain: "127.0.0.1")])
        let client = LiveGatewayClient(stored: stored, transport: HTTPTransport(), vault: vault, verified: true, watchNetwork: false)
        defer { client.shutdown() }
        try await waitFor(client, .ready, within: 8)
        if tracked { _ = try await client.call("session.info", ["session_id": "runtime"], timeout: .seconds(2)) }
        let owner: any GatewayClient = scenario == 2 ? ApprovalSocketClient(client) : client
        if scenario == 2 {
            #expect(owner.latestReady == nil)
            #expect(owner.approvalSocket?.dialect == .authority)
        }
        let center = ServerRequestCenter(client: owner, autoStart: false, enabled: true)
        defer { center.shutdown() }
        guard case .event(let event) = RPCFrame.parse(Self.upstreamApprovalEvent) else { Issue.record("bad fixture"); return }
        if scenario == 3 {
            center.receive(event)
            #expect(center.approvalTarget("queue:approval-A") == nil)
            #expect(frames.value.isEmpty)
            return
        }
        _ = try await owner.call("session.resume", ["session_id": "runtime"], timeout: .seconds(2))
        _ = try await owner.call("fixture.emit", [:], timeout: .seconds(2))
        center.receive(event)
        #expect(try await center.answerApproval("queue:approval-A", .once) == .accepted)
        #expect(frames.value.count == 1)
        #expect(frames.value.first?["params"]?["execution_generation"] == 7)
        #expect(frames.value.first?["params"]?["prompt_id"] == "approval-A")
        #expect(try await center.answerApproval("queue:approval-A", .once) == .gone)
        do {
            _ = try await client.call("approval.respond", ["session_id": "runtime", "execution_generation": 7], timeout: .seconds(2))
            Issue.record("An unaddressed approval must be refused")
        } catch let error as RPCError { #expect(error.isNotConnected) }
        #expect(frames.value.count == 1)
    }

    @Test(arguments: [false, true])
    func deterministicNonSendKeepsApprovalOpenAndReleasesClaim(liveSRQ: Bool) async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        if liveSRQ {
            deliver(center, request: "A", generation: 7)
            client.failNextAnswer(.notSent(.connectionChanged))
        } else {
            center.receive(GatewayEvent(type: "approval.request", sessionId: "runtime", seq: nil,
            payload: ["kind": "approval", "prompt_id": "A", "command": "echo demo", "choices": ["once", "deny"], "execution_generation": 7]))
            client.onCall { _, _ in throw RPCError.notSent(.connectionChanged) }
        }
        let id = liveSRQ ? "srq-live" : "queue:A"
        let target = try #require(center.approvalTarget(id))
        await #expect(throws: PromptAnswerError.self) { try await center.answerApproval(target, .once) }
        #expect(center.entry(id)?.state == .open)
        #expect(center.entry(id)?.approvalStale == false)
        #expect(center.entry(id)?.answering == nil)
        #expect(center.approvalTarget(id) == target)
        client.onCall { _, _ in ["status": "resolved", "prompt_id": "A"] }
        #expect(try await center.answerApproval(target, .once) == (liveSRQ ? .unconfirmed : .accepted))
        #expect(liveSRQ ? client.answers.count == 1 : client.calls("approval.respond").count == 2)
    }

    @Test func unconfirmedClaimsAreProcessMemoryAndNewClientCanAnswerReplayedCard() async throws {
        let oldClient = PromptFakeClient(accountId: "same-account")
        oldClient.setReady(["session_authority": true])
        oldClient.onCall { _, _ in throw RPCError.timedOut("approval.respond", after: .milliseconds(10)) }
        let oldCenter = ServerRequestCenter(client: oldClient, autoStart: false, enabled: true)
        defer { oldCenter.shutdown() }
        let replay = GatewayEvent(type: "approval.request", sessionId: "runtime", seq: nil,
            payload: ["kind": "approval", "prompt_id": "A", "command": "echo demo", "choices": ["once", "deny"], "execution_generation": 7])
        oldCenter.receive(replay)
        await #expect(throws: PromptAnswerError.self) { try await oldCenter.answerApproval("queue:A", .once) }
        #expect(oldCenter.entry("queue:A")?.state == .unconfirmed)
        // Relaunch constructs a new owning client/center. No claim or stale card is persisted.
        let freshClient = PromptFakeClient(accountId: "same-account")
        freshClient.setReady(["session_authority": true])
        freshClient.onCall { _, _ in ["status": "resolved", "prompt_id": "A"] }
        let freshCenter = ServerRequestCenter(client: freshClient, autoStart: false, enabled: true)
        defer { freshCenter.shutdown() }
        freshCenter.receive(replay)
        #expect(freshCenter.approvalTarget("queue:A") != nil)
        #expect(try await freshCenter.answerApproval("queue:A", .once) == .accepted)
        #expect(freshClient.calls("approval.respond").count == 1)
        #expect(try await oldCenter.answerApproval("queue:A", .once) == .gone)
    }

    // A real legacy ready payload has neither session_authority nor execution_generation.
    @Test(arguments: [ApprovalChoice.once, .deny])
    func legacySingleApprovalSendsExactlyOnce(_ choice: ApprovalChoice) async throws {
        let client = PromptFakeClient()
        client.onCall { _, _ in ["resolved": 1] }
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
            payload: ["ids": [], "pending_approval": ["request_id": "legacy-A", "command": "echo demo", "choices": ["once", "deny"]]]))
        let target = try #require(center.approvalTarget("queue:legacy-A"))
        #expect(try await center.answerApproval(target, choice) == .accepted)
        #expect(client.calls("approval.respond").count == 1)
        #expect(client.calls("approval.respond").first?.params["execution_generation"] == nil)
        #expect(try await center.answerApproval(target, choice) == .gone)
        #expect(client.calls("approval.respond").count == 1)
    }

    @Test(arguments: [ApprovalChoice.once, .deny], [0, 1])
    func exactSidecarCanAnswerSecondRegardlessOfOrder(_ choice: ApprovalChoice, scenario: Int) async throws {
        let reversedArrival = scenario == 1
        let client = PromptFakeClient()
        client.onCall { _, _ in ["resolved": 1] }
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        for request in (reversedArrival ? ["newer", "oldest"] : ["oldest", "newer"]) {
            center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                payload: ["ids": [], "pending_approval": ["request_id": .string(request), "command": "echo demo", "choices": ["once", "deny"]]]))
        }
        let target = try #require(center.approvalTarget("queue:newer"))
        let live = LiveChatSession(client: client, account: client.account, profile: "default", storedSessionId: "stored", title: "Demo",
                                   head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        live.runtimeSessionId = "runtime"
        live.attachPrompts(center)
        let chat = ChatViewController(session: live)
        let controller = ChatPromptsController(chat: chat, prompting: live)
        controller.refresh()
        let firstSeen = try #require(center.entry("queue:newer")?.firstSeen)
        #expect(controller.expiryLabel(firstSeen: firstSeen) == "Waiting for your answer")
        #expect(controller.liveApproval?.answering == nil)
        #expect(try await center.answerApproval(target, choice) == .accepted)
        #expect(client.calls("approval.respond").first?.params["request_id"] == "newer")
        #expect(center.entry("queue:oldest")?.state == .open)
        #expect(client.calls("approval.respond").count == 1)
    }

    @Test(arguments: [ApprovalChoice.once, .deny])
    func legacyLostAcknowledgementNeverRetries(_ choice: ApprovalChoice) async throws {
        let client = PromptFakeClient()
        client.onCall { _, _ in throw RPCError.timedOut("approval.respond", after: .milliseconds(10)) }
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
            payload: ["ids": [], "pending_approval": ["request_id": "legacy-A", "command": "echo demo", "choices": ["once", "deny"]]]))
        await #expect(throws: PromptAnswerError.self) { try await center.answerApproval("queue:legacy-A", choice) }
        #expect(client.calls("approval.respond").count == 1)
        #expect(center.entry("queue:legacy-A")?.state == .unconfirmed)
        #expect(try await center.answerApproval("queue:legacy-A", choice) == .gone)
        #expect(client.calls("approval.respond").count == 1)
    }

    @Test(arguments: [false, true])
    func legacyProjectionDoesNotChangeDisplayedDigest(pendingList: Bool) async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        deliver(center, request: "legacy-A")
        let target = try #require(center.approvalTarget("srq-live"))
        // Older pending projections omit live-only display fields; merge must preserve them.
        let projection: JSONValue = ["request_id": "legacy-A", "session_id": "runtime"]
        if pendingList {
            client.onCall { _, _ in ["approvals": .array([projection])] }
            center.replayApprovals("runtime")
            #expect(await waitUntil { !client.calls("approval.pending").isEmpty })
            await Task.yield()
        } else {
            center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                payload: ["ids": ["srq-live"], "pending_approval": projection]))
        }
        #expect(center.approvalTarget("srq-live") == target)
        #expect(try await center.answerApproval(target, .once) == .unconfirmed)
        #expect(client.answers.count == 1)
    }

    @Test func legacyDigestMismatchStillRefusesWithoutSending() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
            payload: ["ids": [], "pending_approval": ["request_id": "legacy-A", "command": "echo demo"]]))
        do {
            _ = try await center.answerApproval("queue:legacy-A", .once, expectedDigest: "stale-digest")
            Issue.record("Digest mismatch must still fail closed")
        } catch let error as PromptAnswerError {
            #expect(error.message == ServerRequestCenter.approvalChanged)
        }
        #expect(client.calls("approval.respond").isEmpty)
        #expect(center.entry("queue:legacy-A")?.state == .open)
    }

    @Test func unrelatedUnconfirmedWriteDoesNotBlockExactSidecar() async throws {
        let client = PromptFakeClient()
        client.onCall { _, _ in throw RPCError.timedOut("approval.respond", after: .milliseconds(10)) }
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        for (session, request) in [("other", "other-oldest"), ("runtime", "oldest"), ("runtime", "newer")] {
            center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: session, seq: nil,
                payload: ["ids": [], "pending_approval": ["request_id": .string(request), "command": "echo demo"]]))
        }
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
            payload: ["ids": [], "pending_approval": ["request_id": "oldest"]]))
        await #expect(throws: PromptAnswerError.self) { try await center.answerApproval("queue:oldest", .once) }
        client.onCall { _, _ in ["resolved": 1] }
        #expect(try await center.answerApproval("queue:newer", .deny) == .accepted)
        #expect(client.calls("approval.respond").count == 2)
        #expect(client.calls("approval.respond").last?.params["request_id"] == "newer")
    }

    @Test(arguments: [false, true]) func crossedAliasRevokesBeforeDedupOrSettlement(settled: Bool) async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        deliver(center, id: "x", request: "A", generation: 1)
        deliver(center, id: "y", request: "B", generation: 1)
        let a = try #require(center.approvalTarget("x"))
        if settled {
            center.receive(GatewayEvent(type: "approval.settled", sessionId: "runtime", seq: nil,
                payload: ["request_id": "B", "execution_generation": 1]))
        }
        deliver(center, id: "x", request: "B", generation: 1)
        #expect(center.entry("x") == nil)
        #expect(try await center.answerApproval(a, .once) == .gone)
        #expect(client.answers.isEmpty)
    }

    @Test(arguments: [ApprovalChoice.once, .deny]) func authorityQueueCanTargetNewerApproval(_ choice: ApprovalChoice) async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        client.onCall { _, _ in ["status": "resolved", "prompt_id": "pending"] }
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        for request in ["oldest", "pending"] {
            center.receive(GatewayEvent(type: "approval.request", sessionId: "runtime", seq: nil,
            payload: ["kind": "approval", "prompt_id": .string(request), "command": "echo demo", "choices": ["once", "deny"], "execution_generation": 7]))
        }
        #expect(try await center.answerApproval("queue:pending", choice) == .accepted)
        #expect(client.calls("approval.respond").count == 1)
        #expect(client.calls("approval.respond").first?.params["prompt_id"] == "pending")
        #expect(client.calls("approval.respond").first?.params["execution_generation"] == 7)
        #expect(center.entry("queue:oldest")?.state == .open)
    }

    @Test func denyLostAcknowledgementNeverSendsASecondFrame() async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        client.onCall { _, _ in throw RPCError.timedOut("approval.respond", after: .milliseconds(10)) }
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.receive(GatewayEvent(type: "approval.request", sessionId: "runtime", seq: nil,
            payload: ["kind": "approval", "prompt_id": "A", "command": "echo demo", "choices": ["once", "deny"], "execution_generation": 7]))
        await #expect(throws: PromptAnswerError.self) { try await center.answerApproval("queue:A", .deny) }
        #expect(client.calls("approval.respond").count == 1)
        #expect(center.prompts(for: ["runtime"]).approvals.first?.unconfirmed == true)
        #expect(try await center.answerApproval("queue:A", .deny) == .gone)
        #expect(client.calls("approval.respond").count == 1)
    }

    @Test(arguments: [["deny"], ["once"], ["session"], ["always"], [String]()])
    func onlyOfferedChoicesAreRendered(_ choices: [String]) throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
            payload: ["id": "x", "method": "approval", "epoch": 1,
                "params": ["request_id": "A", "command": "echo demo", "choices": .array(choices.map(JSONValue.string))]]))
        center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: nil, storedId: nil)
        let target = center.approvalTarget("x")
        #expect((target == nil) == choices.isEmpty)
        #expect(center.prompts(for: ["runtime"]).approvals.first?.offeredChoices == choices)
        var row = ApprovalCardRow(id: "x", stackExpired: false, command: "echo demo", description: "", showsDescription: false,
            position: 1, total: 1, allowSession: true, allowAlways: true, expired: false, answering: nil, leaving: false,
            clockKey: "A", firstSeen: Date(), target: target, offeredChoices: choices)
        let expected: [ApprovalButton] = choices.compactMap { switch $0 {
            case "deny": .reject; case "once": .run; case "session": .session; case "always": .always; default: nil
        } }
        #expect(PromptLayout.buttons(row) == expected)
        // In-flight projections have no actionable target, but must keep the offered set.
        row.offeredChoices = choices
        row.target = nil
        row.answering = .deny
        #expect(PromptLayout.buttons(row) == expected)
        row.readOnly = true
        #expect(PromptLayout.buttons(row).isEmpty)
        #expect(PromptLayout.approvalTitle(row).contains("read only"))
    }

    @Test func offlineAndUnsupportedPreflightDoNotSpendClaims() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        client.setConnection(.offline(reason: "fixture"))
        await #expect(throws: PromptAnswerError.self) { try await center.answerApproval("srq-live", .once) }
        #expect(center.entry("srq-live")?.state == .open)
        #expect(client.answers.isEmpty)
        client.setConnection(.ready)
        #expect(try await center.answerApproval("srq-live", .once) == .unconfirmed)
        #expect(client.answers.count == 1)

        let unsupported = FakeGatewayClient()
        let unsupportedCenter = ServerRequestCenter(client: unsupported, autoStart: false, enabled: true)
        defer { unsupportedCenter.shutdown() }
        deliver(unsupportedCenter)
        await #expect(throws: PromptAnswerError.self) { try await unsupportedCenter.answerApproval("srq-live", .once) }
        #expect(unsupportedCenter.entry("srq-live")?.state == .open)
        #expect(unsupported.calls.isEmpty)
        #expect(ServerRequestCenter.claimApproval(client: unsupported, runtime: "runtime", request: "pending", generation: nil))
    }

    @Test func unconfirmedWriteProjectsReadOnlyAndSurvivesReplay() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        let spy = PromptSpyChat(center: center, runtime: "runtime")
        let chat = ChatViewController(session: spy)
        let controller = ChatPromptsController(chat: chat, prompting: spy)
        deliver(center)
        #expect(try await center.answerApproval("srq-live", .once) == .unconfirmed)
        for epoch in [1, 2] {
            center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
                payload: ["id": "srq-live", "method": "approval", "epoch": .number(Double(epoch)), "replayed": true,
                    "params": ["command": "echo demo", "request_id": "pending", "choices": ["once", "deny"]]]))
            controller.refresh()
            let row = try #require(controller.liveApproval)
            #expect(row.readOnly && row.target == nil)
            #expect(PromptLayout.buttons(row).isEmpty)
            #expect(PromptLayout.approvalTitle(row).contains("read only"))
            #expect(center.prompts(for: ["runtime"]).needsInput == nil)
            #expect(try await center.answerApproval("srq-live", .once) == .gone)
        }
        #expect(client.answers.count == 1)
    }

    @Test func movingAnApprovalRestartsTheVisibleSafetyWindow() {
        let now = Date(timeIntervalSince1970: 1000)
        ApprovalTapGuard.observe("movement-regression", rect: CGRect(x: 0, y: 0, width: 100, height: 100), now: now)
        #expect(!ApprovalTapGuard.ready("movement-regression", now: now.addingTimeInterval(0.59)))
        #expect(ApprovalTapGuard.ready("movement-regression", now: now.addingTimeInterval(0.61)))
        ApprovalTapGuard.observe("movement-regression", rect: CGRect(x: 0, y: 20, width: 100, height: 120), now: now.addingTimeInterval(1))
        #expect(!ApprovalTapGuard.ready("movement-regression", now: now.addingTimeInterval(1.59)))
        #expect(ApprovalTapGuard.ready("movement-regression", now: now.addingTimeInterval(1.61)))
    }

    @Test func renderedCapabilityCannotFollowAnAliasOrSocketReplacement() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        let rendered = try #require(center.prompts(for: ["runtime"]).approvals.first?.target)
        deliver(center, request: "replacement")
        deliver(center, request: "replacement")
        #expect(try await center.answerApproval(rendered, .once) == .gone)
        #expect(client.answers.isEmpty)
        let replacement = try #require(center.approvalTarget("srq-live"))
        client.setEpoch(2)
        #expect(try await center.answerApproval(replacement, .once) == .gone)
        #expect(client.answers.isEmpty)
    }

    @Test func replayKeepsDeadlineAndRejectsUnofferedChoice() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.now = { Date(timeIntervalSince1970: 1000) }
        deliver(center, expires: 1100)
        deliver(center)
        let target = try #require(center.prompts(for: ["runtime"]).approvals.first?.target)
        #expect(target.expiresAt == Date(timeIntervalSince1970: 1100))
        #expect(try await center.answerApproval(target, .always) == .gone)
        #expect(client.answers.isEmpty)
    }

    @Test(arguments: ["description", "pattern_key", "label", "risk"])
    func digestBindsEveryDisplayedSecurityField(_ field: String) {
        let original: JSONValue = ["command": "echo demo", "choices": ["once", "deny"]]
        var fields = original.object ?? [:]
        fields[field] = "Changed"
        #expect(ServerRequestCenter.approvalDigest(of: original) != ServerRequestCenter.approvalDigest(of: .object(fields)))
    }

    @Test func matcherArraysEncodePresenceAndBoundaries() {
        let values: [JSONValue] = [[:], ["pattern_key": ""], ["pattern_keys": []],
                                   ["pattern_keys": ["ab", "c"]], ["pattern_keys": ["a", "bc"]],
                                   ["pattern_keys": ["c", "ab"]]]
        #expect(Set(values.map(ServerRequestCenter.approvalDigest)).count == values.count)
    }

    @Test(arguments: ["pattern_key", "pattern_keys"], [0, 1, 2])
    func matcherDriftRevokesLiveAndPending(_ field: String, source: Int) async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        var params: [String: JSONValue] = ["request_id": "pending", "command": "echo demo", "choices": ["once", "always", "deny"]]
        params[field] = field == "pattern_keys" ? ["demo"] : "demo"
        func event(_ p: [String: JSONValue]) -> GatewayEvent {
            GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
                         payload: ["id": "srq-live", "method": "approval", "epoch": 1, "params": .object(p)])
        }
        center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: nil, storedId: nil)
        center.receive(event(params))
        let frozen = try #require(center.approvalTarget("srq-live"))
        params[field] = field == "pattern_keys" ? ["different"] : "different"
        if source == 1 {
            center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                                       payload: ["ids": ["srq-live"], "pending_approval": .object(params)]))
        } else if source == 2 {
            let drifted = JSONValue.object(params)
            client.onCall { _, _ in ["approvals": .array([drifted])] }
            center.replayApprovals("runtime")
            #expect(await waitUntil { center.entry("srq-live") == nil })
        } else { center.receive(event(params)) }
        #expect(try await center.answerApproval(frozen, .always) == .gone)
        #expect(center.entry("srq-live") == nil)
        #expect(client.answers.isEmpty)
    }

    @Test func aliasesAndControllersShareOneImmutableClaim() async throws {
        let client = PromptFakeClient()
        client.setRespondDelay(.milliseconds(150))
        let first = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        let second = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { first.shutdown(); second.shutdown() }
        deliver(first, id: "alias-A", generation: 7)
        deliver(first, id: "alias-B", generation: 7)
        #expect(first.prompts(for: ["runtime"]).approvals.count == 1)
        deliver(second, id: "alias-B", generation: 7)
        let answer = Task { try await first.answerApproval("alias-A", .once) }
        #expect(await waitUntil { first.entry("alias-A")?.state == .answering })
        #expect(try await second.answerApproval("alias-B", .once) == .gone)
        #expect(try await answer.value == .unconfirmed)
        deliver(second, id: "alias-B", generation: 7)
        #expect(try await second.answerApproval("alias-B", .once) == .gone)
        #expect(client.answers.count == 1)
    }

    @Test func reconnectMakesAnInterruptedWriteNonBlockingAndUnconfirmed() async throws {
        let client = PromptFakeClient()
        client.setRespondDelay(.milliseconds(150))
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        let answer = Task { try await center.answerApproval("srq-live", .once) }
        #expect(await waitUntil { center.entry("srq-live")?.state == .answering })
        center.receive(GatewayEvent(type: "gateway.ready", sessionId: "", seq: nil, payload: [:]))
        #expect(center.entry("srq-live")?.state == .unconfirmed)
        #expect(center.prompts(for: ["runtime"]).needsInput == nil)
        #expect(center.prompts(for: ["runtime"]).approvals.first?.answering == nil)
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                                   payload: ["ids": [], "pending_approval": ["request_id": "pending"]]))
        #expect(center.prompts(for: ["runtime"]).approvals.first?.unconfirmed == true)
        _ = try await answer.value
        #expect(center.entry("srq-live")?.state == .unconfirmed)
    }

    @Test func favoritesReplacementCancelsPressAndRequiresAFreshSettledTap() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        let a = try #require(center.approvalTarget("srq-live"))
        deliver(center, id: "second", request: "replacement")
        let b = try #require(center.approvalTarget("second"))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        window.rootViewController = host
        window.makeKeyAndVisible()
        let controls = FavoriteApprovalButtons(frame: CGRect(x: 0, y: 0, width: 260, height: 40))
        host.view.addSubview(controls)
        defer { window.isHidden = true; window.rootViewController = nil }
        var taps: [ServerRequestCenter.ApprovalTarget?] = []
        controls.configure(target: a, busy: false) { target, _ in taps.append(target) }
        controls.layoutIfNeeded()
        #expect(await waitUntil(timeout: .seconds(3)) { controls.allow.isEnabled })
        controls.began()
        controls.configure(target: b, busy: false) { target, _ in taps.append(target) }
        controls.activate(.once)
        #expect(taps.isEmpty)
        #expect(!controls.allow.isEnabled)
        controls.began(); controls.activate(.once)
        #expect(taps.isEmpty, "a rapid second tap must not answer the replacement")
        #expect(await waitUntil(timeout: .seconds(3)) { controls.allow.isEnabled })
        controls.began(); controls.activate(.once); controls.activate(.once)
        #expect(taps == [b])
    }

    @Test func movingContinuouslyCannotStarveTheGuardAndPresentationsAreIsolated() {
        let start = Date(timeIntervalSince1970: 2000)
        for step in 0...20 {
            ApprovalTapGuard.observe("continuous", rect: CGRect(x: CGFloat(step), y: 0, width: 100, height: 40),
                                     now: start.addingTimeInterval(Double(step) / 10))
        }
        #expect(ApprovalTapGuard.ready("continuous", now: start.addingTimeInterval(2)))
        ApprovalTapGuard.observe("second-window", rect: .zero, now: start.addingTimeInterval(2))
        #expect(!ApprovalTapGuard.ready("second-window", now: start.addingTimeInterval(2)))
    }

    @Test func expiredAlertCannotAnswerANewRequestInTheSameSessionEvenWithAReusedId() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        center.now = { Date(timeIntervalSince1970: 1000) }
        deliver(center, expires: 1001)
        let target = try #require(center.approvalTarget("srq-live"))
        center.now = { Date(timeIntervalSince1970: 1002) }
        center.expireApprovals()
        // B can even reuse a legacy transport id. The displayed incarnation is not B's capability.
        deliver(center, id: "srq-B", request: "new-request", session: "runtime")
        #expect(center.entry("srq-B")?.state == .open)
        #expect(try await center.answerApprovalFromAlert(requestId: "pending", choice: .once, expectedDigest: target.digest,
                                                       expiresAt: Date(timeIntervalSince1970: 1001), owner: client.account.id,
                                                       runtime: "runtime", generation: nil) == .gone)
        #expect(try await center.answerApproval(target, .once) == .gone)
        #expect(center.entry("srq-B")?.state == .open)
        #expect(client.answers.isEmpty)
    }

    @Test func delayedDecisionCannotCrossGatewayWithCollidingIds() async throws {
        let a = PromptFakeClient(accountId: "gateway-a"), b = PromptFakeClient(accountId: "gateway-b")
        let ca = ServerRequestCenter(client: a, enabled: true), cb = ServerRequestCenter(client: b, enabled: true)
        defer { ca.shutdown(); cb.shutdown() }
        deliver(ca); deliver(cb)
        let target = try #require(ca.approvalTarget("srq-live"))
        #expect(try await cb.answerApproval(target, .once) == .gone)
        #expect(a.answers.isEmpty && b.answers.isEmpty)
    }

    @Test func redeliveryBeforeOldWriteCompletionStillNeedsAFreshTap() async throws {
        let client = PromptFakeClient()
        client.setRespondDelay(.milliseconds(100))
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        let oldTarget = try #require(center.approvalTarget("srq-live"))
        let answer = Task { try await center.answerApproval("srq-live", .once) }
        #expect(await waitUntil { center.entry("srq-live")?.state == .answering })
        center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
                                   payload: ["id": "srq-live", "method": "approval", "epoch": 2,
                                             "params": ["command": "echo demo", "request_id": "pending", "choices": ["once", "deny"]]]))
        #expect(center.entry("srq-live")?.state == .unconfirmed)
        #expect(try await answer.value == .unconfirmed)
        #expect(center.entry("srq-live")?.state == .unconfirmed, "redelivery cannot reopen an ambiguous write")
        #expect(try await center.answerApproval(oldTarget, .once) == .gone)
        #expect(client.answers.count == 1)
    }

    @Test func unacknowledgedWriteDoesNotTombstoneAuthoritativeRedelivery() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, timing: ServerRequestCenterTests.timing, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        let oldTarget = try #require(center.approvalTarget("srq-live"))
        #expect(try await center.answerApproval("srq-live", .once) == .unconfirmed)
        center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
                                   payload: ["id": "srq-live", "method": "approval", "epoch": 2,
                                             "params": ["command": "echo demo", "request_id": "pending", "choices": ["once", "deny"]]]))
        #expect(center.entry("srq-live")?.state == .unconfirmed)
        #expect(try await center.answerApproval(oldTarget, .once) == .gone)
        #expect(client.answers.count == 1)
    }

    @Test func authorityAllowTimeoutIsNeverRetried() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        client.setReady(["session_authority": true])
        center.receive(GatewayEvent(type: "approval.request", sessionId: "runtime", seq: nil,
            payload: ["kind": "approval", "prompt_id": "exact", "command": "echo demo", "choices": ["once", "deny"], "execution_generation": 7]))
        client.onCall { _, _ in throw RPCError.timedOut("approval.respond", after: .milliseconds(10)) }
        await #expect(throws: PromptAnswerError.self) { try await center.answerApproval("queue:exact", .once) }
        #expect(client.calls("approval.respond").count == 1)
        #expect(client.calls("approval.respond").first?.params["execution_generation"]?.int == 7)
    }

    @Test(arguments: [false, true]) func zeroAndNotFoundCloseWithoutAChoice(notFound: Bool) async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, timing: ServerRequestCenterTests.timing, enabled: true)
        defer { center.shutdown() }
        client.onCall { method, _ in
            if method == "approval.respond" {
                if notFound { throw RPCError(code: 404, message: "Approval not found") }
                return ["resolved": 0]
            }
            return ["approvals": []]
        }
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                                   payload: ["ids": [], "pending_approval": ["request_id": "gone", "command": "echo demo", "execution_generation": 7]]))
        #expect(try await center.answerApproval("queue:gone", .deny) == .gone)
        #expect(center.entry("queue:gone")?.answering == nil)
        #expect(await waitUntil { center.entry("queue:gone") == nil })
    }

    @Test func laterPendingDeadlineReallyExpiresAnExistingCard() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        let deadline = Date().addingTimeInterval(0.15).timeIntervalSince1970
        client.onCall { _, _ in ["approvals": [["request_id": "pending", "command": "echo demo", "expires_at": .number(deadline)]]] }
        center.replayApprovals("runtime")
        #expect(await waitUntil { center.entry("srq-live") == nil })
        #expect(center.prompts(for: ["runtime"]).timedOut.count == 1)
        #expect(client.answers.isEmpty)
    }

    @Test func eventlessLegacyCardBecomesNonBlockingWithoutInferringSettlement() async throws {
        let client = PromptFakeClient()
        var timing = ServerRequestCenterTests.timing
        timing.approvalUnconfirmedAfter = 0.05
        let center = ServerRequestCenter(client: client, timing: timing, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        #expect(await waitUntil { center.prompts(for: ["runtime"]).approvals.first?.unconfirmed == true })
        #expect(center.prompts(for: ["runtime"]).needsInput == nil)
        deliver(center, id: "srq-B", request: "request-B")
        #expect(center.prompts(for: ["runtime"]).approvals.first?.id == "srq-B")
        #expect(center.entry("srq-live") != nil)
        #expect(await waitUntil { !client.calls("session.events.since").isEmpty })
        #expect(client.answers.isEmpty)
    }

    @Test func queueUpgradeCompletesAnInFlightAnswerUsingLogicalIdentity() async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        let center = ServerRequestCenter(client: client, timing: ServerRequestCenterTests.timing, enabled: true)
        defer { center.shutdown() }
        client.onCall { method, _ in
            if method == "approval.respond" { try await Task.sleep(for: .milliseconds(100)); return ["status": "resolved", "prompt_id": "pending"] }
            return ["approvals": []]
        }
        center.receive(GatewayEvent(type: "approval.request", sessionId: "runtime", seq: nil,
            payload: ["kind": "approval", "prompt_id": "pending", "command": "echo demo", "choices": ["once", "deny"], "execution_generation": 7]))
        let logicalId = try #require(center.entry("queue:pending")?.logicalId)
        let answer = Task { try await center.answerApproval("queue:pending", .deny) }
        #expect(await waitUntil { center.entry("queue:pending")?.state == .answering })
        deliver(center, generation: 7)
        #expect(center.entry("srq-live")?.logicalId == logicalId)
        #expect(try await answer.value == .accepted)
        #expect(await waitUntil { center.entry("srq-live") == nil })
        #expect(client.calls("approval.respond").count == 1)
    }

    @Test func lateSettlementAndTombstoneCannotCloseADifferentGeneration() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        deliver(center, generation: 1)
        let oldTarget = try #require(center.approvalTarget("srq-live"))
        let settled = GatewayEvent(type: "approval.settled", sessionId: "runtime", seq: nil,
                                   payload: ["request_id": "pending", "execution_generation": 1])
        center.receive(settled)
        deliver(center, generation: 2)
        center.receive(settled)
        #expect(center.entry("srq-live")?.params["execution_generation"]?.int == 2)
        #expect(center.approvalTarget("srq-live") != oldTarget)
        #expect(try await center.answerApproval(oldTarget, .always) == .gone)
        #expect(client.answers.isEmpty)
    }

    @Test func reusedTransportAliasRevokesTheOldImmutableDecision() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        deliver(center, request: "request-A")
        let oldTarget = try #require(center.approvalTarget("srq-live"))
        // A's timeout was not delivered. The server reuses its transport alias for B in the same runtime.
        deliver(center, request: "request-B")
        #expect(center.approvalTarget("srq-live") == nil)
        #expect(try await center.answerApproval(oldTarget, .once) == .gone)
        #expect(try await center.answerApprovalFromAlert(requestId: "request-A", choice: .once, expectedDigest: oldTarget.digest,
                                                       expiresAt: nil, owner: client.account.id, runtime: "runtime", generation: nil) == .gone)
        deliver(center, request: "request-B")
        #expect(center.entry("srq-live")?.immutableRequestId == "request-B")
        #expect(try await center.answerApproval(oldTarget, .once) == .gone)
        #expect(client.answers.isEmpty)
    }

    @Test func gatewayTimeoutHasOneExpiredReceiptAndNoDuplicateLocalNotice() {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        let chat = LiveChatSession(client: client, account: client.account, profile: "default", storedSessionId: "stored", title: "Demo",
                                   head: nil, cache: makeTempCache(), resolveSessionId: nil, frameMode: .manual)
        chat.runtimeSessionId = "runtime"
        chat.attachPrompts(center)
        deliver(center)
        let logicalId = center.entry("srq-live")?.logicalId
        center.receive(GatewayEvent(type: "request.cancel", sessionId: "runtime", seq: nil, payload: ["id": "srq-live", "reason": "timeout"]))
        #expect(logicalId.map(chat.prompts.timedOut.contains) == true)
        #expect(!chat.messages.contains { $0.id.hasPrefix("local-notice-approval") })
        #expect(ApprovalReceipts.line(choice: nil, expired: false, timedOut: true, turnRunning: false) == .expired)
    }

    @Test func repeatedOmissionsAndTurnEndKeepExactAnswerableRequest() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, timing: ServerRequestCenterTests.timing, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        for method in ["session.resume", "session.activate", "session.events.since"] {
            center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                                       payload: ["ids": [], "method": .string(method)]))
        }
        center.receive(GatewayEvent(type: "gateway.ready", sessionId: "", seq: nil, payload: [:]))
        center.receive(GatewayEvent(type: "message.complete", sessionId: "runtime", seq: nil, payload: [:]))
        center.replayApprovals("runtime")
        try? await Task.sleep(for: .milliseconds(250))
        #expect(center.prompts(for: ["runtime"]).approvals.map(\.id) == ["srq-live"])
        #expect(try await center.answerApproval("srq-live", .once) == .gone)
        #expect(client.answers.isEmpty)
        // Omission does not settle it, but a new socket needs an exact redelivery before another review.
        deliver(center)
        #expect(try await center.answerApproval("srq-live", .once) == .unconfirmed)
        #expect(client.answers.count == 1)
    }

    @Test func canonicalSettlementOnlyClosesItsMatchAndBlocksLateSnapshots() async {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        deliver(center)
        deliver(center, id: "srq-other", request: "other")
        let settled = GatewayEvent(type: "approval.settled", sessionId: "runtime", seq: nil, payload: ["prompt_id": "pending"])
        #expect(ServerRequestCenter.makeEventFilter()(settled))
        center.receive(settled)
        #expect(center.prompts(for: ["runtime"]).approvals.map(\.id) == ["srq-other"])
        // Both live redelivery and a late pending projection must respect the tombstone.
        deliver(center)
        center.receive(GatewayEvent(type: LocalEvent.openRequests, sessionId: "runtime", seq: nil,
                                   payload: ["ids": [], "pending_approval": ["request_id": "pending", "command": "echo demo"]]))
        client.onCall { _, _ in ["approvals": [["request_id": "pending", "command": "echo demo"]]] }
        center.replayApprovals("runtime")
        #expect(await waitUntil { !client.calls("approval.pending").isEmpty })
        await Task.yield()
        #expect(center.prompts(for: ["runtime"]).approvals.map(\.id) == ["srq-other"])
    }

    @Test func gatewayDeadlineExpiresWithoutAnswerAndCannotResurrect() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        center.now = { Date(timeIntervalSince1970: 1000) }
        deliver(center, expires: 1100)
        center.expireApprovals()
        #expect(center.prompts(for: ["runtime"]).approvals.count == 1)
        center.dismissExpiredApproval("srq-live")
        #expect(center.prompts(for: ["runtime"]).approvals.count == 1, "local estimate cannot dismiss a live card")
        let logicalId = try #require(center.entry("srq-live")?.logicalId)
        center.now = { Date(timeIntervalSince1970: 1101) }
        center.expireApprovals()
        let prompts = center.prompts(for: ["runtime"])
        #expect(prompts.approvals.isEmpty)
        #expect(prompts.timedOut == [logicalId])
        #expect(ApprovalReceipts.line(choice: nil, expired: false, timedOut: true, turnRunning: true) == .expired)
        deliver(center, expires: 1100)
        #expect(center.prompts(for: ["runtime"]).approvals.isEmpty)
        #expect(client.answers.isEmpty)
    }

    @Test func runtimeRotationPreservesTheOriginalApprovalAuthority() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        let link = PromptChatLink(center: center)
        link.bind(runtime: "runtime", profile: "default", profileParam: "default", storedId: "stored")
        deliver(center)
        link.bind(runtime: "next-runtime", profile: "default", profileParam: "default", storedId: "stored")
        #expect(link.prompts.approvals.map(\.id) == ["srq-live"])
        #expect(center.entry("srq-live")?.sessionId == "runtime")
        try await center.answerApproval("srq-live", .once)
        #expect(client.answers.map(\.id) == ["srq-live"])
    }

    @Test func sameStringsOnTwoGatewaysAreIsolated() async throws {
        let a = PromptFakeClient(accountId: "gateway-a"), b = PromptFakeClient(accountId: "gateway-b")
        let ca = ServerRequestCenter(client: a, enabled: true), cb = ServerRequestCenter(client: b, enabled: true)
        defer { ca.shutdown(); cb.shutdown() }
        for center in [ca, cb] {
            center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: "stored")
            deliver(center)
        }
        ca.receive(GatewayEvent(type: "approval.settled", sessionId: "runtime", seq: nil, payload: ["request_id": "pending"]))
        #expect(ca.prompts(for: ["runtime"]).approvals.isEmpty)
        #expect(cb.prompts(for: ["runtime"]).approvals.count == 1)
        try await cb.answerApproval("srq-live", .deny)
        #expect(a.answers.isEmpty)
        #expect(b.answers.map(\.id) == ["srq-live"])
    }
}
