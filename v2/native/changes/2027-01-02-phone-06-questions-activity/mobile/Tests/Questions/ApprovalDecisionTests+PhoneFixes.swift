import Foundation
import Testing
@testable import HermesHQNative

extension ApprovalDecisionTests {
    @Test(arguments: ["partial", "missing-list", "missing-binding", "exhausted", "question", "invalid", "generation", "empty"])
    func incompleteSnapshotsFenceTheActualSocketUntilAConfirmedResume(_ mode: String) async throws {
        let sample = ApprovalReceiptProvenanceTests.upstreamResume(withPrompt: true)
        let a = try #require(sample["prompts"]?.array?.first)
        let invalid: JSONValue = ["kind": "approval", "prompt_id": "B", "execution_generation": 7]
        let b: JSONValue = ["kind": "approval", "prompt_id": "B", "execution_generation": 7, "choices": ["once", "deny"]]
        let response = Locked(sample)
        let frames = Locked<[JSONValue]>([])
        let server = try LoopbackWebSocketServer(onOpen: { peer in
            peer.sendText(#"{"jsonrpc":"2.0","method":"event","params":{"type":"gateway.ready","payload":{"session_authority":true}}}"#)
        }, onRPC: { peer, json in
            guard let id = json["id"]?.int else { return }
            frames.mutate { $0.append(json) }
            if response.value == "error" {
                peer.sendText("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"error\":{\"code\":-32602,\"message\":\"invalid_params\"}}")
                return
            }
            let result: JSONValue = json["method"] == "approval.respond"
                ? ["status": "resolved", "prompt_id": "approval-A"] : response.value
            let encoded = String(decoding: try! JSONEncoder().encode(result), as: UTF8.self)
            peer.sendText("{\"jsonrpc\":\"2.0\",\"id\":\(id),\"result\":\(encoded)}")
        })
        let port = try await server.start()
        defer { server.stop() }
        let vault = Fixtures.testVault("approval-projection-\(UUID().uuidString)")
        defer { vault.removeAll() }
        let stored = StoredAccount(url: "http://127.0.0.1:\(port)", username: "tester",
            cookies: [SavedCookie(name: "s", value: "1", domain: "127.0.0.1")])
        let client = LiveGatewayClient(stored: stored, transport: HTTPTransport(), vault: vault, verified: true, watchNetwork: false)
        defer { client.shutdown() }
        try await waitFor(client, .ready, within: 8)
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        let id = "queue:approval-A"
        func snapshot(_ rows: JSONValue, _ sub: String = "sub") async throws {
            response.mutate { $0 = ["session_id": "runtime", "subscription_id": .string(sub),
                                    "execution_generation": 7, "prompts": rows, "open_requests": []] }
            try await read()
        }
        func read() async throws {
            let events = client.events()
            _ = try await client.call("session.resume", ["session_id": "runtime", "profile": "ivy"], timeout: .seconds(3))
            for event in try await collect(events, within: 3, "snapshot", until: { $0.type == LocalEvent.openRequests }) {
                center.receive(event)
            }
        }
        try await snapshot([a])
        let held = try #require(center.approvalTarget(id))
        if mode.hasPrefix("missing-") {
            for _ in 0..<3 {
                response.mutate { $0 = mode == "missing-list"
                    ? ["session_id": "runtime", "subscription_id": "sub", "execution_generation": 7]
                    : ["session_id": "runtime", "execution_generation": 7, "prompts": [a, b]] }
                try await read()
                #expect(center.approvalTarget(id) == held)
                #expect(center.approvalTarget("queue:B") == nil)
            }
            #expect(try await center.answerApproval(held, .once) == .accepted)
            #expect(frames.value.filter { $0["method"] == "approval.respond" }.count == 1)
            return
        }
        if mode == "exhausted" {
            try await snapshot([.null])
            response.mutate { $0 = "error" }
            try await Task.sleep(for: .milliseconds(4300))
            let retries = frames.value.filter { $0["method"] == "session.resume" }.dropFirst(2)
            #expect(retries.count == 3)
            #expect(retries.last?["params"]?["omit_messages"] == nil)
            #expect(center.approvalTarget(id) == nil)
            #expect(try await center.answerApproval(held, .once) == .gone)
            #expect(!frames.value.contains { $0["method"] == "approval.respond" })
            try await snapshot([.null], "new")
            let recovery = client.events()
            response.mutate { $0 = ["session_id": "runtime", "subscription_id": "new", "execution_generation": 7, "prompts": [a]] }
            for event in try await collect(recovery, within: 3, "new binding", until: { $0.type == LocalEvent.openRequests }) {
                center.receive(event)
            }
            #expect(try await center.answerApproval(id, .once) == .accepted)
            #expect(frames.value.filter { $0["method"] == "approval.respond" }.count == 1)
            return
        }
        if mode != "partial" {
            try await snapshot([.null])
            let q: JSONValue = ["kind": "clarify", "prompt_id": "Q", "execution_generation": 7, "question": "Which color?", "choices": []]
            center.receive(GatewayEvent(type: "clarify.request", sessionId: "runtime", seq: nil, payload: q))
            center.saveDraft("Q", .init(page: 0, stages: ["Q": ClarifyStage(draft: "Blue")]))
            try #require(center.draft("Q")?.stages["Q"]?.draft == "Blue")
            let recovery = client.events()
            let rows: JSONValue
            switch mode {
            case "generation": rows = [["kind": "clarify", "prompt_id": "bad"]]
            case "invalid": rows = [.null, ["kind": "clarify", "prompt_id": "bad", "execution_generation": 7]]
            case "empty": rows = []
            default: rows = [.null]
            }
            response.mutate { $0 = ["session_id": "runtime", "subscription_id": "sub", "execution_generation": 7, "prompts": rows] }
            for event in try await collect(recovery, within: 3, "approval retry", until: { $0.type == LocalEvent.openRequests }) {
                center.receive(event)
            }
            try await Task.sleep(for: .milliseconds(60))
            #expect(center.entry("Q") != nil && center.draft("Q")?.stages["Q"]?.draft == "Blue")
            #expect((center.entry(id) == nil) == (mode == "empty"))
            #expect(!frames.value.contains { $0["method"] == "clarify.respond" || $0["method"] == "approval.respond" })
            try await center.sendClarify("Q", answers: [(qid: "Q", answer: "Blue")])
            let writes = frames.value.filter { $0["method"] == "clarify.respond" }
            #expect(writes.count == 1 && writes.first?["params"]?["prompt_id"] == "Q")
            #expect(!frames.value.contains { $0["method"] == "prompt.submit" })
            return
        }
        for rows: JSONValue in [[invalid], [.null], [b, .null]] {
            try await snapshot(rows)
            #expect(center.entry(id) != nil)
            #expect(center.approvalTarget(id) == nil)
            #expect(try await center.answerApproval(held, .once) == .gone)
        }
        #expect(center.approvalTarget("queue:B") != nil)
        try await snapshot([.null], "new")
        #expect(center.entry(id) != nil && center.approvalTarget(id) == nil)
        #expect(center.entry("queue:B") != nil && center.approvalTarget("queue:B") == nil)
        let recovery = client.events()
        response.mutate { $0 = ["session_id": "runtime", "subscription_id": "new", "execution_generation": 7, "prompts": [a, b]] }
        #expect(await waitUntil { frames.value.contains { $0["params"]?["omit_messages"] == true && $0["params"]?["profile"] == "ivy" } })
        if frames.value.contains(where: { $0["params"]?["omit_messages"] == true }) {
            for event in try await collect(recovery, within: 3, "revalidation", until: { $0.type == LocalEvent.openRequests }) {
                center.receive(event)
            }
        }
        #expect(frames.value.allSatisfy { $0["method"] != "approval.respond" })
        #expect(try await center.answerApproval(id, .once) == .accepted)
        let writes = frames.value.filter { $0["method"] == "approval.respond" }
        #expect(writes.count == 1)
        #expect(writes.first?["params"] == ["session_id": "runtime", "profile": "ivy", "execution_generation": 7,
                                          "prompt_id": "approval-A", "choice": "once"])
        try await snapshot([], "new")
        #expect(center.entry("queue:B") == nil)
        #expect(frames.value.filter { $0["method"] == "approval.respond" }.count == 1)
    }

    @Test func aConflictingEnvelopeCannotEstablishApprovalOwnership() {
        let prompt: JSONValue = ["kind": "approval", "prompt_id": "B", "execution_generation": 7, "choices": ["once", "deny"]]
        for extra: [String: JSONValue] in [["profile": "other"], ["execution_generation": "bad"], ["session_id": .null]] {
            var envelope: [String: JSONValue] = ["session_id": "runtime", "subscription_id": "sub", "prompts": [prompt]]
            envelope.merge(extra) { _, value in value }
            let events = OpenRequestsIntercept.events(method: "session.resume", params: ["session_id": "runtime", "profile": "ivy"],
                                                      result: .object(envelope), epoch: 1)
            #expect(!events.contains { $0.type == "approval.request" })
            #expect(events.last?.approvalSnapshot?.complete == false)
        }
    }

    @Test func partialAndIncrementalListsReplayValidSiblingsWithoutPruning() {
        let valid: JSONValue = ["kind": "approval", "prompt_id": "B", "execution_generation": 7, "choices": ["once", "deny"]]
        for method in ["session.resume", "session.activate", "session.events.since"] {
            let prompts: JSONValue = method == "session.events.since" ? [valid] : [valid, .null]
            let events = OpenRequestsIntercept.events(method: method, params: [:],
                result: ["session_id": "runtime", "execution_generation": 7, "prompts": prompts], epoch: 1)
            #expect(events.first?.type == "approval.request")
            #expect(events.last?.payload["approval_ids"] == nil)
        }
    }

    @Test(arguments: ["session.resume", "session.activate"])
    func sparseOrUnrelatedSnapshotsCannotCloseAPendingApproval(method: String) throws {
        let client = PromptFakeClient()
        client.setReady(["session_authority": true])
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        resume(center, open: true)
        let id = "queue:approval-A"
        let original = try #require(center.approvalTarget(id))
        func snapshot(_ prompts: JSONValue, profile: String? = nil, epoch: Int = 1, current: Bool = true) {
            var params: [String: JSONValue] = ["session_id": "runtime"]
            params["profile"] = profile.map(JSONValue.string)
            let result: JSONValue = ["session_id": "runtime", "execution_generation": 7,
                                     "subscription_id": "test-sub", "open_requests": [], "prompts": prompts]
            for event in OpenRequestsIntercept.events(method: method, params: .object(params), result: result,
                                                        epoch: epoch, includeApprovals: current) { center.receive(event) }
        }
        snapshot([], profile: "other")
        snapshot([], epoch: 0)
        snapshot([], current: false)
        #expect(center.approvalTarget(id) == original)
        snapshot(.null)
        #expect(center.approvalTarget(id) == nil)
        snapshot([["kind": "approval", "prompt_id": "approval-A"]])
        snapshot([["kind": "approval", "prompt_id": "approval-A", "execution_generation": 6]])
        snapshot([["kind": "approval"]])
        snapshot([["kind": "", "prompt_id": "invalid"]])
        #expect(center.entry(id) != nil)
        #expect(client.answers.isEmpty && client.calls("approval.respond").isEmpty)
        snapshot([])
        #expect(center.entry(id) == nil)
    }
}
