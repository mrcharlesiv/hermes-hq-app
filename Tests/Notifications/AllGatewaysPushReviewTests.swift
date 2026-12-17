import Foundation
import CryptoKit
import Testing
import UserNotifications
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct AllGatewaysPushReviewTests {
    private let stored = "20261003_101500_ab12cd"
    private func params(_ id: String) -> JSONValue {
        ["request_id": .string(id), "execution_generation": 1, "command": "demo-command", "choices": ["once", "deny"],
         "expires_at": .number(Date().addingTimeInterval(120).timeIntervalSince1970)]
    }
    private func info(_ p: JSONValue) -> [AnyHashable: Any] {
        var result: [AnyHashable: Any] = ["account": "gateway-a", "gatewayAccountId": "a", "runtime": "runtime",
            "stored": stored, "session": "runtime", "profile": "default", "loginGeneration": "generation"]
        for (k, v) in LocalApprovalIdentity.fields(params: p, runtime: "runtime", generation: "generation") { result[k] = v }
        return result
    }
    private func receive(_ center: ServerRequestCenter, transport: String, p: JSONValue) {
        center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
            payload: ["id": .string(transport), "method": "approval", "epoch": 1, "params": p]))
    }

    @Test func hubPostResponseAndSendPreserveImmutableIdentity() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: stored)
        let p = params("approval-r1")
        receive(center, transport: "transport", p: p)
        let hub = NotificationHub()
        hub.authorization = { true }
        hub.accountIdForOwner = { $0 == "gateway-a" ? "a" : nil }
        var delivered: UNNotificationRequest?
        hub.delivery = { delivered = $0 }
        hub.answerScopedLocal = { payload, approve in
            guard let identity = LocalApprovalIdentity(info: payload) else { Issue.record("identity missing"); return }
            let result = try? await identity.answer(center: center, approve: approve, valid: { true })
            #expect(result == .unconfirmed)
        }
        let entry = NotificationHub.Entry(who: NotificationWho(), stored: stored, profile: "default", badge: stored, accountId: "a", owner: "gateway-a")
        let fields = info(p).reduce(into: [String: String]()) { if let k = $1.key as? String, let v = $1.value as? String { $0[k] = v } }
        #expect(await hub.post(kind: "approval.request", session: "runtime", text: "demo-command", request: "approval-r1", entry: entry, approvalInfo: fields))
        let request = try #require(delivered)
        #expect(request.content.userInfo["runtime"] as? String == "runtime")
        #expect(request.content.userInfo["stored"] as? String == stored)
        #expect(request.content.userInfo["request"] as? String == "approval-r1")
        #expect(request.content.categoryIdentifier.isEmpty)
        await hub.respondLocalApproval(info: request.content.userInfo, approve: false, isPush: false, category: NotificationHub.localApprovalCategory)
        #expect(client.answers.isEmpty)
    }

    @Test func oldAlertCannotAnswerReplacementWithReusedTransport() async throws {
        for transport in ["different-transport", "transport"] {
            let client = PromptFakeClient()
            let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
            defer { center.shutdown() }
            center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: stored)
            let old = try #require(LocalApprovalIdentity(info: info(params("approval-r1"))))
            receive(center, transport: transport, p: params("approval-r2"))
            #expect(try await old.answer(center: center, approve: true, valid: { true }) == .gone)
            #expect(client.answers.isEmpty)
        }
    }

    @Test func missingMappingExpiredAndRetiredAlertsNeverSend() async throws {
        let client = PromptFakeClient()
        let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
        defer { center.shutdown() }
        let p = params("approval-r1")
        receive(center, transport: "transport", p: p)
        let payload = info(p)
        let identity = try #require(LocalApprovalIdentity(info: payload))
        #expect(try await identity.answer(center: center, approve: true, valid: { true }) == .gone)
        center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: stored)
        #expect(try await identity.answer(center: center, approve: true, valid: { false }) == .gone)
        var expired = payload; expired["expiresAt"] = "1"
        #expect(LocalApprovalIdentity(info: expired) == nil)
        var legacy = payload; legacy["approvalDigest"] = nil
        #expect(LocalApprovalIdentity(info: legacy) == nil)
        #expect(client.answers.isEmpty)
    }

    @Test func pushTriggerAndWrongCategoryCannotUseLocalActions() async {
        let hub = NotificationHub()
        hub.accountIdForOwner = { _ in "a" }
        var answers = 0
        hub.answerScopedLocal = { _, _ in answers += 1 }
        let payload = info(params("approval-r1"))
        await hub.respondLocalApproval(info: payload, approve: false, isPush: true, category: NotificationHub.localApprovalCategory)
        await hub.respondLocalApproval(info: payload, approve: false, isPush: false, category: NotificationHub.approvalCategory)
        #expect(answers == 0)
        await hub.respondLocalApproval(info: payload, approve: false, isPush: false, category: NotificationHub.localApprovalCategory)
        #expect(answers == 0)
    }

    @Test func sealOwnerMismatchAndModifiedProofCannotRoute() throws {
        let key = Data(repeating: 3, count: 32)
        let remote: [String: Any] = ["account": "gateway-b", "session": stored, "request": "r1", "kind": "read"]
        let inner: [String: Any] = ["dispatch": remote]
        let bytes = try JSONSerialization.data(withJSONObject: inner)
        let box = try AES.GCM.seal(bytes, using: SymmetricKey(data: key), authenticating: PushSeal.aad)
        let payload: [AnyHashable: Any] = ["seal": ["v": 1, "kid": PushSeal.kid(key), "box": box.combined!.base64EncodedString()]]
        #expect(PushSeal.trustedOpened(payload, ownedKeys: [.init(owner: "gateway-a", key: key)]).isEmpty)
        let owned = [PushSeal.OwnedKey(owner: "gateway-b", key: key)]
        var opened = PushSeal.trustedOpened(payload, ownedKeys: owned)
        #expect(NotificationRules.account(opened) == "gateway-b")
        var modified = remote; modified["kind"] = "approval"; opened["dispatch"] = modified
        #expect(PushSeal.trustedOpened(opened, ownedKeys: owned).isEmpty)
    }

    @Test func completeSealedApprovalIsReviewOnlyAndLegacyQueueIsNotReplayed() throws {
        let key = Data(repeating: 4, count: 32)
        let remote = info(params("approval-r1")).reduce(into: [String: Any]()) { if let k = $1.key as? String { $0[k] = $1.value } }
            .merging(["kind": "approval", "sessionKey": "fixture-session", "token": "fixture-token"]) { old, _ in old }
        #expect(PushSeal.approvalFieldsComplete(remote))
        let bytes = try JSONSerialization.data(withJSONObject: ["dispatch": remote,
            "aps": ["alert": ["title": "Bot", "body": "demo-command"], "category": NotificationHub.approvalCategory]])
        let box = try AES.GCM.seal(bytes, using: SymmetricKey(data: key), authenticating: PushSeal.aad)
        let content = UNMutableNotificationContent()
        content.userInfo = ["seal": ["v": 1, "kid": PushSeal.kid(key), "box": box.combined!.base64EncodedString()]]
        let env = NotificationOpener.Environment(keys: { [key] }, ownedKeys: { [.init(owner: "gateway-a", key: key)] }, face: { _, _ in nil }, locked: { false }, record: { _ in })
        let opened = NotificationOpener.process(content, environment: env)
        #expect(opened.categoryIdentifier.isEmpty)
        var queue = PushAnswers()
        let answer = PushAnswers.Answer(request: "legacy", sessionKey: "fixture", token: "fixture", session: stored, choice: "deny", owner: "gateway-a", tappedAt: Date())
        #expect(queue.enqueue(answer) == .queued)
        queue.discardUnverifiableLegacyAlerts()
        #expect(queue.pending.isEmpty)
    }

    @Test func pendingSettlementIsOwnerScoped() {
        var queue = PushAnswers()
        func answer(_ owner: String) -> PushAnswers.Answer {
            .init(request: "same", sessionKey: "fixture", token: "fixture", session: stored, choice: "deny", owner: owner, tappedAt: Date())
        }
        let a = answer("gateway-a"), b = answer("gateway-b")
        #expect(queue.enqueue(a) == .queued)
        #expect(queue.enqueue(b) == .queued)
        queue.settle("same")
        #expect(queue.pending.count == 2)
        queue.settle("same", owner: "gateway-a")
        #expect(queue.pending == [b])
        #expect(queue.enqueue(a) == .duplicate)
        #expect(queue.enqueue(b) == .duplicate)
    }

    @Test func deliveredInventoriesWithdrawOnlyOriginatingOwnerAndProfile() async {
        let hub = NotificationHub()
        var inventory: [UNNotificationRequest] = []
        for (id, owner, profile) in [("a", "gateway-a", "default"), ("b", "gateway-b", "default"), ("other-profile", "gateway-a", "other")] {
            let content = UNMutableNotificationContent()
            content.userInfo = NotificationText.localInfo(session: stored, stored: stored, request: "", kind: "message.complete", profile: profile, accountId: id, owner: owner)
            content.threadIdentifier = NotificationScope.thread(owner: owner, profile: profile, stored: stored)
            inventory.append(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
        let legacy = UNMutableNotificationContent(); legacy.userInfo = ["session": stored]; legacy.threadIdentifier = stored
        inventory.append(UNNotificationRequest(identifier: "ambiguous-legacy", content: legacy, trigger: nil))
        hub.deliveredInventory = { inventory }
        var removed: [String] = []
        hub.removeDelivered = { ids in removed += ids; inventory.removeAll { ids.contains($0.identifier) } }
        await hub.withdrawDeliveredNow(thread: stored, owner: "gateway-a", profile: "default")
        #expect(removed == ["a"])
        #expect(Set(inventory.map(\.identifier)) == ["b", "other-profile", "ambiguous-legacy"])
    }

    @Test func gatedPutDeleteNextLoginAreSerialized() async {
        let defaults = UserDefaults(suiteName: "hq.tests.push-review." + UUID().uuidString)!
        let push = registrar(defaults)
        var events: [String] = []
        var gate: CheckedContinuation<Void, Never>?
        var block = true
        let call: PushRegistrar.Call = { _, method, _ in
            if method == "GET" { return (200, ["kinds": ["turnDone"], "seal": false]) }
            events.append(method)
            if method == "PUT", block {
                block = false
                await withCheckedContinuation { gate = $0 }
                events.append("PUT-completed")
            }
            return (200, [:])
        }
        push.reconcileOwners(["gateway-a": call])
        let registering = Task { await push.register() }
        for _ in 0..<200 where gate == nil { try? await Task.sleep(for: .milliseconds(10)) }
        guard let release = gate else { Issue.record("PUT gate not reached"); registering.cancel(); return }
        push.retire("gateway-a")
        let forgetting = Task { await push.forget("gateway-a", call: call) }
        push.activate("gateway-a", incarnation: "new-authenticated-session")
        push.reconcileOwners(["gateway-a": call])
        push.received(token: Data([2]))
        await push.register()
        #expect(events == ["PUT"])
        release.resume()
        await registering.value
        await forgetting.value
        for _ in 0..<200 where events.filter({ $0 == "PUT" }).count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(Array(events.prefix(4)) == ["PUT", "PUT-completed", "DELETE", "PUT"])
        #expect(push.loginGeneration("gateway-a") != nil)
    }

    private func registrar(_ defaults: UserDefaults) -> PushRegistrar {
        let push = PushRegistrar(defaults: defaults)
        push.availableOverride = true; push.isAuthorized = { true }; push.received(token: Data([1]))
        return push
    }

    @Test func upgradeWithNotificationsOffDeletesConfirmedCandidateAndOwed() async throws {
        let defaults = UserDefaults(suiteName: "hq.tests.push-review." + UUID().uuidString)!
        var legacy = PushLedger()
        legacy.registered("gateway-a", kinds: ["turnDone"])
        legacy.attempt("gateway-b")
        legacy.owe("gateway-c")
        defaults.set(try JSONEncoder().encode(legacy), forKey: "hermes.push.ledger")
        var prefs = NotificationPrefs(); prefs.enabled = false; prefs.save(defaults)
        let push = registrar(defaults)
        var deletes: [String] = []
        func call(_ owner: String) -> PushRegistrar.Call { { _, method, _ in
            if method == "DELETE" { deletes.append(owner) }
            return (200, [:])
        } }
        let calls = ["gateway-a": call("gateway-a"), "gateway-b": call("gateway-b"), "gateway-c": call("gateway-c")]
        push.reconcileOwners(calls)
        await push.register()
        #expect(Set(deletes) == Set(calls.keys))
        push.reconcileOwners(calls)
        await push.register()
        #expect(deletes.count == 3, "migration must not resurrect consumed debt")
    }

    @Test func failedDeleteSurvivesRestartInDetachedDebtIndex() async {
        let defaults = UserDefaults(suiteName: "hq.tests.push-review." + UUID().uuidString)!
        let push = registrar(defaults)
        var deleteStatus = 0
        let call: PushRegistrar.Call = { _, method, _ in
            method == "GET" ? (200, ["kinds": ["turnDone"], "seal": false]) : (method == "DELETE" ? deleteStatus : 200, [:])
        }
        push.reconcileOwners(["gateway-a": call]); await push.register()
        await push.forget("gateway-a", call: call)
        let restored = registrar(defaults)
        #expect(restored.owedRemovals.contains("gateway-a"))
        deleteStatus = 200
        #expect(await restored.removeDevice(from: "gateway-a", call: call) == 200)
        #expect(!restored.owedRemovals.contains("gateway-a"))
    }

    @Test func retiringOwnerRejectsFocusTokenAndReconciliation() async {
        let defaults = UserDefaults(suiteName: "hq.tests.push-review." + UUID().uuidString)!
        let push = registrar(defaults)
        var puts = 0
        let call: PushRegistrar.Call = { _, method, _ in
            if method == "PUT" { puts += 1 }
            return (200, ["kinds": ["turnDone"], "seal": false])
        }
        push.reconcileOwners(["gateway-a": call]); await push.register()
        let generation = push.loginGeneration("gateway-a")
        push.retire("gateway-a")
        push.setOwner("gateway-b")
        push.received(token: Data([2]))
        push.reconcileOwners(["gateway-a": call]); await push.register()
        #expect(puts == 1)
        #expect(generation != nil && push.loginGeneration("gateway-a") == nil)
        #expect(!push.delivers("message.complete", owner: "gateway-a"))
    }
}
