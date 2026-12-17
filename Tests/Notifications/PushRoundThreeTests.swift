import Foundation
import Testing
import UserNotifications
@testable import HermesHQNative

nonisolated private final class PushNotificationFixtureCoder: NSCoder {
    let fields: [String: Any]
    init(_ fields: [String: Any]) { self.fields = fields; super.init() }
    override var allowsKeyedCoding: Bool { true }
    override func containsValue(forKey key: String) -> Bool { fields[key] != nil }
    override func decodeObject(forKey key: String) -> Any? { fields[key] }
    override func decodeInteger(forKey key: String) -> Int { 0 }
    override func decodeBool(forKey key: String) -> Bool { false }
}

@MainActor @Suite(.serialized) struct PushRoundThreeTests {
    private let stored = "20261003_101500_ab12cd"
    private func registrar() -> PushRegistrar {
        let defaults = UserDefaults(suiteName: "hq.tests.round3." + UUID().uuidString)!
        let push = PushRegistrar(defaults: defaults)
        push.availableOverride = true
        push.isAuthorized = { true }
        push.received(token: Data([1]))
        return push
    }

    @Test func focusCannotReviveRetiredIncarnation() async {
        let push = registrar()
        let call: PushRegistrar.Call = { _, _, _ in (200, [:]) }
        push.activate("owner-a", incarnation: "login-1")
        push.reconcileOwners(["owner-a": call])
        push.retire("owner-a")
        push.setOwner("owner-b")
        push.setOwner("owner-a")
        push.activate("owner-a")
        push.activate("owner-a", incarnation: "login-1")
        await push.forget("owner-a", call: call)
        push.activate("owner-a", incarnation: "login-1")
        #expect(push.loginGeneration("owner-a") == nil)
        push.activate("owner-a", incarnation: "login-2")
        #expect(push.loginGeneration("owner-a") != nil)
    }

    @Test func sameHostElectsOneOwnerAndSiblingDoesNotSuppressSocket() async {
        let push = registrar()
        var puts: [String] = []
        func call(_ owner: String) -> PushRegistrar.Call { { _, method, _ in
            if method == "GET" { return (200, ["kinds": ["turnDone"], "seal": true]) }
            if method == "PUT" { puts.append(owner) }
            return (200, [:])
        } }
        let calls = ["owner-b": call("owner-b"), "owner-a": call("owner-a")]
        let hosts = ["owner-a": PushPolicy.registrationHost(url: "HTTPS://EXAMPLE.INVALID:443/a/"),
                     "owner-b": PushPolicy.registrationHost(url: "https://example.invalid/b")]
        #expect(hosts["owner-a"] == hosts["owner-b"])
        push.reconcileOwners(calls, hosts: hosts)
        push.setOwner("owner-b")
        await push.register()
        #expect(puts == ["owner-a"])
        #expect(!push.delivers("message.complete", owner: "owner-b"))
        #expect(push.delivers("message.complete", owner: "owner-a"))
    }

