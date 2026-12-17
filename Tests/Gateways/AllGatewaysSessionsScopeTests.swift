import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct AllGatewaysSessionsScopeTests {
    private final class Accounts: GatewayAccounts {
        var accounts: [GatewayAccountRow] = []
        var otherNews = 0
        var switchingTo: String? { nil }
        private var observers: [UUID: @MainActor () -> Void] = [:]
        func switchTo(_ id: String) async throws {}
        func rename(_ id: String, _ label: String?) throws {}
        func remove(_ id: String) async throws {}
        func checkSoon() {}
        func observe(_ change: @escaping @MainActor () -> Void) -> UUID {
            let id = UUID(); observers[id] = change; return id
        }
        func stopObserving(_ token: UUID) { observers[token] = nil }
        func changed() { Array(observers.values).forEach { $0() } }
    }

    private final class Services: AppServices, SettingsServices {
        var account: GatewayAccount?
        var bots: [Bot] = []
        var sessions: [SessionSummary] = []
        var connection: ConnectionState = .ready
        var onBotsChange: (() -> Void)?
        var onSessionsChange: (() -> Void)?
        var onConnectionChange: (() -> Void)?
        let gatewayList = Accounts()
        var gateways: any GatewayAccounts { gatewayList }
        var botEditing: (any BotEditing)? { nil }
        var capabilities: (any CapabilitiesService)? { nil }
        var botLayout: RosterLayout? { nil }
        var gatewayVersion: String? { nil }
        var rosterCount: Int { 0 }
        func refreshBots() {}
        func refreshSessions() {}
        func refreshGatewayVersion(force: Bool) {}
        func adoptSignedInAccount(_ account: GatewayAccount) {}
        func makeSignInDriver() -> SignInServiceDriver { fatalError("not used") }
        func startIntro(in chat: any ChatSessionModel, result: NewBotResult) {}
        func markRead(_ bot: Bot) {}
        func markUnread(_ bot: Bot) {}
        func signOut() {}
        func chat(for bot: Bot) -> ChatSessionModel { UnavailableChat(title: bot.name, profile: bot.id, head: nil) }
        func chat(for session: SessionSummary) -> ChatSessionModel { UnavailableChat(title: session.title, profile: session.profile, head: nil) }

        init() {
            gatewayList.accounts = ["A", "B"].map { name in
                let account = GatewayAccount(id: "gateway-\(name)", baseURL: URL(string: "https://\(name.lowercased()).example.com")!,
                                             kind: .nous, username: nil, label: "Gateway \(name)")
                return GatewayAccountRow(id: account.id, account: account, title: account.label, subtitle: "",
                                         label: account.label, hostAndPort: account.baseURL.host!, accountName: "",
                                         isCurrent: name == "A", hasSession: true, news: 0)
            }
            account = gatewayList.accounts.first?.account
            sessions = [SessionSummary(id: "session-a", profile: "default", title: "Chat on Gateway A", preview: nil,
                                       lastActive: Date(), source: nil, unread: false, isRunning: false)]
        }
    }

    private func actions(_ menu: UIMenu) -> [UIAction] {
        menu.children.flatMap { element -> [UIAction] in
            if let action = element as? UIAction { return [action] }
            return (element as? UIMenu).map(actions) ?? []
        }
    }

    @Test func selectingAllGatewaysMakesTheSessionsLimitationExplicit() throws {
        let previous = AllGatewaysMode.isOn
        defer { AllGatewaysMode.isOn = previous }
        AllGatewaysMode.isOn = false
        let services = Services()
        let list = SessionsViewController(services: services) { _ in UIViewController() }
        list.loadViewIfNeeded()
        list.reload(animated: false)
        let switcher = try #require(list.titleSwitcher)
        #expect(switcher.subtitleText == "Gateway A")
        let all = try #require(actions(switcher.menu([])).first { $0.accessibilityIdentifier == "gateway-all" })
        // The global selection is the same write as tapping All Gateways in this menu.
        AllGatewaysMode.isOn = true
        #expect(all.title == "All Gateways")
        #expect(switcher.subtitleText == "Gateway A only")
        #expect(switcher.isPageSelectorShown == false, "Sessions does not pretend to have merged data")
        #expect(list.groups.flatMap(\.sessions).map(\.id) == ["session-a"])
        let selected = try #require(actions(switcher.menu([])).first { $0.accessibilityIdentifier == "gateway-all" })
        #expect(selected.state == .on, "the app's global mode stays on")
        #expect(selected.subtitle == "Sessions shows Gateway A only")
        let button = try #require(list.navigationItem.largeSubtitleView as? UIButton)
        #expect(button.accessibilityHint == "Sessions shows one gateway at a time. This menu changes the app’s gateway mode.")
    }

    @Test func scopeNoticeFollowsFocusAndDisappearsWhenAllGatewaysIsOff() throws {
        let previous = AllGatewaysMode.isOn
        defer { AllGatewaysMode.isOn = previous }
        AllGatewaysMode.isOn = true
        let services = Services()
        let list = SessionsViewController(services: services) { _ in UIViewController() }
        list.loadViewIfNeeded()
        let switcher = try #require(list.titleSwitcher)
        #expect(switcher.subtitleText == "Gateway A only")
        services.account = services.gatewayList.accounts[1].account
        services.gatewayList.accounts[0].isCurrent = false
        services.gatewayList.accounts[1].isCurrent = true
        services.gatewayList.changed()
        #expect(switcher.subtitleText == "Gateway B only")
        let all = try #require(actions(switcher.menu([])).first { $0.accessibilityIdentifier == "gateway-all" })
        #expect(all.subtitle == "Sessions shows Gateway B only")
        AllGatewaysMode.isOn = false
        #expect(switcher.subtitleText == "Gateway B")
        #expect(list.navigationItem.largeSubtitleView?.accessibilityHint == "Shows your gateways.")
    }

    @Test func botsKeepsItsRealAllGatewaysSelector() {
        let previous = AllGatewaysMode.isOn
        defer { AllGatewaysMode.isOn = previous }
        AllGatewaysMode.isOn = true
        let services = Services()
        let page = UIViewController()
        let switcher = GatewayTitleSwitcher(host: page, services: services, settings: services, baseTitle: "Bots", kind: .sections, page: "bots")
        #expect(switcher.subtitleText == "All Gateways")
        #expect(switcher.isPageSelectorShown)
    }
}
