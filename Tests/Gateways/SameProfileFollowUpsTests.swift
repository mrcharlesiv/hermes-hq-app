import Testing
import UIKit
@testable import HermesHQNative

/// [#1263] Follow-ups: two saved gateways can each have a bot named `default`. What was keyed by the profile name alone
/// (the Sessions list's "on show" row, what the New Chat sheet remembers, a Mute for an alert from a second gateway)
/// must tell the two apart. Old saved data, which has no gateway in it, stays readable.
@Suite("Same profile on two gateways: follow-ups", .serialized) @MainActor struct SameProfileFollowUpsTests {
    private static let accountA = GatewayAccount(id: "http://127.0.0.1:9711|a", baseURL: URL(string: "http://127.0.0.1:9711")!,
                                                 kind: .password, username: "a", label: "gateway-a")
    private static let accountB = GatewayAccount(id: "http://127.0.0.1:9712|b", baseURL: URL(string: "http://127.0.0.1:9712")!,
                                                 kind: .password, username: "b", label: "gateway-b")

    private static func live(_ account: GatewayAccount, stored: String) -> LiveChatSession {
        let session = LiveChatSession(client: FakeGatewayClient(), account: account, profile: "default", storedSessionId: stored,
                                      title: account.label, head: nil, cache: makeTempCache(), resolveSessionId: nil,
                                      frameMode: .manual)
        session.menus.isBotChat = false
        return session
    }

    private static func defaults(_ name: String) -> UserDefaults {
        let suite = "hqn.tests.1263.\(name)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: Sessions' "already on show"

    @Test func onShowRowIsMarkedOnlyOnTheListsOwnGateway() {
        let key = SessionsViewController.onShowKey(profile: "default", storedId: "s1", chatAccount: Self.accountA.id, listAccount: Self.accountA.id)
        #expect(key == "default\u{1F}s1")
        #expect(SessionsViewController.onShowKey(profile: "default", storedId: "s1", chatAccount: Self.accountB.id, listAccount: Self.accountA.id) == nil,
                "gateway B's chat with the same profile and stored id is not a row of A's list")
        #expect(SessionsViewController.onShowKey(profile: "default", storedId: "s1", chatAccount: Self.accountA.id, listAccount: nil) == nil)
    }

    @Test func paneMarksOnlyTheFocusedGatewaysRow() throws {
        let rig = try PaneRouterTests.rig()
        defer { rig.close() }
        let services = try #require(rig.tabs.services as? FakeAppServices)
        services.account = Self.accountA
        let b = ChatViewController(session: Self.live(Self.accountB, stored: "same-id"))
        b.loadViewIfNeeded()
        rig.tabs.sessionsViewController.openDetail(b, animated: false)
        rig.tabs.paneSelectionChanged()
        #expect(rig.tabs.sessionsViewController.onShowKey == nil, "B's chat is on show, the list is A's")

        let a = ChatViewController(session: Self.live(Self.accountA, stored: "same-id"))
        a.loadViewIfNeeded()
        rig.tabs.sessionsViewController.openDetail(a, animated: false)
        rig.tabs.paneSelectionChanged()
        #expect(rig.tabs.sessionsViewController.onShowKey == "default\u{1F}same-id")

        services.account = Self.accountB   // focus moves to B while A's chat stays on the right
        rig.tabs.paneSelectionChanged()
        #expect(rig.tabs.sessionsViewController.onShowKey == nil)
    }

    // MARK: New Chat's memory

