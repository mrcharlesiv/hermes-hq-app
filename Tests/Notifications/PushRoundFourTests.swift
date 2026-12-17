import Foundation
import Testing
import UserNotifications
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct PushRoundFourTests {
    private let stored = "20261003_101500_ab12cd"
    private func registrar() -> PushRegistrar {
        let defaults = UserDefaults(suiteName: "hq.tests.round4." + UUID().uuidString)!
        let push = PushRegistrar(defaults: defaults)
        push.availableOverride = true
        push.isAuthorized = { true }
        push.received(token: Data([1]))
        return push
    }

    @Test func notificationApprovalsHaveNoActionsOrPostCapability() async {
        #expect(!PushRegistrar.notificationApprovalAnswerCapabilityEnabled)
        #expect(NotificationHub.categories().allSatisfy { $0.actions.isEmpty })
        let push = registrar()
        var posts = 0
        push.setOwner("owner")
        push.call = { _, method, _ in if method == "POST" { posts += 1 }; return (200, [:]) }
        for choice in ["once", "deny"] {
            await push.answer(["request": "r", "session": stored], choice: choice, authenticated: true)
        }
        await push.flush()
        #expect(posts == 0)
        #expect(push.debugState["pending"] == "0")
    }

    @Test func replacementRotatesGenerationAndLateRetirementIsRejected() async {
        let push = registrar()
        push.activate("owner", incarnation: "first")
        let first = push.loginGeneration("owner")
        push.activate("owner", incarnation: "replacement")
        let replacement = push.loginGeneration("owner")
        #expect(first != replacement)
        #expect(!push.retire("owner", incarnation: "first"))
        await push.forget("owner", call: nil, incarnation: "first")
        #expect(push.loginGeneration("owner") == replacement)
    }

    @Test func replacementSignOutWhilePredecessorDrainsDoesNotReactivateIt() async {
        let push = registrar()
        push.activate("owner", incarnation: "first")
        #expect(push.retire("owner", incarnation: "first"))
        push.activate("owner", incarnation: "replacement")
        #expect(push.retire("owner", incarnation: "replacement"))
        await push.forget("owner", call: nil, incarnation: "replacement")
        push.activate("owner", incarnation: "replacement")
        #expect(push.loginGeneration("owner") == nil)
        push.activate("owner", incarnation: "third")
        #expect(push.loginGeneration("owner") != nil)
    }

    @Test func renderedPeekUsesNormalPrivacyCopy() {
        let entry = NotificationHub.Entry(who: NotificationWho(), stored: stored, profile: "default", badge: stored)
        let copy = NotificationHub.peekCopy(entry: entry, body: "private fixture reply", previews: false)
        #expect(copy.title.isEmpty)
        #expect(copy.subtitle.isEmpty)
        #expect(copy.body == "New reply")
        #expect(!copy.body.contains("private"))
        let view = ReplyPeek.PeekView()
        view.fill(PeekAlert(name: copy.title, body: copy.body, chat: copy.subtitle,
                            session: stored, profile: "default", face: nil), others: 0)
        #expect(view.accessibilityLabel?.contains("private") == false)
        #expect(view.accessibilityLabel?.contains("New reply") == true)
    }

    @Test func primaryPeekTapWithTwoOwnersKeepsResolvedAccount() {
        let hub = NotificationHub()
        let primary = PromptFakeClient(accountId: "primary")
        hub.bindDirectory(to: primary)
        hub.accountIdForOwner = { $0 == "owner-a" ? "primary" : "secondary" }
        hub.openChat = { _, _ in Issue.record("ambiguous unscoped route") }
        var opened = ""
        hub.openScopedChat = { account, _, _ in opened = account }
        hub.tappedPeek(PeekAlert(name: "", body: "Fixture reply", session: stored,
                                profile: "default", accountId: "primary", face: nil), originatingClient: primary)
        #expect(opened == "primary")
    }

    @Test func unsealedRegistrationKeepsSocketFallback() async {
        let defaults = UserDefaults(suiteName: "hq.tests.round4.unsealed." + UUID().uuidString)!
        var legacy = PushLedger()
        legacy.registered("owner", kinds: ["turnDone", "approval"])
        defaults.set(try? JSONEncoder().encode(["owner": legacy]), forKey: "hermes.push.ownerLedgers.v2")
        let push = PushRegistrar(defaults: defaults)
        push.availableOverride = true
        push.isAuthorized = { true }
        push.received(token: Data([1]))
        var asked: [String: Bool] = [:]
        push.reconcileOwners(["owner": { _, method, body in
            if method == "GET" { return (200, ["seal": false, "kinds": ["turnDone", "approval"]]) }
            if method == "PUT" { asked = body?["kinds"] as? [String: Bool] ?? [:] }
            return (200, [:])
        }])
        #expect(!push.delivers("message.complete", owner: "owner"), "an upgraded ledger must not authenticate an unverified channel")
        await push.register()
        #expect(!push.delivers("message.complete", owner: "owner"))
        #expect(asked["turnDone"] == false && asked["approval"] == false)
        let hub = NotificationHub()
        hub.remoteDelivers = { push.delivers($0, owner: $1) }
        var local = 0
        hub.socketAlert = { _, _, _, _ in local += 1 }
        let entry = NotificationHub.Entry(who: NotificationWho(), stored: stored, profile: "default", badge: stored, accountId: "account", owner: "owner")
        hub.observeSecondaryTurnEnd(accountId: "account", runtime: "runtime", seq: 1, failed: false, text: "Fixture reply", entry: entry)
        #expect(local == 1)
    }

    @Test func pushFirstThenSocketShowsNoSecondPeek() async throws {
        let hub = NotificationHub()
        hub.foreground = { true }
        hub.fallbackDelay = .milliseconds(5)
        hub.accountIdForOwner = { _ in "account" }
        hub.remoteDelivers = { _, _ in true }
        let entry = NotificationHub.Entry(who: NotificationWho(), stored: stored, profile: "default", badge: stored, accountId: "account", owner: "owner")
        #expect(!hub.observedReply(owner: "owner", profile: "default", stored: stored, body: "Fixture reply"))
        var peeks = 0
        hub.fallbackPeek = { _, _ in peeks += 1 }
        hub.observeSecondaryTurnEnd(accountId: "account", runtime: "runtime", seq: 1, failed: false, text: "Fixture reply", entry: entry)
        try await Task.sleep(for: .milliseconds(30))
        #expect(peeks == 0)
    }

    private final class Gate {
        var entered = false
        var opened = false
        var continuation: CheckedContinuation<Void, Never>?
        func wait() async {
            entered = true
            if opened { return }
            await withCheckedContinuation { continuation = $0 }
        }
        func open() { opened = true; continuation?.resume(); continuation = nil }
    }

    @Test func displacedSameHostPutDrainsBeforeWinnerHandoff() async throws {
        let push = registrar()
        let gate = Gate()
        var writes: [String] = []
        let b: PushRegistrar.Call = { _, method, _ in
            if method == "GET" { return (200, ["seal": true, "kinds": ["turnDone"]]) }
            if method == "PUT" { writes.append("b-start"); await gate.wait(); writes.append("b-end") }
            return (200, [:])
        }
        let a: PushRegistrar.Call = { _, method, _ in
            if method == "GET" { return (200, ["seal": true, "kinds": ["turnDone"]]) }
            if method == "PUT" { writes.append("a") }
            return (200, [:])
        }
        push.reconcileOwners(["b": b], hosts: ["b": "host"])
        let first = Task { await push.register() }
        defer { gate.open() }
        for _ in 0..<100 where !gate.entered { try await Task.sleep(for: .milliseconds(5)) }
        #expect(gate.entered)
        push.reconcileOwners(["a": a, "b": b], hosts: ["a": "host", "b": "host"])
        let second = Task { await push.register() }
        await Task.yield()
        #expect(writes == ["b-start"])
        gate.open()
        await first.value
        await second.value
        #expect(writes == ["b-start", "b-end", "a"])
        #expect(!push.delivers("message.complete", owner: "b"))
    }

    @Test func sameHostRemovalReelectsSurvivor() async {
        let push = registrar()
        var puts: [String] = []
        func call(_ owner: String) -> PushRegistrar.Call { { _, method, _ in
            if method == "GET" { return (200, ["seal": true, "kinds": ["turnDone"]]) }
            if method == "PUT" { puts.append(owner) }
            return (200, [:])
        } }
        let a = call("a"), b = call("b")
        push.activate("a", incarnation: "a1")
        push.activate("b", incarnation: "b1")
        push.reconcileOwners(["a": a, "b": b], hosts: ["a": "host", "b": "host"])
        await push.register()
        #expect(puts == ["a"])
        await push.forget("a", call: a, incarnation: "a1")
        push.reconcileOwners(["b": b], hosts: ["b": "host"])
        await push.register()
        #expect(puts.contains("b"))
        #expect(!push.delivers("message.complete", owner: "a"))
    }

    @Test func deviceAccessRecoveryRestoresSharingAfterFailedSwitch() async {
        let defaults = UserDefaults(suiteName: "hq.tests.round4.device." + UUID().uuidString)!
        var settings = DeviceAccess.Settings()
        settings.contacts = [.phone]
        settings.save(defaults)
        let center = DeviceAccessCenter(defaults: defaults)
        let push = PushRegistrar.shared
        let previousOwner = push.owner, previousCall = push.call
        defer { push.setOwner(previousOwner); push.call = previousCall }
        var methods: [String] = []
        let call: PushRegistrar.Call = { _, method, _ in methods.append(method); return (200, [:]) }
        push.setOwner("round4-device-owner")
        push.call = call
        #expect(await center.tellGateway() == 200)
        await center.leaving(owner: "round4-device-owner", call: call)
        #expect(await center.tellGateway() == 0)
        center.accountReady() // Same recovery invoked by notificationsResume after a failed switch.
        #expect(await center.tellGateway() == 200)
        #expect(methods.prefix(2) == ["PUT", "DELETE"])
        #expect(methods.dropFirst(2).contains("PUT"))
        await Task.yield()
        let count = methods.count
        await center.woke(owner: "another-owner")
        #expect(methods.count == count)
    }

    @Test func legacyAccountIdRoutesAndFeedbackSurvivesHubRecreation() async {
        let hub = NotificationHub()
        hub.ownerForAccountId = { _ in "round4-review-owner" }
        hub.accountIdForOwner = { _ in "account" }
        var opened = false
        hub.openScopedChat = { account, session, _ in opened = account == "account" && session == stored }
        await hub.respondLocalApproval(info: ["gatewayAccountId": "account", "stored": stored, "profile": "default"], approve: true, isPush: false, category: NotificationHub.localApprovalCategory)
        #expect(opened)
        let relaunched = NotificationHub()
        var words = ""
        relaunched.reviewOnlyFeedback = { words = $0 }
        relaunched.reviewArrived(owner: "wrong-owner", profile: "default", stored: stored)
        #expect(words.isEmpty)
        relaunched.reviewArrived(owner: "round4-review-owner", profile: "default", stored: stored)
        #expect(words == "Not sent. Open the chat to review.")
    }
}
