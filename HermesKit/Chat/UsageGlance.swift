// [usage-limits] #1243: Usage & Limits at a glance, for the Favorites "Limits" tile: the tightest allowance of the
// bot's provider (or, when its provider reports none, of any signed-in plan), as one line, "Today 56% left · resets
// 7:26 PM". The numbers are the sheet's own (`UsageLimitsModel.blocks`); the colour comes from `SidebarUsage.level`,
// the thresholds the sheet's bars use.

import Foundation

nonisolated struct UsageGlance: Hashable, Sendable {
    /// The allowance's name as the sheet words it ("Today", "Weekly", "Session").
    var title: String
    /// 0…1 of the allowance still left.
    var left: Double
    /// When it fills again, if the gateway said.
    var resetsAt: Date?
    /// The provider's short name ("Claude"), for a tile with room to say whose allowance it is.
    var provider: String
    var level: SidebarUsage.Level

    /// "56%"
    var percent: String { UsageLimitsModel.percent(left) }

    /// "Today 56% left"
    var leftLine: String { "\(title) \(percent) left" }

    /// "resets 7:26 PM", nothing when the gateway gave no time or the time has passed.
    func resetLine(now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String? {
        guard let resetsAt, resetsAt > now else { return nil }
        return "resets " + UsageLimitsModel.clock(resetsAt, now: now, calendar: calendar, locale: locale)
    }

    /// "Today 56% left · resets 7:26 PM"
    func line(now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        [leftLine, resetLine(now: now, calendar: calendar, locale: locale)].compactMap { $0 }.joined(separator: " · ")
    }
}

nonisolated enum UsageGlances {
    /// The allowance with the least left. The bot's own provider leads (a plan it is not using says nothing about
    /// its chats); a provider with no allowance of its own falls back to the tightest of the other plans. Nil when
    /// no plan reports one. Ties keep the sheet's order. See `all` for `settled`.
    static func tightest(_ options: ModelOptions?, provider: String?, settled: Bool = true, now: Date = Date()) -> UsageGlance? {
        all(options, provider: provider, settled: settled, now: now).first
    }

    static func tightest(_ blocks: [UsageBlock]) -> UsageGlance? { all(blocks).first }

    /// Every allowance worth a line, the tightest first: the bot's provider's own, or (when it has none) the other
    /// plans'. `settled: false` is a read that may still be cold: while the bot's own provider is signed in with
    /// models yet no usage (the gateway is still asking it), nothing falls back to another plan's numbers, which would
    /// show the wrong plan until the follow-up read (`SidebarUsage.hasPendingUsage`).
    static func all(_ options: ModelOptions?, provider: String?, settled: Bool = true, now: Date = Date()) -> [UsageGlance] {
        guard let options else { return [] }
        let blocks = UsageLimitsModel.blocks(options, currentProvider: provider ?? "", now: now)
        if !settled, isPending(options, provider: provider), blocks.filter(\.current).allSatisfy({ $0.gauges.isEmpty }) { return [] }
        return all(blocks)
    }

    static func all(_ blocks: [UsageBlock]) -> [UsageGlance] {
        let own = blocks.filter(\.current)
        let pool = own.contains { !$0.gauges.isEmpty } ? own : blocks
        let pairs = pool.flatMap { block in block.gauges.map { (block: block, gauge: $0) } }
        // Stable: equal allowances keep the sheet's order.
        let sorted = pairs.enumerated().sorted { ($0.element.gauge.left, $0.offset) < ($1.element.gauge.left, $1.offset) }.map(\.element)
        return sorted.map { pick in
            UsageGlance(title: pick.gauge.title, left: pick.gauge.left, resetsAt: pick.gauge.resetsAt,
                        provider: SidebarUsage.providerName(slug: pick.block.provider, fallback: pick.block.title),
                        level: SidebarUsage.level(pick.gauge))
        }
    }

    /// The bot's provider is signed in with models, and the gateway has not told its usage yet.
    static func isPending(_ options: ModelOptions?, provider: String?) -> Bool {
        guard let options, let row = options.row(matching: provider ?? options.provider) else { return false }
        return SidebarUsage.hasPendingUsage(row)
    }

    /// The next time a shown allowance fills again (the tile reads again then, so it never shows a spent allowance).
    static func nextReset(_ glances: [UsageGlance], now: Date) -> Date? {
        glances.compactMap(\.resetsAt).filter { $0 > now }.min()
    }
}

/// What the Limits tile says in words, where it has no numbers, and how much it shows at each size.
nonisolated enum LimitsTileWords {
    static let notOnGateway = "Not on this gateway"
    static let loading = "Checking your plans"
    static let offline = "Offline"
    static let none = "No limits reported"

    /// How many allowances a tile of this size shows (the tightest first).
    static func allowances(for size: QuickTileSize) -> Int {
        switch size {
        case .mini, .small: 1
        case .wide, .banner: 3
        case .tallCard: 4
        case .large, .extraLarge: 5
        }
    }

    /// The state with no allowance to show: its words (nil when there is something to show).
    static func empty(glances: [UsageGlance], dimmed: Bool, loading isLoading: Bool, online: Bool) -> String? {
        if dimmed { return notOnGateway }
        guard glances.isEmpty else { return nil }
        if isLoading { return loading }
        return online ? none : offline
    }

    /// VoiceOver's value: the bot's provider, then each allowance shown, or the state's words.
    static func spoken(glances: [UsageGlance], size: QuickTileSize, dimmed: Bool, loading isLoading: Bool, online: Bool,
                       now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if let words = empty(glances: glances, dimmed: dimmed, loading: isLoading, online: online) { return words }
        let shown = glances.prefix(allowances(for: size))
        let lines = shown.map { $0.line(now: now, calendar: calendar, locale: locale) }
        return ([shown.first?.provider].compactMap { $0 } + lines).joined(separator: ". ")
    }
}

/// Who a More row or tile opens Usage & Limits for.
nonisolated enum UsageLimitsTarget: Equatable, Sendable {
    /// Open it for this bot.
    case bot(String)
    /// Ask which bot first.
    case pick

    /// The bot of the most recently opened chat, when the roster still has it; else the only bot there is; else a
    /// picker (several bots and no chat to go by).
    static func resolve(lastChatProfile: String?, bots: [String]) -> UsageLimitsTarget? {
        guard !bots.isEmpty else { return nil }
        if let last = lastChatProfile?.trimmingCharacters(in: .whitespaces), !last.isEmpty,
           let match = bots.first(where: { $0 == last }) {
            return .bot(match)
        }
        return bots.count == 1 ? .bot(bots[0]) : .pick
    }
}
