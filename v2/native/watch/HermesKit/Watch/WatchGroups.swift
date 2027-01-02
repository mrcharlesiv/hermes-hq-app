import Foundation

// Group By on the watch's bots list (#1149 v8): the iPhone's Filter › Group By (`BotGroupBy`, key `hq.bots.groupBy`),
// Sections or None, for the list view. Foundation-only; compiled into the watch app, the iPhone app and the tests.
//
// - The handoff carries the iPhone's choice (`WatchHandoff.groupBy`) and, for each bot, the name of the section it is
//   filed in (`WatchRosterBot.section`; nil for an unassigned or a pinned bot). The sections' order is the order of their
//   first member in the roster the iPhone sent (`BotList.compose` orders them the same way), so no list of names is sent.
// - The watch follows the iPhone until the person picks one in Settings; that choice is then the watch's own
//   (`WatchLocalSettings.groupBy`). An iPhone that sends nothing is None: one list, no headers.
// - Group chats are not on the watch, so the blocks hold bots only.

nonisolated enum WatchGroupBy: String, Codable, CaseIterable, Sendable {
    case sections, none

    var title: String { self == .sections ? "Sections" : "None" }
    static let settingTitle = "Group By"

    /// The value the person sees: their own choice on this watch, else the iPhone's, else None (an older iPhone).
    static func effective(local: WatchGroupBy?, phone: String?) -> WatchGroupBy {
        local ?? phone.flatMap(WatchGroupBy.init(rawValue:)) ?? .none
    }
}

/// One block of the list: an optional small header and the bots under it, in the order the watch lists them.
nonisolated struct WatchBotBlock: Identifiable, Equatable, Sendable {
    var id: String
    var title: String?
    var bots: [WatchBot]
}

nonisolated enum WatchBotGroups {
    static let pinnedTitle = "Pinned"
    static let unassignedTitle = "Unassigned"

    /// `bots` is already in the watch's order (pinned first, the iPhone's sort). **None**: one block, no header.
    /// **Sections**: Pinned, then each section in the order of its first bot, then Unassigned; an empty one has no block.
    /// With nothing to name (no pin, no section) the result is one block without a header, as None. In All Gateways
    /// Together the pins of every gateway come first; each gateway then has its own sections, named "Section · Gateway".
    static func blocks(_ bots: [WatchBot], groupBy: WatchGroupBy) -> [WatchBotBlock] {
        guard !bots.isEmpty else { return [] }
        let flat = [WatchBotBlock(id: "all", title: nil, bots: bots)]
        guard groupBy == .sections else { return flat }
        let combined = bots.contains { $0.gateway != nil }
        var blocks: [WatchBotBlock] = []
        let pins = bots.filter(\.pinned)
        if !pins.isEmpty { blocks.append(WatchBotBlock(id: "pinned", title: pinnedTitle, bots: pins)) }
        let rest = bots.filter { !$0.pinned }
        var gateways: [String] = []
        for bot in rest where !gateways.contains(bot.gateway ?? "") { gateways.append(bot.gateway ?? "") }
        var unassigned: [WatchBotBlock] = []
        for gateway in gateways {
            let mine = rest.filter { ($0.gateway ?? "") == gateway }
            let suffix = combined ? mine.first?.gatewayName.map { " · " + $0 } ?? "" : ""
            var names: [String] = []
            for bot in mine { if let name = bot.section, !names.contains(name) { names.append(name) } }
            for name in names {
                blocks.append(WatchBotBlock(id: "s|\(gateway)|\(name)", title: name + suffix, bots: mine.filter { $0.section == name }))
            }
            let loose = mine.filter { $0.section == nil }
            if !loose.isEmpty { unassigned.append(WatchBotBlock(id: "u|\(gateway)", title: unassignedTitle + suffix, bots: loose)) }
        }
        guard !blocks.isEmpty else { return flat }
        return blocks + unassigned
    }
}
