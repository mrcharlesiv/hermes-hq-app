import Testing
import UIKit
import UserNotifications
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct SameProfileReviewTests {
    private func gateway(_ label: String, store: AccountStore) throws -> FakeGatewayClient {
        let host = "\(UUID().uuidString.lowercased()).example.com"
        let saved = StoredAccount(url: "https://\(host)", username: "demo",
                                  cookies: [SavedCookie(name: "session", value: "fixture", domain: host, secure: true)], label: label)
        try store.save(saved)
        let client = FakeGatewayClient(account: try #require(saved.gatewayAccount))
        client.onRest { path, _ in
            if path.contains("messages") {
                return Data(#"{"session_id":"same-id","messages":[{"role":"assistant","content":"A demo reply","id":1}],"total":1}"#.utf8)
            }
            return Data(#"{"sessions":[]}"#.utf8)
        }
        client.onCall { method, _ in
            switch method {
            case "profiles.list": return ["profiles": [["name": "default", "display_name": .string(label),
                                                          "canonical_session": ["id": "same-id"]]]]
            case "session.list", "session.active_list": return ["sessions": []]
            case "session.resume", "session.activate":
                return ["session_id": "same-id", "stored_session_id": "same-id", "profile": "default",
                        "messages": [["role": "assistant", "content": "A demo reply", "row_id": 1]], "info": [:]]
            default: return [:]
            }
        }
        return client
    }

    @Test func retainedHostRefusesAfterRealPromotionAndKeepsDraftAndQueue() async throws {
        let vault = AccountVault(service: "hq.tests.thread-owner.\(UUID())", signedOutKey: UUID().uuidString)
        defer { vault.removeAll() }
        let store = AccountStore(vault: vault)
        let a = try gateway("gateway A", store: store), b = try gateway("gateway B", store: store)
        _ = try store.select(a.account)
        let signIn = SignInService(store: store)
        signIn.debugClientFactory = { $0.id == a.account.id ? a : b }
        let model = AppModel(signIn: signIn)
        model.activate(a.account)
        defer { model.signOut(); model.gatewayPool.tearDownAll() }
        try #require(await waitUntil { model.botStore?.bot(named: "default") != nil })
        let botA = try #require(model.botStore?.bot(named: "default"))
        let chat = try #require(model.chat(for: botA) as? LiveChatSession)
        let screen = try #require(model.makeChatScreen(chat) as? ChatViewController)
        screen.loadViewIfNeeded()
        let host = try #require(screen.threadsHost)
        chat.start()
        try #require(await waitUntil { !chat.messages.isEmpty })
        defer { chat.stopObserving(); chat.stopListening() }
        #expect(model.threadStore.owns(chat))
        let anchor = try #require(chat.messages.last)
        let queued = QueuedMessage(id: "demo-queued", text: "Keep the queued draft")
        chat.queuedMessages = [queued]
        model.activatePromoted(b.account, transfer: nil)
        try #require(await waitUntil { model.botStore?.bot(named: "default") != nil })
        #expect(model.client === b)
        #expect(!model.threadStore.owns(chat))
        let sessions = try #require(model.sessionStore)
        sessions.listStartedChat(id: "demo-thread", profile: "default", firstMessage: "A gateway B thread")
        sessions.recordBotThread(BotThreadLink(storedId: "demo-thread", profile: "default", parentId: "same-id",
                                               startedAt: Date().timeIntervalSince1970, anchorRow: nil))
        let replaced = LiveChatSession(client: FakeGatewayClient(account: b.account), account: b.account, profile: "default",
                                       storedSessionId: "same-id", title: "Demo", head: nil, cache: makeTempCache(), resolveSessionId: nil)
        #expect(!model.threadStore.owns(replaced), "the account alone cannot validate a host with a replaced client")
        #expect(host.threads().isEmpty)
        #expect(host.start(text: "Keep the draft", under: anchor) == nil)
        screen.beginThreadReply(anchor.id)
        screen.composer.text = "Keep the draft"
        screen.debugSendComposer()
        #expect(screen.composer.text == "Keep the draft")
        #expect(!(await chat.moveQueuedToThread(queued.id) { await host.startQueued($0, under: anchor) }))
        #expect(chat.queuedMessages.contains { $0.id == queued.id })
        let botB = try #require(model.botStore?.bot(named: "default"))
        #expect(model.threadStore.start(text: "No seed crosses gateways", in: chat, bot: botB, anchor: anchor) == nil)
        #expect(!model.threadStore.takeBusySend("No send crosses gateways", from: chat, bot: botB, leavingOut: "demo"))
        #expect(!b.restLog.contains { $0.path.contains("demo-thread") })
        #expect(b.calls("session.create").isEmpty)
        #expect(b.calls("prompt.submit").isEmpty)
        #expect(b.calls("session.resume").isEmpty)
        // The current gateway really does have a readable thread; the retained host did not merely see an empty list.
        #expect(model.threadStore.threads(profile: "default", parentIds: ["same-id"]).count == 1)
        #expect(await waitUntil { b.restLog.contains { $0.path.contains("demo-thread") } })
    }

    @Test func ambiguousLegacyChoicesAreDroppedBeforeBReadsFirst() {
        let suite = "hq.tests.migration.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("default", forKey: NewChatLast.botKey)
        defaults.set(["default": "/work/old"], forKey: NewChatLast.projectsKey)
        defaults.set(["default": ["/work/old"]], forKey: NewChatLast.recentsKey)
        NewChatLast.note(bot: "default", project: "/work/scoped", account: "A", defaults: defaults)
        NewChatLast.migrate(savedAccountIds: ["A", "B"], defaults: defaults)
        for account in ["B", "A"] {
            #expect(NewChatLast.bot(account: account, defaults: defaults) == (account == "A" ? "default" : nil))
            #expect(NewChatLast.project(for: "default", account: account, defaults: defaults) == (account == "A" ? "/work/scoped" : nil))
            #expect(NewChatLast.recents(for: "default", account: account, defaults: defaults) == (account == "A" ? ["/work/scoped"] : []))
        }
        #expect(defaults.string(forKey: NewChatLast.botKey) == nil)
        #expect((defaults.dictionary(forKey: NewChatLast.projectsKey) as? [String: String])?["default"] == nil)
        #expect((defaults.dictionary(forKey: NewChatLast.recentsKey) as? [String: [String]])?["default"] == nil)
        // A later launch with only B saved cannot claim the discarded values.
        NewChatLast.migrate(savedAccountIds: ["B"], defaults: defaults)
        #expect(NewChatLast.bot(account: "B", defaults: defaults) == nil)
    }

    @Test func emptyMigrationAndLookupsDoNotCreateDictionaries() {
        let suite = "hq.tests.migration-empty.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        NewChatLast.migrate(savedAccountIds: ["A"], defaults: defaults)
        _ = NewChatLast.bot(account: "A", defaults: defaults)
        _ = NewChatLast.project(for: "default", account: "A", defaults: defaults)
        _ = NewChatLast.recents(for: "default", account: "A", defaults: defaults)
        #expect(defaults.persistentDomain(forName: suite)?.isEmpty != false)
    }

    @Test func projectMutePresentationUsesTheAlertsGatewayInBothDirections() {
        let center = ProjectMuteCenter(storage: .init(load: { nil }, save: { _ in }))
        let ownerA = PushPolicy.owner(url: "https://gateway-a.example.com", username: "demo")
        let ownerB = PushPolicy.owner(url: "https://gateway-b.example.com", username: "demo")
        center.account = { ownerA }
        center.update(["same-id": .mute])
        let content = UNMutableNotificationContent()
        content.userInfo = NotificationText.localInfo(session: "runtime", stored: "same-id", request: "", kind: "message.complete",
                                                      profile: "default", accountId: "B", muteOwner: ownerB)
        let hub = NotificationHub()
        #expect(!hub.present(content, isRemote: false, projectMutes: center).isEmpty,
                "A's mute must not suppress B's reply with the same stored id")
        center.account = { ownerB }
        center.update(["same-id": .mute])
        center.account = { ownerA }
        #expect(hub.present(content, isRemote: false, projectMutes: center).isEmpty,
                "B's own project mute is honoured while A has focus")
    }
}
