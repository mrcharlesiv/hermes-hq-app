import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct AllGatewaysBotPickerTests {
    private func account(_ name: String) -> GatewayAccount {
        GatewayAccount(id: "picker-\(name)", baseURL: URL(string: "https://\(name).example.com")!, kind: .nous, username: nil, label: "Gateway \(name)")
    }

    @Test func sameNamedBotsHaveDifferentOwnersAndGatewaySubtitles() {
        let bot = Bot(id: "default", name: "Assistant", role: nil, preview: nil, lastActive: nil,
                      isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil,
                      hidden: false, canonicalSessionId: nil, head: nil)
        let choices = ["A", "B"].map { ScopedBotItem(accountId: "gateway-\($0)", gatewayTitle: "Gateway \($0)", bot: bot, disambiguate: true) }
        var picked: ScopedBotKey?
        let actions = GatewayBotPicker.actions(choices, account: "gateway-A", profile: "default") { picked = $0.key }
        #expect(actions.map(\.title) == ["Assistant", "Assistant"])
        #expect(actions.map(\.subtitle) == ["Gateway A", "Gateway B"])
        #expect(actions.map(\.state) == [.on, .off])
        #expect(actions[0].accessibilityIdentifier != actions[1].accessibilityIdentifier)
        let button = UIButton()
        button.addAction(actions[1], for: .primaryActionTriggered)
        button.sendActions(for: .primaryActionTriggered)
        #expect(picked == choices[1].key)
    }

    @Test func pageScopesAreQualifiedByOwnerAndNotifyTheNewPageNotTheOldOne() throws {
        let a = account("a"), b = account("b")
        let prefix = "test.scope.\(UUID().uuidString)."
        let keyA = prefix + a.id, keyB = prefix + b.id
        defer { UserDefaults.standard.removeObject(forKey: keyA); UserDefaults.standard.removeObject(forKey: keyB) }
        let oldPage = PagesScope(account: a, key: keyA)
        let newPage = PagesScope(account: b, key: keyB)
        var oldChanges = 0, newChanges = 0
        oldPage.observe { _ in oldChanges += 1 }
        newPage.observe { _ in newChanges += 1 }
        try #require(oldPage.forAccount(b)).set("default")
        #expect(newPage.value == "default")
        #expect(oldPage.value == PagesScope.all)
        #expect(oldChanges == 0)
        #expect(newChanges == 1)
    }

    @Test func sessionsMenuIncludesSecondaryBotsAndFiltersWithoutChangingFocus() async throws {
        let wasOn = AllGatewaysMode.isOn
        defer { AllGatewaysMode.isOn = wasOn }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = try #require(scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first)
        let oldRoot = window.rootViewController
        let tabs = AllGatewaysDemo.install(in: window, openInitialChat: false)
        defer { window.rootViewController = oldRoot }
        let app = try #require(tabs.services as? AppModel)
        let initialOwner = try #require(app.account?.id)
        for _ in 0..<120 {
            let loaded = GatewayBotPicker.choices(in: app)
            if loaded.contains(where: { $0.bot.id == "juno" }),
               loaded.contains(where: { $0.accountId == initialOwner && $0.bot.id == "default" }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let choices = GatewayBotPicker.choices(in: app)
        let secondary = try #require(choices.first { $0.bot.id == "juno" })
        try #require(choices.contains { $0.accountId == initialOwner && $0.bot.id == "default" }, "both fixture rosters must finish loading")
        #expect(secondary.accountId != initialOwner)
        let sessions = tabs.sessionsViewController
        sessions.loadViewIfNeeded()
        let menu = try #require(sessions.allGatewaysBotMenu())
        let rows = menu.compactMap { $0 as? UIMenu }.flatMap(\.children).compactMap { $0 as? UIAction }
        #expect(rows.contains { $0.title == "Juno" && $0.subtitle == "Home Server" })
        #expect(rows.contains { $0.title == "Hermes" && $0.subtitle == "Mac Studio" })
        let action = try #require(rows.first { $0.accessibilityIdentifier == "bot-picker-\(secondary.wireKey)" })
        let button = UIButton()
        button.addAction(action, for: .primaryActionTriggered)
        button.sendActions(for: .primaryActionTriggered)
        #expect(app.account?.id == initialOwner)
        #expect(sessions.mergedBot == secondary.key)
        #expect(app.sessionStore?.botFilter == nil)
        #expect(sessions.titleSwitcher?.subtitleText == "All Hermes Gateways")
        #expect(app.isAllGatewaysActive)
    }
}