    @Test func newChatRemembersPerGateway() {
        let defaults = Self.defaults("newchat")
        let a = Self.accountA.id, b = Self.accountB.id
        NewChatLast.note(bot: "default", project: "/work/alpha", account: a, defaults: defaults)
        #expect(NewChatLast.project(for: "default", account: a, defaults: defaults) == "/work/alpha")
        #expect(NewChatLast.project(for: "default", account: b, defaults: defaults) == nil, "B's default has started nothing")
        #expect(NewChatLast.recents(for: "default", account: b, defaults: defaults).isEmpty)
        #expect(NewChatLast.bot(account: a, defaults: defaults) == "default")
        #expect(NewChatLast.bot(account: b, defaults: defaults) == nil, "the last bot was on A")

        NewChatLast.note(bot: "default", project: "/work/beta", account: b, defaults: defaults)
        NewChatLast.note(bot: "default", project: nil, account: a, defaults: defaults)
        #expect(NewChatLast.project(for: "default", account: b, defaults: defaults) == "/work/beta")
        #expect(NewChatLast.project(for: "default", account: a, defaults: defaults) == NewChatLast.none, "A's last was No Project")
        #expect(NewChatLast.recents(for: "default", account: a, defaults: defaults) == ["/work/alpha"])
        #expect(NewChatLast.recents(for: "default", account: b, defaults: defaults) == ["/work/beta"])
        #expect(NewChatLast.bot(account: a, defaults: defaults) == "default" && NewChatLast.bot(account: b, defaults: defaults) == "default")
    }