    @Test func immutableAdapterRejectsGenerationDeadlineAndReusedTransport() async throws {
        for change in ["execution_generation", "expires_at", "request_id"] {
            let client = PromptFakeClient(accountId: "account-a")
            let center = ServerRequestCenter(client: client, autoStart: false, enabled: true)
            defer { center.shutdown() }
            center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: stored)
            let expiry = Date().addingTimeInterval(120).timeIntervalSince1970
            let params: JSONValue = ["request_id": "approval-1", "execution_generation": 1,
                "expires_at": .number(expiry), "command": "demo-command", "choices": ["once", "deny"]]
            var info: [AnyHashable: Any] = ["account": "owner-a", "gatewayAccountId": "account-a",
                "stored": stored, "profile": "default"]
            for (key, value) in LocalApprovalIdentity.fields(params: params, runtime: "runtime", generation: "login-1") { info[key] = value }
            let identity = try #require(LocalApprovalIdentity(info: info))
            var replacement = try #require(params.object)
            replacement[change] = change == "request_id" ? "approval-2" : .number(change == "expires_at" ? expiry + 1 : 2)
            center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
                payload: ["id": "transport", "method": "approval", "epoch": 1, "params": .object(replacement)]))
            #expect(try await identity.answer(center: center, approve: false, valid: { true }) == .gone)
            #expect(client.answers.isEmpty)
        }
    }

    @Test func deviceAccessDeleteUsesCapturedOwnerCall() async {
        let defaults = UserDefaults(suiteName: "hq.tests.device-round3." + UUID().uuidString)!
        defaults.set(["owner-a", "owner-b"], forKey: "hq.deviceAccess.holders")
        let center = DeviceAccessCenter(defaults: defaults)
        var deletes: [String] = []
        let captured: PushRegistrar.Call = { path, method, _ in
            if method == "DELETE" { deletes.append("owner-a:" + path) }
            return (204, nil)
        }
        await center.leaving(owner: "owner-a", call: captured)
        #expect(deletes == ["owner-a:" + DeviceAccess.route(PushRegistrar.deviceID)])
        #expect(defaults.stringArray(forKey: "hq.deviceAccess.holders") == ["owner-b"])
    }

    @Test func remoteTaskWithdrawalRequiresExactOwner() {
        let alerts: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            ("a", ["dispatch": ["kind": "task", "request": "same", "account": "owner-a"]]),
            ("b", ["dispatch": ["kind": "task", "request": "same", "account": "owner-b"]]),
            ("unknown", ["dispatch": ["kind": "task", "request": "same"]])]
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: ["same"], account: "a", owner: "owner-a") == ["a"])
        #expect(TaskReminders.deliveredToWithdraw(alerts, doneIDs: ["same"], account: "a").isEmpty)
    }

    @Test func foregroundFallbackFiresAndReadCancelsNextOne() async throws {
        let hub = NotificationHub()
        hub.foreground = { true }
        hub.fallbackDelay = .milliseconds(20)
        hub.accountIdForOwner = { $0 == "owner-fallback" ? "fallback-account" : nil }
        hub.remoteDelivers = { _, _ in true }
        hub.deliveredInventory = { [] }
        let entry = NotificationHub.Entry(who: NotificationWho(), stored: stored, profile: "default", badge: stored,
            accountId: "fallback-account", owner: "owner-fallback")
        var shown = 0
        hub.fallbackPeek = { _, _ in shown += 1 }
        let client = PromptFakeClient(accountId: "fallback-account")
        hub.bindDirectory(to: client)
        hub.viewing = "runtime"
        hub.observeSecondaryTurnEnd(accountId: "fallback-account", runtime: "runtime", seq: 0, failed: false, text: "Already seen", entry: entry)
        hub.viewing = nil
        try await Task.sleep(for: .milliseconds(50))
        #expect(shown == 0, "a reply seen on screen must not become unread when focus moves")
        hub.observeSecondaryTurnEnd(accountId: "fallback-account", runtime: "runtime", seq: 1, failed: false, text: "Demo reply", entry: entry)
        for _ in 0..<100 where shown == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(shown == 1)
        hub.observeSecondaryTurnEnd(accountId: "fallback-account", runtime: "runtime", seq: 2, failed: false, text: "Next reply", entry: entry)
        await hub.withdrawDeliveredNow(thread: stored, owner: "owner-fallback", profile: "default")
        try await Task.sleep(for: .milliseconds(50))
        #expect(shown == 1)
    }

    @Test func legacyUnknownIsNotAssignedByProductionActivationOrder() async throws {
        let defaults = UserDefaults(suiteName: "hq.tests.legacy-round3." + UUID().uuidString)!
        defaults.set(true, forKey: "hermes.push.registered")
        let push = PushRegistrar(defaults: defaults)
        push.setOwner("first-focused")
        push.activate("first-focused", incarnation: "legacy")
        push.reconcileOwners(["first-focused": { _, _, _ in (200, [:]) }])
        let data = try #require(defaults.data(forKey: "hermes.push.ledger"))
        let ledger = try JSONDecoder().decode(PushLedger.self, from: data)
        #expect(ledger.unknown)
        #expect(!ledger.owed.contains("first-focused"))
    }

    @Test func notificationApprovalsNeverEnqueueEvenAmbiguousAllows() async {
        let push = registrar()
        var posts = 0
        push.setOwner("owner-a")
        push.call = { _, method, _ in
            if method == "POST" { posts += 1 }
            return (0, nil)
        }
        let remote: [String: Any] = ["kind": "approval", "request": "approval-1", "session": stored, "sessionKey": "fixture", "token": "fixture",
            "account": "owner-a", "gatewayAccountId": "account-a", "runtime": "runtime", "stored": stored, "profile": "default",
            "executionGeneration": 1, "approvalDigest": String(repeating: "a", count: 64),
            "loginGeneration": push.loginGeneration("owner-a")!, "expiresAt": Date().addingTimeInterval(120).timeIntervalSince1970]
        await push.answer(remote, choice: "once", authenticated: true)
        await push.flush()
        await push.answer(remote, choice: "once", authenticated: true)
        #expect(!PushRegistrar.notificationApprovalAnswerCapabilityEnabled)
        #expect(posts == 0)
        #expect(push.debugState["pending"] == "0")
        var answers = PushAnswers()
        let deny = PushAnswers.Answer(request: "deny-1", sessionKey: "fixture", token: "fixture", session: stored,
            choice: "deny", owner: "owner-a", tappedAt: Date())
        #expect(answers.enqueue(deny) == .queued)
        #expect(answers.result(deny, status: 0, resolved: nil) == .waiting)
        #expect(answers.pending == [deny])
    }

    @Test func untaggedOrUnauthenticatedRemoteNeverUsesFocusedClient() async {
        let push = registrar()
        push.setOwner("owner-b")
        var posts = 0
        push.call = { _, method, _ in if method == "POST" { posts += 1 }; return (200, ["resolved": 1]) }
        let remote: [String: Any] = ["request": "approval-a", "session": stored, "sessionKey": "a", "token": "a"]
        await push.answer(remote, choice: "once", authenticated: true)
        await push.answer(remote.merging(["account": "owner-b"]) { _, rhs in rhs }, choice: "once")
        await push.flush()
        #expect(posts == 0)
    }

    @Test func reviewOnlyActionColdLaunchRetainsOwnerAndExplainsNoSend() async {
        let hub = NotificationHub()
        var words: [String] = []
        var opened: [String] = []
        hub.reviewOnlyFeedback = { words.append($0) }
        let info: [AnyHashable: Any] = ["stored": stored, "profile": "default", "account": "owner-a", "request": "approval-1"]
        await hub.respondLocalApproval(info: info, approve: true, isPush: false, category: NotificationHub.localApprovalCategory)
        #expect(opened.isEmpty)
        hub.accountIdForOwner = { $0 == "owner-a" ? "account-a" : nil }
        hub.openScopedChat = { account, stored, _ in opened.append(account + ":" + stored) }
        hub.openChat = { _, _ in Issue.record("must not use focused client") }
        #expect(opened == ["account-a:" + stored])
        #expect(words == ["Not sent. Open the chat to review."])
    }

    @Test func deliveredLocalActionRunsDelegateAndOnlyOpensOwningChat() async throws {
        let content = UNMutableNotificationContent()
        content.categoryIdentifier = NotificationHub.localApprovalCategory
        content.userInfo = ["stored": stored, "profile": "default", "account": "owner-a", "request": "approval-1"]
        let request = UNNotificationRequest(identifier: "approval-fixture", content: content, trigger: nil)
        let notification = try #require(UNNotification(coder: PushNotificationFixtureCoder(["request": request, "date": Date()])))
        let response = try #require(UNNotificationResponse(coder: PushNotificationFixtureCoder(["notification": notification, "actionIdentifier": "approve"])))
        let hub = NotificationHub()
        var opened: [String] = []
        var words: [String] = []
        var sends = 0
        hub.answerScopedLocal = { _, _ in sends += 1 }
        hub.reviewOnlyFeedback = { words.append($0) }
        hub.accountIdForOwner = { $0 == "owner-a" ? "account-a" : nil }
        hub.openChat = { _, _ in Issue.record("must not use focus") }
        hub.openScopedChat = { account, _, _ in opened.append(account) }
        await withCheckedContinuation { continuation in
            hub.userNotificationCenter(.current(), didReceive: response) { continuation.resume() }
        }
        #expect(opened == ["account-a"])
        #expect(words == ["Not sent. Open the chat to review."])
        #expect(sends == 0)
    }

    @Test func authenticatedDispatchOverridesOuterRoutingMarkers() {
        let info: [AnyHashable: Any] = ["stored": "outer", "profile": "wrong",
            "dispatch": ["session": stored, "profile": "default", "account": "owner-a"]]
        #expect(NotificationRules.target(info)?.session == stored)
        #expect(NotificationRules.target(info)?.profile == "default")
    }
}
