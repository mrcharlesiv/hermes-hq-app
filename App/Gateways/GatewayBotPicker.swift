// Bot pickers use owner-qualified choices, not a profile name from the focused gateway.
import UIKit

@MainActor enum GatewayBotPicker {
    static var app: AppModel? { MainTabController.current?.services as? AppModel }

    static func choices(in app: AppModel) -> [ScopedBotItem] {
        guard app.isAllGatewaysActive else { return [] }
        let signedInRows = app.signedInHermesGateways
        let signedIn = Set(signedInRows.map(\.id))
        let titles = Dictionary(signedInRows.map { row in
            let twin = signedInRows.contains { $0.id != row.id && $0.title == row.title }
            return (row.id, twin ? "\(row.title) (\(row.hostAndPort))" : row.title)
        }, uniquingKeysWith: { first, _ in first })
        let roster = app.unifiedRoster()
        var seen = Set<ScopedBotKey>()
        return (roster.pinnedBots + roster.gateways.flatMap(\.bots)).filter {
            signedIn.contains($0.accountId) && !$0.bot.hidden && seen.insert($0.key).inserted
        }.map { item in
            var item = item
            item.gatewayTitle = titles[item.accountId] ?? item.gatewayTitle
            return item
        }
    }

    static func actions(_ choices: [ScopedBotItem], account: String?, profile: String?,
                        pick: @escaping (ScopedBotItem) -> Void) -> [UIAction] {
        choices.map { choice in
            let action = UIAction(title: choice.bot.name,
                                  state: account == choice.accountId && profile == choice.bot.id ? .on : .off) { _ in pick(choice) }
            action.subtitle = choice.gatewayTitle
            action.accessibilityIdentifier = "bot-picker-\(choice.wireKey)"
            return action
        }
    }

    /// Resolve again at the moment of selection; a stale menu cannot target a signed-out owner.
    static func focus(_ choice: ScopedBotItem, in app: AppModel, from host: UIViewController?,
                      selected: @escaping () -> Void) {
        guard choices(in: app).contains(where: { $0.key == choice.key }) else { return }
        app.focusGatewayForUnifiedOpen(accountId: choice.accountId, from: host) { [weak app] in
            guard let app, app.account?.id == choice.accountId,
                  choices(in: app).contains(where: { $0.key == choice.key }) else { return }
            selected()
        }
    }
}
