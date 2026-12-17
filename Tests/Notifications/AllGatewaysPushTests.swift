import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct AllGatewaysPushTests {
    private final class Plugin {
        var calls: [(String, String, [String: Any]?)] = []
        var deviceStatus = 200
        var call: PushRegistrar.Call {
            { [self] path, method, body in
                calls.append((path, method, body))
                if path.hasSuffix("/status") {
                    return (200, ["ok": true, "kinds": ["turnDone", "approval"], "seal": true])
                }
                return (deviceStatus, ["ok": true, "resolved": 1])
            }
        }
        var puts: [[String: Any]] { calls.filter { $0.1 == "PUT" && $0.0.contains("/devices/") }.compactMap { $0.2 } }
        var deletes: Int { calls.filter { $0.1 == "DELETE" }.count }
    }

    private func make() -> (PushRegistrar, UserDefaults) {
        let defaults = UserDefaults(suiteName: "hq.tests.multi-push." + UUID().uuidString)!
        let push = PushRegistrar(defaults: defaults)
        push.availableOverride = true
        push.isAuthorized = { true }
        push.received(token: Data([1]))
        return (push, defaults)
    }

    @Test func bothOwnersRegisterAndFocusNeverDeletes() async {
        let (push, _) = make()
        let a = Plugin(), b = Plugin()
        push.reconcileOwners(["gateway-a": a.call, "gateway-b": b.call])
        for focus in ["gateway-a", "gateway-b", "gateway-a"] {
            push.setOwner(focus)
            await push.register()
        }
        #expect(a.puts.count == 3 && b.puts.count == 3)
        #expect(a.puts.allSatisfy { $0["account"] as? String == "gateway-a" && $0["profile"] as? String == "*" })
        #expect(b.puts.allSatisfy { $0["account"] as? String == "gateway-b" && $0["profile"] as? String == "*" })
        #expect(a.deletes == 0 && b.deletes == 0)
        #expect(push.delivers("message.complete", owner: "gateway-a"))
        #expect(push.delivers("message.complete", owner: "gateway-b"))
    }

    @Test func tokenRotationAndPreferencesReachBothOwners() async {
        let (push, defaults) = make()
        let a = Plugin(), b = Plugin()
        push.reconcileOwners(["gateway-a": a.call, "gateway-b": b.call])
        await push.register()
        push.received(token: Data([2]))
        // Token delivery schedules both workers; wait on their observable payloads.
        for _ in 0..<100 where a.puts.last?["token"] as? String != "02" || b.puts.last?["token"] as? String != "02" {
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(a.puts.last?["token"] as? String == "02")
        #expect(b.puts.last?["token"] as? String == "02")
        var prefs = NotificationPrefs.load(defaults)
        prefs.previews = false
        prefs.kinds["approval"] = false
        prefs.save(defaults)
        await push.register()
        for plugin in [a, b] {
            #expect(plugin.puts.last?["previews"] as? Bool == false)
            #expect((plugin.puts.last?["kinds"] as? [String: Bool])?["approval"] == false)
        }
    }

    @Test func forgettingOneOwnerLeavesTheOtherRegistered() async {
        let (push, _) = make()
        let a = Plugin(), b = Plugin()
        push.reconcileOwners(["gateway-a": a.call, "gateway-b": b.call])
        await push.register()
        await push.forget("gateway-a", call: a.call)
        #expect(a.deletes == 1 && b.deletes == 0)
        #expect(push.delivers("message.complete", owner: "gateway-b"))
        #expect(push.registrations["gateway-a"] == nil)
    }

    @Test func disabledPreferencesRemoveBothOwners() async {
        let (push, defaults) = make()
        let a = Plugin(), b = Plugin()
        push.reconcileOwners(["gateway-a": a.call, "gateway-b": b.call])
        await push.register()
        var prefs = NotificationPrefs.load(defaults)
        prefs.enabled = false
        prefs.save(defaults)
        await push.register()
        #expect(a.deletes == 1 && b.deletes == 1)
    }

    @Test func registeredOwnersDoNotAlsoPostSocketBanners() async {
        let (push, _) = make()
        let a = Plugin(), b = Plugin()
        push.reconcileOwners(["gateway-a": a.call, "gateway-b": b.call])
        await push.register()
        let hub = NotificationHub()
        hub.remoteDelivers = { push.delivers($0, owner: $1) }
        var local = 0
        hub.socketAlert = { _, _, _, _ in local += 1 }
        for (account, owner) in [("a", "gateway-a"), ("b", "gateway-b")] {
            let entry = NotificationHub.Entry(who: NotificationWho(), stored: "20261003_101500_ab12cd", profile: "default", badge: "demo", accountId: account, owner: owner)
            hub.observeSecondaryTurnEnd(accountId: account, runtime: "runtime", seq: 42, failed: false, text: "Fixture reply", entry: entry)
        }
        #expect(local == 0, "APNs is the only banner path for every registered owner")
    }

    @Test func socketFallbackDeduplicatesByOwnerSessionAndEventAcrossFocus() {
        let hub = NotificationHub()
        hub.remoteDelivers = { _, _ in false }
        var local: [String] = []
        hub.socketAlert = { _, _, _, entry in local.append(entry?.owner ?? "") }
        for (account, owner) in [("a", "gateway-a"), ("b", "gateway-b")] {
            let entry = NotificationHub.Entry(who: NotificationWho(), stored: "20261003_101500_ab12cd", profile: "default", badge: "demo", accountId: account, owner: owner)
            hub.observeSecondaryTurnEnd(accountId: account, runtime: "runtime", seq: 42, failed: false, text: "Fixture reply", entry: entry)
            // The very same reply is replayed after its owner becomes primary.
            hub.observeTurnEnd(runtime: "runtime", seq: 42, failed: false, text: "Fixture reply", entry: entry)
        }
        #expect(local == ["gateway-a", "gateway-b"])
    }

    @Test func warmAndColdOwnedTapsDoNotUseTheFocusedGateway() {
        let stored = "20261003_101500_ab12cd"
        for cold in [false, true] {
            let hub = NotificationHub()
            var routes: [String] = []
            if cold { hub.queueOwnedChat(stored, profile: "default", owner: "gateway-a") }
            hub.accountIdForOwner = { $0 == "gateway-a" ? "a" : nil }
            hub.openChat = { _, _ in routes.append("unscoped") }
            hub.openScopedChat = { account, session, profile in
                #expect(session == stored && profile == "default")
                routes.append(account)
            }
            if !cold { hub.queueOwnedChat(stored, profile: "default", owner: "gateway-a") }
            #expect(routes == ["a"])
            hub.queueOwnedChat(stored, profile: "default", owner: "missing")
            #expect(routes == ["a"], "a removed owner must not fall through to foreground")
            hub.openScoped(accountId: "b", stored: stored, profile: "default")
            #expect(routes == ["a", "b"])
        }
    }

    @Test func coldTaskTapsWaitForTheScopedHandlerAndNeverUseForeground() {
        let hub = NotificationHub()
        var routed: [String] = []
        hub.queueTask("task-demo", profile: "default", account: "gateway-a")
        hub.accountIdForOwner = { $0 == "gateway-a" ? "a" : nil }
        hub.openTask = { _, _ in routed.append("unscoped") }
        #expect(routed.isEmpty)
        hub.openScopedTask = { account, id, profile in
            #expect(id == "task-demo" && profile == "default")
            routed.append(account)
        }
        #expect(routed == ["a"])
    }

    @Test func approvalNeverUsesAnyOwnersClientOrChangesFocus() async {
        let (push, _) = make()
        let a = Plugin(), b = Plugin()
        push.reconcileOwners(["gateway-a": a.call, "gateway-b": b.call])
        push.setOwner("gateway-b")
        push.ownerCall = { $0 == "gateway-a" ? a.call : ($0 == "gateway-b" ? b.call : nil) }
        await push.answer(["kind": "approval", "request": "req_demo", "session": "20261003_101500_ab12cd", "sessionKey": "demo", "token": "fixture", "account": "gateway-a",
            "gatewayAccountId": "account-a", "runtime": "runtime", "stored": "20261003_101500_ab12cd", "profile": "default",
            "executionGeneration": 1, "approvalDigest": String(repeating: "a", count: 64),
            "loginGeneration": push.loginGeneration("gateway-a")!, "expiresAt": Date().addingTimeInterval(120).timeIntervalSince1970], choice: "deny", authenticated: true)
        #expect(!a.calls.contains { $0.0.contains("/approvals/") && $0.1 == "POST" })
        #expect(!b.calls.contains { $0.0.contains("/approvals/") })
        #expect(push.owner == "gateway-b")
    }

    @Test func signOutClearsOnlyTheFocusedOwner() async {
        let (push, _) = make()
        let a = Plugin(), b = Plugin()
        push.reconcileOwners(["gateway-a": a.call, "gateway-b": b.call])
        push.setOwner("gateway-a")
        await push.register()
        await push.unregister()
        push.clear()
        #expect(a.deletes == 1 && b.deletes == 0)
        #expect(push.delivers("message.complete", owner: "gateway-b"))
    }

    @Test func localApprovalNeverAnswersTheOtherOwnersSameRequest() async throws {
        let a = PromptFakeClient(), b = PromptFakeClient()
        let centers = [a, b].map { ServerRequestCenter(client: $0, autoStart: false, enabled: true) }
        defer { centers.forEach { $0.shutdown() } }
        for center in centers {
            center.bound(runtime: "runtime", previous: nil, profile: "default", profileParam: "default", storedId: "20261003_101500_ab12cd")
            center.receive(GatewayEvent(type: LocalEvent.serverRequest, sessionId: "runtime", seq: nil,
                payload: ["id": "req_demo", "method": "approval", "epoch": 1,
                         "params": ["request_id": "req_demo", "session_id": "runtime", "command": "demo-command", "choices": ["once", "deny"]]]))
        }
        let digest = ServerRequestCenter.approvalDigest(of: centers[0].entries[0].params)
        #expect(try await centers[0].answerApprovalFromAlert(requestId: "req_demo", choice: .deny, expectedDigest: digest,
            expiresAt: nil, owner: a.account.id, runtime: "runtime", generation: nil) == .unconfirmed)
        #expect(a.answers.count == 1 && b.answers.isEmpty)
        #expect(try await centers[1].answerApprovalFromAlert(requestId: "req_demo", choice: .once, expectedDigest: digest,
            expiresAt: nil, owner: b.account.id, runtime: "wrong", generation: nil) == .gone)
        #expect(try await centers[1].answerApprovalFromAlert(requestId: "req_demo", choice: .once, expectedDigest: digest,
            expiresAt: nil, owner: "other-owner", runtime: "runtime", generation: nil) == .gone)
        #expect(b.answers.isEmpty)
    }

    @Test func ownerThreadsAndLegacyWithdrawalNeverCollide() {
        let stored = "20261003_101500_ab12cd"
        let a = NotificationText.localInfo(session: stored, stored: stored, request: "", kind: "message.complete", profile: "default", accountId: "a", owner: "gateway-a")
        let b = NotificationText.localInfo(session: stored, stored: stored, request: "", kind: "message.complete", profile: "default", accountId: "b", owner: "gateway-b")
        let thread = NotificationScope.thread(owner: "gateway-a", profile: "default", stored: stored)
        #expect(thread != NotificationScope.thread(owner: "gateway-b", profile: "default", stored: stored))
        #expect(thread != NotificationScope.thread(owner: "gateway-a", profile: "other", stored: stored))
        #expect(NotificationScope.matches(info: a, thread: stored, owner: "gateway-a", profile: "default", stored: stored))
        #expect(!NotificationScope.matches(info: b, thread: stored, owner: "gateway-a", profile: "default", stored: stored))
        #expect(!NotificationScope.matches(info: [:], thread: stored, owner: "gateway-a", profile: "default", stored: stored))
    }
}
