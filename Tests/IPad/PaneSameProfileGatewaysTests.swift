import Testing
import UIKit
@testable import HermesHQNative

/// [#1263] All Gateways: two saved gateways can each have a bot with the same profile name (`default`). The right pane
/// must tell their chats apart; it used to match them by profile alone and kept the first gateway's chat on show.
@Suite("Panes: same profile on two gateways", .serialized) @MainActor struct PaneSameProfileGatewaysTests {
    private static let accountA = GatewayAccount(id: "http://127.0.0.1:9711|a", baseURL: URL(string: "http://127.0.0.1:9711")!,
                                                 kind: .password, username: "a", label: "gateway-a")
    private static let accountB = GatewayAccount(id: "http://127.0.0.1:9712|b", baseURL: URL(string: "http://127.0.0.1:9712")!,
                                                 kind: .password, username: "b", label: "gateway-b")

    /// A bot's own chat (`default`) or one stored chat of it, on `account`.
    private static func live(_ account: GatewayAccount, profile: String = "default", stored: String? = nil,
                             botChat: Bool = true) -> LiveChatSession {
        let client = FakeGatewayClient()
        let session = LiveChatSession(client: client, account: account, profile: profile, storedSessionId: stored,
                                      title: account.label, head: nil, cache: makeTempCache(), resolveSessionId: nil,
                                      frameMode: .manual)
        session.menus.isBotChat = botChat
        return session
    }

    @Test func theSameProfileOnTwoGatewaysIsNotTheSameChat() {
        let a = ChatViewController(session: Self.live(Self.accountA))
        let b = ChatViewController(session: Self.live(Self.accountB))
        let aAgain = ChatViewController(session: Self.live(Self.accountA))
        #expect(!a.isSameChat(as: b))
        #expect(a.isSameChat(as: aAgain))
        let storedA = ChatViewController(session: Self.live(Self.accountA, stored: "s1", botChat: false))
        let storedB = ChatViewController(session: Self.live(Self.accountB, stored: "s1", botChat: false))
        #expect(!storedA.isSameChat(as: storedB))
        #expect(a.paneMemoryKey != b.paneMemoryKey)
        #expect(storedA.paneMemoryKey != storedB.paneMemoryKey)
    }

    @Test func showingGatewayBsDefaultBotReplacesGatewayAsChat() throws {
        let rig = try PaneRouterTests.rig()
        defer { rig.close() }
        let a = ChatViewController(session: Self.live(Self.accountA))
        a.loadViewIfNeeded()
        rig.split.show([a], from: rig.bots, animated: false)
        let b = ChatViewController(session: Self.live(Self.accountB))
        b.loadViewIfNeeded()
        rig.split.show([b], from: rig.bots, animated: false)
        #expect(rig.split.detail.viewControllers.first === b)
    }

    /// The list's pick (`BotsViewController.open`) after the other gateway took focus: the row asks for `default`
    /// again, and the pane's mark (profile name only) used to answer "already on show".
    @Test func openingTheOtherGatewaysDefaultBotBuildsItsChat() throws {
        let rig = try PaneRouterTests.rig()
        defer { rig.close() }
        let services = try #require(rig.tabs.services as? FakeAppServices)
        let botId = try #require(services.bots.first?.id)
        services.account = Self.accountA
        let first = ChatViewController(session: Self.live(Self.accountA, profile: botId))
        first.loadViewIfNeeded()
        rig.tabs.botsViewController.openDetail(first, animated: false)
        #expect(rig.split.detail.viewControllers.first === first)

        // Gateway B takes focus (the list's focus step), then its bot with the same profile name is picked.
        services.account = Self.accountB
        rig.tabs.botsViewController.open(botId)
        let shown = rig.split.detail.viewControllers.first
        #expect(shown !== first)
        #expect(rig.tabs.chatOnShow !== first)
    }

    /// Deleting gateway B's `default` bot (or archiving its chat) must not close the pane that shows gateway A's.
    @Test func leavingGatewayBsChatKeepsGatewayAsOnShow() throws {
        let rig = try PaneRouterTests.rig()
        defer { rig.close() }
        let a = ChatViewController(session: Self.live(Self.accountA))
        a.loadViewIfNeeded()
        rig.split.show([a], from: rig.bots, animated: false)
        rig.tabs.leaveDetailChat(profile: "default", sessionId: nil, account: Self.accountB.id)
        #expect(rig.split.detail.viewControllers.first === a, "another gateway's bot of the same name was removed")
        rig.tabs.leaveDetailChat(profile: "default", sessionId: nil, account: Self.accountA.id)
        #expect(rig.split.detail.viewControllers.first !== a)
    }
}
