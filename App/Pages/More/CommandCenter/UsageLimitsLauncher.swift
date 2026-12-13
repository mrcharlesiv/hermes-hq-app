// [usage-limits] #1243: Usage & Limits from More › Insights & Status and from Favorites' Limits tile, not only from
// inside a chat. It is the chat ⋯ menu's own sheet (`UsageLimitsSheet`), opened for a bot: the one of the most recently
// opened chat, or, with several bots and no chat to go by, the one you pick first. The sheet has no chat of its own
// then: it reads the plan allowances (they belong to the bot's provider logins), not "this chat"'s tokens, and has no
// Full Usage Report (that asks a running chat).
// Not the analytics page, which is Token Usage (row id `usage`). Gateways with no plan usage (OpenClaw) have neither
// the row nor the tile, as the ⋯ menu hides its row.

import UIKit

extension MorePages {
    static func installUsageLimits() {
        // The row opens a sheet over More (a sheet is no page to push), so the factory presents it and pushes nothing.
        factories[CommandCenterNames.limitsPageID] = { context in
            UsageLimitsLauncher.open(context: context)
            return nil
        }
    }
}

@MainActor
enum UsageLimitsLauncher {
    /// Who a More row or tile opens the sheet for now.
    static func target(context: MorePages.Context) -> UsageLimitsTarget? {
        UsageLimitsTarget.resolve(lastChatProfile: MoreChatFolder.current(account: context.account.id)?.profile,
                                  bots: context.botChoices.map(\.id))
    }

    /// The bot whose allowance the Limits tile shows: the target's, or the default bot when one has to be picked.
    static func glanceProfile(context: MorePages.Context) -> String {
        if case .bot(let profile)? = target(context: context) { return profile }
        return context.botChoices.first?.id ?? "default"
    }

    /// Opens the sheet (asking which bot first when there is no way to tell). Nothing on a gateway with no plan usage.
    static func open(context: MorePages.Context, from presenter: UIViewController? = nil) {
        guard !context.account.isOpenClaw,
              let host = FailureAlert.topmost(presenter ?? MainTabController.current) else { return }
        switch target(context: context) {
        case .bot(let profile)?: present(profile: profile, context: context, from: host)
        case .pick?: pick(context: context, from: host)
        case nil: present(profile: "default", context: context, from: host)
        }
    }

    /// The Limits tile's tap: the sheet for the bot whose allowance the tile shows (no picker: the tile already chose).
    static func openForTile(context: MorePages.Context) {
        guard !context.account.isOpenClaw, let host = FailureAlert.topmost(MainTabController.current) else { return }
        present(profile: glanceProfile(context: context), context: context, from: host)
    }

    private static func pick(context: MorePages.Context, from host: UIViewController) {
        let sheet = UIAlertController(title: CommandCenterNames.limits, message: "Whose plan limits?", preferredStyle: .actionSheet)
        for bot in context.botChoices {
            let action = UIAlertAction(title: bot.name, style: .default) { [weak host] _ in
                guard let host else { return }
                present(profile: bot.id, context: context, from: host)
            }
            action.accessibilityIdentifier = "usage-limits.pick.\(bot.id)"
            sheet.addAction(action)
        }
        sheet.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        sheet.popoverPresentationController?.sourceView = host.view
        sheet.popoverPresentationController?.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
        sheet.popoverPresentationController?.permittedArrowDirections = []
        host.present(sheet, animated: true)
    }

    private static func present(profile: String, context: MorePages.Context, from host: UIViewController) {
        // A chat that is never opened: it only carries the account, the bot and the connection the catalog is read
        // through (the chat's ⋯ menu reads the same `model.options`).
        let chat = LiveChatSession(client: context.client, account: context.account, profile: profile, storedSessionId: nil,
                                   title: context.botName(profile), head: nil, cache: .shared, resolveSessionId: nil)
        let cached = ModelCatalogCache.shared.cached(ModelCatalogCache.Key(account: context.account.id, profile: profile, scope: "global"))
            ?? ModelCatalogCache.shared.latest(account: context.account.id, normalizedProfile: SidebarUsage.normalizeProfile(profile))
        if let cached { chat.modelState = ChatModelState(model: cached.model, provider: cached.provider) }
        // The chat is not started, so nothing tells it the gateway is up: it follows the client's own state, as a
        // chat does once it listens (the sheet says Offline from `chat.connection`).
        chat.connection = context.services.connection
        let mirror = ConnectionMirror(chat: chat, client: context.client)
        let menu = ModelMenuContext(chat: chat, prefs: ModelPrefs(accountId: context.account.id))
        host.present(UsageLimitsSheet.make(context: menu, chat: chat, standalone: true, keeping: [mirror]), animated: true)
    }

    /// Keeps a never-started chat's `connection` current while its sheet is up (the sheet holds this).
    @MainActor private final class ConnectionMirror {
        private var task: Task<Void, Never>?

        init(chat: LiveChatSession, client: any GatewayClient) {
            let states = client.connectionStates()
            task = Task { [weak chat] in
                for await state in states {
                    guard let chat else { return }
                    chat.connection = state
                }
            }
        }

        deinit { task?.cancel() }
    }
}