    @Test func newChatKeepsReadingWhatAnOlderBuildSaved() {
        let defaults = Self.defaults("legacy")
        defaults.set("default", forKey: NewChatLast.botKey)
        defaults.set(["default": "/work/old"], forKey: NewChatLast.projectsKey)
        defaults.set(["default": ["/work/old", "/work/older"]], forKey: NewChatLast.recentsKey)
        let a = Self.accountA.id
        NewChatLast.migrate(savedAccountIds: [a], defaults: defaults)
        // B can read first: migration still belongs to the only saved gateway, A.
        #expect(NewChatLast.bot(account: Self.accountB.id, defaults: defaults) == nil)
        #expect(NewChatLast.bot(account: a, defaults: defaults) == "default")
        #expect(NewChatLast.project(for: "default", account: a, defaults: defaults) == "/work/old")
        #expect(NewChatLast.recents(for: "default", account: a, defaults: defaults) == ["/work/old", "/work/older"])
        #expect(NewChatLast.bot(account: Self.accountB.id, defaults: defaults) == nil)
        #expect(NewChatLast.project(for: "default", account: Self.accountB.id, defaults: defaults) == nil,
                "the single saved gateway, not the first reader, owns the legacy choice")
        #expect(NewChatLast.recents(for: "default", account: Self.accountB.id, defaults: defaults).isEmpty)
        // New choices retain the migrated history only on the gateway that claimed it.
        NewChatLast.note(bot: "default", project: "/work/new", account: a, defaults: defaults)
        #expect(NewChatLast.recents(for: "default", account: a, defaults: defaults) == ["/work/new", "/work/old", "/work/older"])
        #expect(NewChatLast.project(for: "default", account: Self.accountB.id, defaults: defaults) == nil)
        #expect(NewChatLast.recents(for: "default", account: Self.accountB.id, defaults: defaults).isEmpty)
    }

    @Test func legacyNoProjectAndRecentsMigrateWithoutReplacingScopedChoices() {
        let defaults = Self.defaults("legacy-none")
        let a = Self.accountA.id, b = Self.accountB.id
        NewChatLast.note(bot: "default", project: "/work/new", account: a, defaults: defaults)
        var projects = defaults.dictionary(forKey: NewChatLast.projectsKey) as! [String: String]
        projects["default"] = NewChatLast.none
        defaults.set(projects, forKey: NewChatLast.projectsKey)
        var recents = defaults.dictionary(forKey: NewChatLast.recentsKey) as! [String: [String]]
        recents["default"] = ["/work/old"]
        defaults.set(recents, forKey: NewChatLast.recentsKey)
        NewChatLast.migrate(savedAccountIds: [a], defaults: defaults)
        #expect(NewChatLast.project(for: "default", account: a, defaults: defaults) == "/work/new")
        #expect(NewChatLast.recents(for: "default", account: a, defaults: defaults) == ["/work/new"])
        #expect(NewChatLast.project(for: "default", account: b, defaults: defaults) == nil)

        let old = Self.defaults("legacy-no-project")
        old.set(["default": NewChatLast.none], forKey: NewChatLast.projectsKey)
        old.set(["default": ["/work/old"]], forKey: NewChatLast.recentsKey)
        NewChatLast.migrate(savedAccountIds: [a], defaults: old)
        #expect(NewChatLast.project(for: "default", account: a, defaults: old) == NewChatLast.none)
        #expect(NewChatLast.recents(for: "default", account: a, defaults: old) == ["/work/old"])
        #expect(NewChatLast.recents(for: "default", account: b, defaults: old).isEmpty)
    }

    // ThreadStore is account-local, not a persisted global map. Both switch paths call reset before activation.
    @Test func threadStoreResetDropsThePreviousGatewaysSameProfileState() {
        let model = AppModel()
        let store = model.threadStore
        let a = Self.live(Self.accountA, stored: "same-id")
        let b = Self.live(Self.accountB, stored: "same-id")
        a.menus.isBotChat = true
        b.menus.isBotChat = true
        store.restoreReconciliationNote(for: a, note: "gateway A note")
        #expect(store.consumeReconciliationNote(for: a) == "gateway A note")
        store.restoreReconciliationNote(for: a, note: "gateway A note")
        store.reset() // AppModel.tearDown, used by activateSwitched and activatePromoted.
        #expect(store.consumeReconciliationNote(for: b) == nil)
        #expect(store.threads(profile: "default", parentIds: ["same-id"]).isEmpty)
        store.restoreReconciliationNote(for: b, note: "gateway B note")
        #expect(store.consumeReconciliationNote(for: b) == "gateway B note")
        store.reset()
        #expect(store.consumeReconciliationNote(for: a) == nil)
    }

    // MARK: Mute on an alert from a second gateway

    private final class Memory: @unchecked Sendable { var data: Data? }

    @Test func aSecondGatewaysAlertIsMutedByItsOwnMute() {
        let memory = Memory()
        let defaults = Self.defaults("mute")
        let center = BotMuteCenter(storage: .init(load: { memory.data }, save: { memory.data = $0 }), defaults: defaults)
        let ownerA = PushPolicy.owner(url: Self.accountA.baseURL.absoluteString, username: Self.accountA.username ?? "")
        let ownerB = PushPolicy.owner(url: Self.accountB.baseURL.absoluteString, username: Self.accountB.username ?? "")
        #expect(ownerA != Self.accountA.id && ownerB != Self.accountB.id && ownerA != ownerB)
        // Gateway B's `default` was muted while B had focus. Mute storage uses push-owner hashes, not routing IDs.
        center.account = { ownerB }
        center.set("default", .forever)
        let entry = NotificationHub.Entry(who: NotificationWho(), stored: "same-id", profile: "default", badge: "secondary",
                                          accountId: Self.accountB.id, muteOwner: ownerB)
        let info = NotificationText.localInfo(session: "runtime", stored: entry.stored, request: "", kind: "message.complete",
                                               profile: entry.profile, accountId: entry.accountId, muteOwner: entry.muteOwner)
        #expect(info["gatewayAccountId"] == Self.accountB.id)
        #expect(info["botMuteOwner"] == ownerB, "foreground presentation keeps the mute identity separate from navigation")
        #expect(BotMutes.decode(memory.data)[BotMutes.key(account: ownerB, profile: "default")] == .forever)
        // Now A has focus and B is a pooled secondary gateway.
        center.account = { ownerA }
        #expect(!center.allows(kind: "message.complete", profile: entry.profile, account: entry.muteOwner), "B's muted default stays quiet")
        #expect(!center.allows(kind: "message.complete", profile: entry.profile, account: info["botMuteOwner"]))
        #expect(center.allows(kind: "message.complete", profile: "default", account: ownerA), "A's default is not muted")
        #expect(center.allows(kind: "message.complete", profile: "default"), "no gateway named: the focused one's")
        #expect(center.allows(kind: "approval.request", profile: "default", account: ownerB), "approvals still alert")
        #expect(center.allows(kind: "turnError", profile: "default", account: ownerB), "failures still alert")

        // And the other way round: A's mute must not silence B's alert.
        center.set("default", .forever)
        center.account = { ownerB }
        center.set("default", nil)
        center.account = { ownerA }
        #expect(center.allows(kind: "message.complete", profile: "default", account: ownerB))
        #expect(!center.allows(kind: "message.complete", profile: "default"))
    }
}
