import Testing
import UIKit
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct AllGatewaysSessionsRoutingTests {
    private func window() throws -> UIWindow {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        return try #require(scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first)
    }

    @Test func realProjectionShowsThreeOwnersFiltersAndSearchesWithoutFocusing() async throws {
        let wasOn = AllGatewaysMode.isOn
        let oldFilter = GatewayPageState(page: "sessions").filter
        let window = try window(), root = window.rootViewController
        let tabs = AllGatewaysDemo.install(in: window, openInitialChat: false, mergedSessions: true)
        let app = try #require(tabs.services as? AppModel)
        defer {
            window.rootViewController = root
            app.gatewayPool.tearDownAll(); app.sessionStore?.stop(); app.client?.shutdown()
            GatewayPageState(page: "sessions").setFilter(oldFilter)
            AllGatewaysMode.isOn = wasOn
        }
        GatewayPageState(page: "sessions").setFilter(.all)
        let list = tabs.sessionsViewController
        list.loadViewIfNeeded()
        #expect(await BotsTest.waitUntil(.seconds(5)) {
            list.reload(animated: false)
            return Set(list.mergedProjectionRows.map(\.accountId)).count == 3
        })
        let all = list.mergedProjectionRows
        let focus = app.account?.id
        #expect(Set(all.map(\.gatewayTitle)) == ["Mac Studio", "Cloud", "Home Server"])
        // Both gateways own a default profile. Resolve each row's real head, not the focused twin.
        for row in all {
            let bot = try #require(app.unifiedRoster().botsByWireKey[row.owner.wireKey]?.bot)
            #expect(list.owner(of: row).name == bot.name)
            #expect(list.owner(of: row).head == bot.head) // nil is valid: HeadImage draws the profile's generated head.
        }
        #expect(list.groups.first(where: { $0.id == "pinned" })?.total == all.filter { $0.session.pinned && !$0.session.isRunning }.count)
        #expect(Set(list.paneOrder).count == all.count)
        #expect(all.filter { $0.session.id == "demo-chat-default" }.count == 2)
        #expect(list.titleSwitcher?.subtitleText == "All Hermes Gateways")
        let secondary = try #require(all.first { $0.gatewayTitle == "Cloud" && $0.session.profile == "default" })
        list.pickBot(secondary.owner.wireKey)
        #expect(list.mergedProjectionRows.map(\.accountId) == [secondary.accountId])
        #expect(app.account?.id == focus)
        list.pickAll()
        list.search("Home Server")
        #expect(!list.mergedProjectionRows.isEmpty)
        #expect(list.mergedProjectionRows.allSatisfy { $0.gatewayTitle == "Home Server" })
        #expect(app.account?.id == focus)
    }

    @Test func openingSecondaryRowFocusesItsOwnerBeforeMakingChat() async throws {
        let wasOn = AllGatewaysMode.isOn
        let window = try window(), root = window.rootViewController
        let tabs = AllGatewaysDemo.install(in: window, openInitialChat: false, mergedSessions: true)
        let app = try #require(tabs.services as? AppModel)
        defer {
            window.rootViewController = root
            app.gatewayPool.tearDownAll(); app.sessionStore?.stop(); app.client?.shutdown()
            AllGatewaysMode.isOn = wasOn
        }
        let initialOwner = app.account?.id
        #expect(await BotsTest.waitUntil(.seconds(5)) {
            app.signedInHermesGateways.filter { app.chatsUnderStore(accountId: $0.id)?.sessions.isEmpty == false }.count == 3
        })
        let secondary = try #require(app.signedInHermesGateways.first { $0.title == "Home Server" })
        let session = try #require(app.chatsUnderStore(accountId: secondary.id)?.sessions.first)
        var openedAccount: String?
        var openedSession: String?
        let list = SessionsViewController(services: app) { model in
            openedAccount = (model as? LiveChatSession)?.account.id
            openedSession = (model as? LiveChatSession)?.storedSessionId
            return UIViewController()
        }
        let navigation = UINavigationController(rootViewController: list)
        navigation.loadViewIfNeeded()
        list.loadViewIfNeeded()
        list.openMergedSession(.init(accountId: secondary.id, gatewayTitle: secondary.title, session: session))
        #expect(await BotsTest.waitUntil(.seconds(5)) { openedAccount != nil })
        #expect(initialOwner != secondary.id)
        #expect(app.account?.id == secondary.id)
        #expect(openedAccount == secondary.id)
        #expect(openedSession == session.id)
        _ = navigation
    }

    @Test func removingSecondaryAccountRemovesRowsAndInvalidatesItsBotSelection() async throws {
        let wasOn = AllGatewaysMode.isOn
        let oldFilter = GatewayPageState(page: "sessions").filter
        let window = try window(), root = window.rootViewController
        let tabs = AllGatewaysDemo.install(in: window, openInitialChat: false, mergedSessions: true)
        let app = try #require(tabs.services as? AppModel)
        defer {
            window.rootViewController = root
            app.gatewayPool.tearDownAll(); app.sessionStore?.stop(); app.client?.shutdown()
            GatewayPageState(page: "sessions").setFilter(oldFilter)
            AllGatewaysMode.isOn = wasOn
        }
        GatewayPageState(page: "sessions").setFilter(.all)
        let list = tabs.sessionsViewController
        list.loadViewIfNeeded()
        #expect(await BotsTest.waitUntil(.seconds(5)) {
            list.reload(animated: false)
            return Set(list.mergedProjectionRows.map(\.accountId)).count == 3
        })
        let removed = try #require(list.mergedProjectionRows.first { $0.gatewayTitle == "Home Server" })
        list.pickBot(removed.owner.wireKey)
        let account = try #require(app.signIn.store.accounts.first { $0.id == removed.accountId })
        try app.signIn.store.remove(account)
        app.gatewayPool.reconcile(primaryId: app.account?.id, enabled: true)
        list.reload(animated: false)
        #expect(list.mergedBot == nil)
        #expect(!list.mergedProjectionRows.contains { $0.accountId == removed.accountId })
        #expect(Set(list.mergedProjectionRows.map(\.accountId)).count == 2)
        #expect(!GatewayBotPicker.choices(in: app).contains { $0.accountId == removed.accountId })
    }
}
