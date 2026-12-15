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
        // A sheet is no page to push: the row carries an explicit action (`MoreRow.action`, set in `MorePages.row`),
        // and its page factory makes nothing, so no route that asks a row for its page can open a second sheet.
        factories[CommandCenterNames.limitsPageID] = { _ in nil }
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

    /// More reads only the bot's cached plan, never opening a sheet or making a request for a subtitle.
    static func subtitle(context: MorePages.Context, direction: UsageBarDirection = .chosen, now: Date = Date()) -> String? {
        guard !context.account.isOpenClaw else { return nil }
        let key = ModelCatalogCache.Key(account: context.account.id, profile: glanceProfile(context: context), scope: "global")
        guard let options = ModelCatalogCache.shared.cached(key) else { return nil }
        return UsageGlances.tightest(options, provider: options.provider,
                                     settled: !UsageLimitsModel.worthAskingAgain(options), now: now)?
            .line(now: now, direction: direction)
    }

    /// What opens the sheet (tests count the sheets a route opens by replacing it; nothing else does).
    static var opener: (MorePages.Context, UIViewController?, UIView?) -> Void = { context, presenter, anchor in
        open(context: context, from: presenter, anchor: anchor)
    }

    /// The one way to Usage & Limits from a route that has no row to ask: More's row, Open Quickly, a page tile, a
    /// Routine's Open Page step. Exactly one sheet.
    static func route(context: MorePages.Context, from presenter: UIViewController? = nil, anchor: UIView? = nil) {
        opener(context, presenter, anchor)
    }

    /// Opens the sheet (asking which bot first when there is no way to tell). Nothing on a gateway with no plan usage.
    /// `anchor`: the row that was tapped; where there is room for a popover (iPad, Mac) the bot picker points at it.
    static func open(context: MorePages.Context, from presenter: UIViewController? = nil, anchor: UIView? = nil) {
        guard !context.account.isOpenClaw,
              let host = FailureAlert.topmost(presenter ?? MainTabController.current) else { return }
        switch target(context: context) {
        case .bot(let profile)?: present(profile: profile, context: context, from: host)
        case .pick?: pick(context: context, from: host, anchor: anchor)
        case nil: present(profile: "default", context: context, from: host)
        }
    }

    /// The Limits tile's tap: the sheet for the bot whose allowance the tile shows (no picker: the tile already chose).
    static func openForTile(context: MorePages.Context) {
        guard !context.account.isOpenClaw, let host = FailureAlert.topmost(MainTabController.current) else { return }
        present(profile: glanceProfile(context: context), context: context, from: host)
    }

    private static func pick(context: MorePages.Context, from host: UIViewController, anchor: UIView?) {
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
        if let popover = sheet.popoverPresentationController {
            if let anchor {
                // On an iPad or the Mac the picker is a popover: it points at the row that was tapped.
                popover.sourceView = anchor
                popover.sourceRect = anchor.bounds
            } else {
                popover.sourceView = host.view
                popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
                popover.permittedArrowDirections = []
            }
        }
        host.present(sheet, animated: true)
    }

    private static func present(profile: String, context: MorePages.Context, from host: UIViewController) {
        host.present(makeSheet(profile: profile, context: context), animated: true)
    }

    /// The sheet for `profile`, with a bot menu in its bar when there is more than one bot: a pick replaces the sheet's
    /// page for that bot (the sheet stays up).
    static func makeSheet(profile: String, context: MorePages.Context) -> UINavigationController {
        // A chat that is never opened: it only carries the account, the bot and the connection the catalog is read
        // through (the chat's ⋯ menu reads the same `model.options`).
        let chat = LiveChatSession(client: context.client, account: context.account, profile: profile, storedSessionId: nil,
                                   title: context.botName(profile), head: nil, cache: .shared, resolveSessionId: nil)
        // Only the profile's own catalog (the `global` one): a chat's catalog names that chat's model and provider,
        // and pinning them here would show another provider as this bot's. With none cached the sheet's read decides.
        if let cached = ModelCatalogCache.shared.cached(ModelCatalogCache.Key(account: context.account.id, profile: profile, scope: "global")) {
            chat.modelState = ChatModelState(model: cached.model, provider: cached.provider)
        }
        // The chat is not started, so nothing tells it the gateway is up: it follows the client's own state, as a
        // chat does once it listens (the sheet says Offline from `chat.connection`).
        chat.connection = context.services.connection
        let mirror = ConnectionMirror(chat: chat, client: context.client)
        let menu = ModelMenuContext(chat: chat, prefs: ModelPrefs(accountId: context.account.id))
        weak var navigation: UINavigationController?
        let sheet = UsageLimitsSheet.make(context: menu, chat: chat, standalone: true, keeping: [mirror],
                                          bot: context.botName(profile),
                                          bots: context.botChoices.map { (id: $0.id, name: $0.name) }) { next in
            guard let navigation else { return }
            let other = makeSheet(profile: next, context: context)
            let pages = other.viewControllers
            other.setViewControllers([], animated: false)   // a page has one navigation controller
            navigation.setViewControllers(pages, animated: false)
        }
        navigation = sheet
        return sheet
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
