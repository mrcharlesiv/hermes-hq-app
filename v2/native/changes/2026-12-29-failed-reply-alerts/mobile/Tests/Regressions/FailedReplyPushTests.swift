import Foundation
import Testing
import UserNotifications
@testable import HermesHQNative

/// A reply that couldn't finish alerts a phone that isn't connected, once the push add-on offers it.
@Suite(.serialized) @MainActor struct FailedReplyPushTests {
    private let owner = "fixture-failed-owner", stored = "20261003_101500_ab12cd"
    private let key = Data(repeating: 9, count: 32)

    /// What the app asks an add-on that lists `offered`, with these switches in Settings › Notifications.
    private func registered(offered: [String], switches: [String: Bool] = [:]) async -> (asked: [String: Bool], push: PushRegistrar) {
        let defaults = UserDefaults(suiteName: "hq.tests.failed-reply." + UUID().uuidString)!
        defaults.set(["enabled": true, "kinds": switches], forKey: NotificationPrefs.key)
        let push = PushRegistrar(defaults: defaults)
        push.availableOverride = true
        push.isAuthorized = { true }
        push.received(token: Data([1]))
        var asked: [String: Bool] = [:]
        push.reconcileOwners([owner: { path, method, body in
            if method == "GET" { return (200, ["ok": true, "seal": true, "kinds": offered]) }
            if method == "PUT", path.contains("/devices/") { asked = body?["kinds"] as? [String: Bool] ?? [:] }
            return (200, ["ok": true])
        }])
        await push.register()
        return (asked, push)
    }

    private func makeHub() -> NotificationHub {
        let hub = NotificationHub()
        hub.accountIdForOwner = { [owner] in $0 == owner ? "fixture-failed-account" : nil }
        hub.remoteDelivers = { _, _ in true }
        hub.botMutes = { [:] }
        return hub
    }

    private var entry: NotificationHub.Entry {
        .init(who: NotificationWho(), stored: stored, profile: "otto", badge: stored, accountId: "fixture-failed-account", owner: owner)
    }

    private func pushed(to hub: NotificationHub, kind: String = "turnError", profile: String = "otto") -> UNNotificationPresentationOptions {
        let remote: [String: Any] = ["kind": kind, "account": owner, "profile": profile, "session": stored]
        let content = UNMutableNotificationContent()
        content.body = "Couldn’t finish this reply"
        content.userInfo = ["dispatch": remote, PushSeal.openedProofKey: PushSeal.proof(dispatch: remote, key: key)]
        return hub.presentation(content: content, isPush: true, ownedKeys: [.init(owner: owner, key: key)])
    }

    @Test func theAppAsksForFailedRepliesOnlyWhenOffered() async {
        defer { PushSealKeys.remove(owner) }
        let old = await registered(offered: ["turnDone", "approval", "input"])
        #expect(old.asked["turnError"] == nil, "an add-on that doesn't list it isn't asked")
        #expect(!old.push.delivers("turnError", owner: owner), "the app keeps telling it itself")
        let new = await registered(offered: ["turnDone", "approval", "input", "turnError"])
        #expect(new.asked["turnError"] == true && new.push.delivers("turnError", owner: owner))
    }

    @Test func theTurnFailedSwitchDecides() async {
        defer { PushSealKeys.remove(owner) }
        let off = await registered(offered: ["turnDone", "turnError"], switches: ["turnError": false])
        #expect(off.asked["turnError"] == false && off.asked["turnDone"] == true)
        #expect(!off.push.delivers("turnError", owner: owner))
    }

    @Test func aFailureIsToldOnceWithTheAppInFront() {
        for secondary in [false, true] {
            let hub = makeHub()
            hub.foreground = { true }
            var told: [String] = []
            hub.socketAlert = { kind, _, _, _ in told.append(kind) }
            #expect(!pushed(to: hub).isEmpty, "a failure only the add-on told shows")
            if secondary {
                hub.observeSecondaryTurnEnd(accountId: "fixture-failed-account", runtime: "runtime", seq: 1, failed: true,
                                            text: "Usage limit reached", entry: entry)
            } else {
                hub.observeTurnEnd(runtime: "runtime", seq: 1, failed: true, text: "Usage limit reached", entry: entry)
            }
            #expect(told == ["turnError"], "told from the socket, with its reason")
            #expect(pushed(to: hub).isEmpty, "the add-on's alert about the same failure adds nothing")
            #expect(!pushed(to: hub, profile: "ivy").isEmpty, "another bot's failure shows")
            #expect(!pushed(to: hub, kind: "turnDone").isEmpty, "the reply that follows shows")
        }
    }

    @Test func awayTheAddOnTellsIt() {
        let hub = makeHub()
        hub.foreground = { false }
        var told = 0
        hub.socketAlert = { _, _, _, _ in told += 1 }
        hub.observeTurnEnd(runtime: "runtime", seq: 1, failed: true, text: "Usage limit reached", entry: entry)
        #expect(told == 0)
        #expect(!pushed(to: hub).isEmpty)
    }

    @Test func aFailureReadElsewhereLeavesLikeAReply() {
        #expect(ReplyAlert.isReply(["dispatch": ["kind": "turnError"]]))
        #expect(!ReplyAlert.isReply(["dispatch": ["kind": "approval"]]))
        #expect(!ReplyAlert.isReply(["dispatch": ["kind": "turnError", "request": "pending"]]))
    }
}
