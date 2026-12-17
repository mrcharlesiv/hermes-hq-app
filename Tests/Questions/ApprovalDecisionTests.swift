import Foundation
import Testing
@testable import HermesHQNative

@MainActor struct ApprovalDecisionTests {
    // gateway/session_controls.py and gateway/session_pending_controls.py at
    // 750c82d8c6 and e84079c395. Use the same prompt as the socket contract test.
    func resume(_ center: ServerRequestCenter, profile: String? = nil, open: Bool, epoch: Int = 1) {
        let result = ApprovalReceiptProvenanceTests.upstreamResume(withPrompt: open)
        var params: [String: JSONValue] = ["session_id": "runtime"]
        params["profile"] = profile.map(JSONValue.string)
        for event in OpenRequestsIntercept.events(method: "session.resume", params: .object(params), result: result, epoch: epoch) {
            center.receive(event)
        }
    }

    @Test func preBindAliasAcquiresExactlyOneClaim() async throws {
        let client = PromptFakeClient()
        client.setReady(["resumed_handshake": false])
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        func deliver(_ alias: String) {
            center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
                payload: ["id": .string(alias), "method": "approval", "epoch": 1,
                          "params": ["request_id": "A", "command": "demo", "execution_generation": 7]]))
        }
        deliver("first")
        #expect(center.approvalTarget("first") == nil)
        center.bound(runtime: "runtime", previous: nil, profile: "one", profileParam: "one", storedId: nil)
        let target = try #require(center.approvalTarget("first"))
        #expect(target.socket.profile == "one")
        deliver("second")
        #expect(center.entries.count == 1)
        #expect(try await center.answerApproval(target, .once) == .unconfirmed)
        deliver("third")
        #expect(center.entries.compactMap { center.approvalTarget($0.id) }.isEmpty)
        #expect(client.answers.map(\.id) == ["first"])
    }

    @Test func rawAuthorityRequiresCurrentAttachment() async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        client.attachments.set([:])
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: nil, storedId: nil)
        let fixture = ApprovalReceiptProvenanceTests()
        fixture.deliver(center, generation: 7)
        #expect(center.approvalTarget("srq-live") == nil)
        client.attachments.set([.init(session: "runtime", profile: nil): "attached"])
        fixture.deliver(center, generation: 7)
        let target = try #require(center.approvalTarget("srq-live"))
        client.attachments.set([:])
        #expect(try await center.answerApproval(target, .deny) == .gone)
        #expect(client.answers.isEmpty)
    }

    @Test func earlySettlementWaitsForExactReceipt() async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        client.onCall { method, _ in
            guard method == "approval.respond" else { return [:] }
            await center.receive(GatewayEvent(type: "approval.settled", sessionId: "runtime", seq: nil,
                payload: ["prompt_id": "approval-A", "execution_generation": 7]))
            return ["status": "resolved", "prompt_id": "approval-A"]
        }
        resume(center, open: true)
        let target = try #require(center.approvalTarget("queue:approval-A"))
        #expect(try await center.answerApproval(target, .once) == .accepted)
        #expect(center.entries.first?.state == .leaving)
        #expect(center.entries.first?.answering == .once)
    }

    @Test func unprofiledProbeCannotInventADefaultOwner() throws {
        let client = PromptFakeClient()
        client.setReady([:])
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        let result: JSONValue = ["open_requests": [["id": "alias", "method": "approval",
            "params": ["request_id": "A", "command": "demo"]]]]
        for event in OpenRequestsIntercept.events(method: "session.events.since", params: ["session_id": "runtime"], result: result, epoch: 1) {
            center.receive(event)
        }
        #expect(center.entries.count == 1)
        #expect(center.approvalTarget("alias") == nil)
        center.bound(runtime: "runtime", previous: nil, profile: "one", profileParam: "one", storedId: nil)
        let adopted = try #require(center.approvalTarget("alias"))
        #expect(adopted.socket.profile == "one")
        center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: nil, storedId: nil)
        #expect(center.approvalTarget("alias") == nil)
    }

    @Test func authorityRequiresRawGenerationAtBothBoundaries() throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        ApprovalReceiptProvenanceTests().deliver(center)
        #expect(center.approvalTarget("srq-live") == nil)
        let socket = try #require(client.approvalSocket)
        let frame = ApprovalDecision(account: client.account.id, socket: socket.context("runtime", profile: nil),
            session: "runtime", request: "pending", choice: .once, path: .raw(id: "srq-live", reason: nil))
        #expect(!frame.permits(socket))
    }

    // Both calls must be in GatewayConnection.pending. Reply through the real socket,
    // not by telling OpenRequestsIntercept what to filter.
    @Test(arguments: [true, false]) func overlappingResumesKeepNewerSnapshot(newerFirst: Bool) async throws {
        let first = Locked<Int?>(nil)
        let server = try LoopbackWebSocketServer(onOpen: { peer in
            peer.sendText(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
        }, onRPC: { peer, json in
            guard let id = json["id"]?.int else { return }
            guard json["method"] == "session.resume" else {
                peer.sendText("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":{}}")
                return
            }
            guard let older = first.value else { first.set(id); return }
            for rpc in (newerFirst ? [id, older] : [older, id]) {
                var result = ApprovalReceiptProvenanceTests.upstreamResume(withPrompt: rpc == older).object!
                result["subscription_id"] = rpc == older ? "old" : "new"
                let encoded = String(decoding: try! JSONEncoder().encode(result), as: UTF8.self)
                peer.sendText("{\"jsonrpc\":\"2.0\",\"id\":\(rpc),\"result\":\(encoded)}")
            }
        })
        let port = try await server.start()
        defer { server.stop() }
        let vault = Fixtures.testVault("approval-order-\(UUID().uuidString)")
        defer { vault.removeAll() }
        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: "tester",
            cookies: [SavedCookie(name: "s", value: "1", domain: "127.0.0.1")])
        let client = LiveGatewayClient(stored: stored, transport: HTTPTransport(), vault: vault, verified: true, watchNetwork: false)
        defer { client.shutdown() }
        try await waitFor(client, .ready, within: 8)
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        let stream = client.events()
        var received = 0
        let reader = Task { @MainActor in
            for await event in stream {
                center.receive(event)
                if event.type == LocalEvent.openRequests { received += 1 }
            }
        }
        defer { reader.cancel() }
        async let a = client.call("session.resume", ["session_id": "runtime"], timeout: .seconds(5))
        try #require(await waitUntil { first.value != nil })
        _ = try await client.call("session.resume", ["session_id": "runtime"], timeout: .seconds(5))
        _ = try await a
        try #require(await waitUntil { received == 2 })
        #expect(client.approvalSocket?.context("runtime", profile: nil).subscription == "new")
        #expect(center.entries.isEmpty)
    }

    @Test func otherDeviceSettlementWithoutFanoutClosesNeutrally() async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        resume(center, open: true)
        let old = try #require(center.approvalTarget("queue:approval-A"))
        center.receive(GatewayEvent(type: "message.complete", sessionId: "runtime", seq: nil, payload: [:]))
        #expect(center.approvalTarget(old.id) == old)
        resume(center, open: false, epoch: 0)
        #expect(center.approvalTarget(old.id) == old)
        resume(center, open: false)
        #expect(center.entries.isEmpty)
        #expect(try await center.answerApproval(old, .once) == .gone)
        #expect(client.calls("approval.respond").isEmpty)
        #expect(ApprovalReceipts.line(choice: nil, expired: false, timedOut: false, turnRunning: false) == .closed)
    }

    @Test func sameRuntimeIdAndGenerationDoNotShareProfileOrClaim() async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        client.attachments.set([.init(session: "runtime", profile: "one"): "s1", .init(session: "runtime", profile: "two"): "s2"])
        client.onCall { method, _ in method == "approval.respond" ? ["status": "resolved", "prompt_id": "approval-A"] : [:] }
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        for profile in ["one", "two"] {
            center.bound(runtime: "runtime", previous: nil, profile: profile, profileParam: profile, storedId: "runtime")
            resume(center, profile: profile, open: true)
        }
        let targets = center.entries.compactMap { center.approvalTarget($0.id) }
        #expect(targets.map(\.socket.profile) == ["one", "two"])
        for target in targets {
            #expect(try await center.answerApproval(target, .once) == .accepted)
        }
        #expect(client.calls("approval.respond").compactMap { $0.params["profile"]?.string } == ["one", "two"])
    }

    @Test func noAttachmentOrReplacementCannotMintAnAnswer() async throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        client.attachments.set([:])
        let center = ServerRequestCenter(client: client, enabled: true)
        defer { center.shutdown() }
        resume(center, open: true)
        #expect(center.entries.isEmpty)
        client.attachments.set([.init(session: "runtime", profile: nil): "s1"])
        resume(center, open: true)
        let old = try #require(center.approvalTarget("queue:approval-A"))
        client.attachments.set([.init(session: "runtime", profile: nil): "s2"])
        #expect(try await center.answerApproval(old, .deny) == .gone)
        #expect(client.calls("approval.respond").isEmpty)
    }

    func decision(_ path: ApprovalDecision.Path, _ dialect: ApprovalSocket.Dialect = .authority) -> ApprovalDecision {
        ApprovalDecision(account: "acct", socket: .init(epoch: 1, dialect: dialect, profile: "one", subscription: "sub"),
                         session: "runtime", request: "approval-A", choice: .once, path: path)
    }

    @Test func nonAuthorityFramesHaveNoGenerationOrPromptAlias() throws {
        let legacy = decision(.exactSidecar(reason: nil), .exactSidecar)
        guard case .rpc("approval.respond", let p) = legacy.frame else { Issue.record("expected sidecar"); return }
        #expect(p == ["session_id": "runtime", "request_id": "approval-A", "choice": "once", "all": false, "profile": "one"])
        guard case .response("srq-42", let value) = decision(.raw(id: "srq-42", reason: nil)).frame else { Issue.record("expected response"); return }
        #expect(value == ["choice": "once"])
        #expect(ApprovalSocket.negotiated([:], epoch: 1).dialect == .rawOnly)
    }

    @Test func hostedRequiresNestedAcceptanceAndCanonicalRequiresExactId() {
        let hosted = decision(.hosted(room: "r", member: "m", task: "t", generation: 7))
        let direct = decision(.authority(generation: 7))
        let ok: JSONValue = ["status": "resolved", "prompt_id": "approval-A"]
        #expect(hosted.outcome(["approved": true, "result": ok]) == .accepted)
        #expect(hosted.outcome(["approved": true]) == .unconfirmed)
        #expect(hosted.outcome(["approved": true, "result": ["status": "already_resolved", "prompt_id": "approval-A"]]) == .gone)
        #expect(direct.outcome(["resolved": 1]) == .unconfirmed)
        #expect(direct.outcome(["status": "resolved", "prompt_id": "other"]) == .unconfirmed)
        #expect(direct.outcome(ok) == .accepted)
    }

    // openclaw/openclaw d15ad5efd6a3 packages/gateway-protocol/src/schema/approvals.ts:
    // PendingSessionApprovalEventSchema → ApprovalResolveParamsSchema → ApprovalResolveResultSchema.
    @Test(arguments: ["exec", "plugin", "system-agent"])
    func unifiedOpenClawSnapshots(_ kind: String) throws {
        var presentation: [String: JSONValue] = ["kind": .string(kind), "allowedDecisions": ["allow-once", "deny"]]
        if kind == "exec" { presentation["commandText"] = "echo demo" }
        else {
            presentation["title"] = "Review"
            presentation["description"] = "Review proposal"
            if kind == "plugin" { presentation["severity"] = "warning" }
            else { presentation["proposalHash"] = .string(String(repeating: "a", count: 64)) }
        }
        var snapshot: [String: JSONValue] = ["id": "approval-A", "urlPath": "/approval/approval-A", "createdAtMs": 1700000000000,
            "expiresAtMs": 1900000000000, "status": "pending", "presentation": .object(presentation)]
        let event: JSONValue = ["phase": "pending", "sessionKey": "runtime", "updatedAtMs": 1700000000000, "approval": .object(snapshot)]
        let mapped = try #require(OpenClawTranslation.pendingApprovalRow(from: event))
        #expect(mapped.kind == kind && mapped.sessionKey == "runtime")
        #expect(ServerRequestCenter.offeredApprovalChoices(mapped.row).isEmpty)
        let claw = decision(.openClaw(kind: mapped.kind, incarnation: "1"), .openClaw)
        guard case .rpc("approval.resolve", let frame) = claw.frame else { Issue.record("expected resolve"); return }
        #expect(frame == ["id": "approval-A", "kind": .string(kind), "decision": "allow-once"])
        snapshot["canDecide"] = false
        let disabled = try #require(OpenClawTranslation.pendingApprovalRow(from: .object(snapshot)))
        #expect(ServerRequestCenter.offeredApprovalChoices(disabled.row).isEmpty)
        snapshot["canDecide"] = nil
        snapshot["kind"] = kind == "exec" ? "plugin" : "exec"
        #expect(OpenClawTranslation.pendingApprovalRow(from: .object(snapshot)) == nil)
        snapshot["kind"] = nil
        snapshot["resolvedAtMs"] = 1700000001000
        snapshot["status"] = "allowed"; snapshot["decision"] = "allow-once"; snapshot["reason"] = "user"
        #expect(claw.outcome(["applied": true, "approval": .object(snapshot)]) == .accepted)
        snapshot["kind"] = kind == "exec" ? "plugin" : "exec"
        #expect(claw.outcome(["applied": true, "approval": .object(snapshot)]) == .unconfirmed)
        snapshot["kind"] = nil
        snapshot["status"] = "denied"; snapshot["decision"] = "deny"; snapshot["reason"] = "malformed-verdict"
        #expect(claw.outcome(["applied": true, "approval": .object(snapshot)]) == .unconfirmed)
    }

    @Test func handshakeDoesNotProveExactTargeting() {
        #expect(ApprovalSocket.negotiated(["resumed_handshake": false], epoch: 1).dialect == .rawOnly)
        #expect(!RPCError(code: -33003, message: "remote", data: ["reason": "offline"]).isNotConnected)
    }

    @Test func diagnosticsExcludeAnswersAndErrorText() {
        let trace = DecisionTrace(id: "43", method: "clarify.respond", epoch: 1, session: "secret-session", profile: "private-profile", generation: 7, prompt: "approval-A", decision: nil)
        let line = trace.line(.failure(RPCError(code: 4001, message: "secret-command")))
        #expect(line.contains("rpc_id=43 method=clarify.respond"))
        #expect(line.contains("choice=answer epoch=1 result=4001"))
        #expect(!line.contains("secret") && !line.contains("private-profile") && !line.contains("approval-A"))
    }
}
