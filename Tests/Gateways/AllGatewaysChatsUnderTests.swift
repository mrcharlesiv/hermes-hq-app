import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct AllGatewaysChatsUnderTests {
    private func account(_ id: String) -> GatewayAccount {
        GatewayAccount(id: id, baseURL: URL(string: "https://\(id).example.com")!, kind: .password, username: "demo", label: id)
    }

    private func source(_ id: String) -> GatewayRosterBuilder.Source {
        .init(accountId: id, title: id, hostAndPort: "\(id).example.com", kind: .standard, tone: .online,
              statusLabel: nil, isPrimary: false, isHydrating: false,
              bots: [Bot(id: "default", name: "Bot A", isWorking: false, unread: false, pinned: true, hidden: false),
                     Bot(id: "other", name: "Bot B", isWorking: false, unread: false, pinned: false, hidden: false)], rooms: [])
    }

    private func rows(_ gateway: String) -> [SessionSummary] {
        ["default", "other"].map { profile in
            var row = SessionSummary(id: "same-id", profile: profile, title: gateway + " " + profile, preview: nil,
                                     lastActive: Date(timeIntervalSince1970: 100), source: "desktop", unread: false, isRunning: false)
            row.pinned = true
            return row
        }
    }

    @Test func bothGatewaysKeepTheirOwnChatsAcrossFocusChangesWithoutKeyCollisions() throws {
        let roster = GatewayRosterBuilder.build(sources: [source("gateway-a"), source("gateway-b")], savedOrder: ["gateway-a", "gateway-b"])
        let lists = ["gateway-a": rows("gateway-a"), "gateway-b": rows("gateway-b")]
        let bots = roster.pinnedBots + roster.gateways.flatMap(\.bots)
        var previous: [BotChatsUnder.Entry]?
        for focus in ["gateway-a", "gateway-b", "gateway-a"] {
            let entries = bots.flatMap { item in
                BotChatsUnder.entries(for: item, primaryId: focus, opensMore: true) { wire in
                    let key = ScopedBotKey(wireKey: wire)!
                    return BotChatsUnder.pick(lists[key.accountId] ?? [], bot: key.profile, choice: .standard)
                }
            }
            if let previous { #expect(entries == previous) }
            previous = entries
            let keys = entries.compactMap { entry -> String? in
                guard case .chat(let owner, let row) = entry else { return nil }
                let scope = ScopedBotKey(wireKey: owner)!
                #expect(row.session.title == scope.accountId + " " + scope.profile)
                return owner + "\u{1F}" + row.session.id
            }
            #expect(keys.count == 4)
            #expect(Set(keys).count == 4)
        }
    }

    @Test func duplicateProfilesReadTheirGatewayScopedChoice() {
        let saved = UserDefaults.standard.object(forKey: BotChatsPrefs.botsKey)
        defer { UserDefaults.standard.set(saved, forKey: BotChatsPrefs.botsKey) }
        BotChatsPrefs.setOwn(.init(mode: .off, count: 2), for: "default", account: "gateway-a")
        BotChatsPrefs.setOwn(.init(mode: .pinned, count: 2), for: "default", account: "gateway-b")
        #expect(BotsView.chatsChoice(for: "default", account: "gateway-a").mode == .off)
        #expect(BotsView.chatsChoice(for: "default", account: "gateway-b").mode == .pinned)
        #expect(BotChatsPrefs.entryKey("default", account: "gateway-a") != BotChatsPrefs.entryKey("default", account: "gateway-b"))
    }

    @Test func offlineGatewayCanKeepCachedChatsAndColdGatewayHasNone() async throws {
        let directory = BotsTest.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = account("gateway-a")
        let context = SecondaryGatewayContext(account: a, cacheDirectory: directory, readOnlyGateway: true,
                                               hasSession: true, isSleepingCloud: false, isParkedAuth: false,
                                               onUpdate: {}, onAuthParked: { _ in })
        defer { context.tearDown(shutdownClient: true) }
        #expect(context.sessionStore == nil)
        let client = BotsFakeGatewayClient(account: a)
        client.onREST { _, path, _, _ in
            guard path.hasSuffix("/sidebar") else { throw HTTPError(status: 404, body: nil) }
            return try JSONValue.object(["recents": ["sessions": [["id": "chat-a", "profile": "default", "title": "Gateway A plan", "source": "desktop", "last_active": 100, "message_count": 4, "pinned": true]]],
                                         "cron": ["sessions": []], "messaging": ["sessions": []]]).encoded()
        }
        context.attachLive(client: client, active: true, occluded: false, powerSaving: false, listVisible: true)
        #expect(await BotsTest.waitUntil { context.sessionStore?.sessions.count == 1 })
        let store = try #require(context.sessionStore)
        let reads = client.restCalls.count
        for _ in 0..<20 { _ = store.sessionsOutsideKeptProjects() }
        #expect(client.restCalls.count == reads, "redraws do not fetch")
        let transfer = try #require(context.detachForPromotion())
        #expect(transfer.sessionStore === store)
        context.adoptDemoted(transfer, active: true, occluded: false, powerSaving: false, listVisible: true)
        #expect(context.sessionStore === store, "focus hops keep the settled list, not a fresh empty store")
        context.stopLive(shutdownClient: true)
        #expect(context.sessionStore?.sessions.map(\.id) == ["chat-a"])
    }

    @Test func scopedOpenRefusesTheWrongGatewayAndOpensAfterFocusLands() throws {
        let rig = try PaneRouterTests.rig()
        defer { rig.close() }
        let services = try #require(rig.tabs.services as? FakeAppServices)
        let session = rows("gateway-a")[0]
        let owner = ScopedBotKey(accountId: "gateway-a", profile: "default").wireKey
        services.account = account("gateway-b")
        let before = rig.split.detail.viewControllers.first
        rig.tabs.botsViewController.openChatUnder(session, owner: owner)
        #expect(rig.split.detail.viewControllers.first === before, "never open the same id on the focused, wrong gateway")
        services.account = account("gateway-a")
        rig.tabs.botsViewController.openChatUnder(session, owner: owner)
        #expect(rig.split.detail.viewControllers.first !== before)
        #expect(AppModel.focusLanded(on: "gateway-a", current: services.account?.id))
    }
}
