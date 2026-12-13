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
    /// no plan reports one. Ties keep the sheet's order.
    static func tightest(_ options: ModelOptions?, provider: String?, now: Date = Date()) -> UsageGlance? {
        guard let options else { return nil }
        return tightest(UsageLimitsModel.blocks(options, currentProvider: provider ?? "", now: now))
    }

    static func tightest(_ blocks: [UsageBlock]) -> UsageGlance? {
        let pick = UsageLimitsModel.headline(blocks) ?? blocks.flatMap { block in
            block.gauges.map { (block: block, gauge: $0) }
        }.min { $0.gauge.left < $1.gauge.left }
        guard let pick else { return nil }
        return UsageGlance(title: pick.gauge.title, left: pick.gauge.left, resetsAt: pick.gauge.resetsAt,
                           provider: SidebarUsage.providerName(slug: pick.block.provider, fallback: pick.block.title),
                           level: SidebarUsage.level(pick.gauge))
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
