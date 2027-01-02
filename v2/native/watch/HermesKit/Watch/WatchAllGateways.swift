import Foundation

// All Gateways Together on the watch (#1149 v4). The iPhone has the same switch (Settings › Gateways, "All Gateways" at
// the top of the gateway menu; `AllGatewaysMode`): its bots list then shows every Hermes gateway's bots in groups, in the
// order the person gave the groups (`GatewayGroupPrefs.order`, else the saved order). The watch does the same with the
// rosters the handoff already carries: one carousel, each bot with its gateway's name under its own. The switch is the
// watch's own, off until the iPhone's is on; whichever side changed last wins (`WatchDictationChoice`'s rule).
// Compiled into the watch app and the tests.

/// The watch's All Gateways switch: the iPhone's value until the person flips it on the watch, then the newest change.
nonisolated struct WatchAllGatewaysChoice: Codable, Equatable, Sendable {
    nonisolated enum Winner: String, Codable, Sendable { case phone, watch }

    private(set) var phone: Bool?
    private(set) var watch: Bool?
    private(set) var winner: Winner = .phone

    /// Off when nothing was said: single-gateway behaviour stays as it was unless someone opts in.
    var effective: Bool {
        switch winner {
        case .watch: watch ?? phone ?? false
        case .phone: phone ?? false
        }
    }

    /// The iPhone's switch as the last handoff carried it; the same value sent again is not a change.
    mutating func phoneSent(_ value: Bool?) {
        guard let value, value != phone else { return }
        let first = phone == nil
        phone = value
        if first && winner == .watch { return }
        winner = .phone
    }

    /// Flipped on the watch: the Settings switch, the gateway list's "All Gateways" row, or picking one gateway.
    mutating func choose(_ value: Bool) {
        watch = value
        winner = .watch
    }

    static let defaultsKey = "watch.allGateways.choice"

    static func load(_ defaults: UserDefaults) -> WatchAllGatewaysChoice {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(WatchAllGatewaysChoice.self, from: $0) } ?? WatchAllGatewaysChoice()
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }

    /// Under the switch: where the value came from.
    var origin: String {
        winner == .watch ? "Set on this watch. Changing it on your iPhone changes it here too."
                         : "From your iPhone: Settings › Gateways."
    }
}

nonisolated extension WatchBot {
    /// What VoiceOver says for a carousel row: the name, its gateway in All Gateways Together, then unread.
    var spokenLabel: String {
        let review = pendingApprovals > 0 ? "\(pendingApprovals) waiting for you" : (attention ? "Waiting for your answer" : nil)
        return [name, gatewayName, pinned ? "pinned" : nil, review, unread > 0 ? "\(unread) unread" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

nonisolated enum WatchAllGateways {
    /// The gateway list's first row, and the switch's name in Settings.
    static let title = "All Gateways"
    /// What the clock's row says in the mode (its item is a quarter of the screen wide).
    static let shortTitle = "All"
    static let rowID = "all-gateways"

    /// Gateways the watch can use at all: not the ones the iPhone reaches over SSH or through Cloudflare Access.
    static func usable(_ handoff: WatchHandoff) -> [WatchAccount] { handoff.accounts.filter(\.reachesWatch) }

    /// The mode needs two gateways to combine (the iPhone's rule: at least two Hermes gateways saved).
    static func isAvailable(_ handoff: WatchHandoff?) -> Bool { handoff.map { usable($0).count > 1 } ?? false }

    /// The iPhone's order of the groups: the order it sent (`gatewayOrder`), then any gateway it doesn't name in the
    /// order of `accounts` (`GatewayDisambiguation.mergedOrder`). Only gateways the watch can use.
    static func ordered(_ handoff: WatchHandoff) -> [WatchAccount] {
        var left = usable(handoff)
        var result: [WatchAccount] = []
        for id in handoff.gatewayOrder ?? [] {
            if let index = left.firstIndex(where: { $0.id == id }) { result.append(left.remove(at: index)) }
        }
        return result + left
    }

    /// A bot's id in the combined carousel: unique across gateways (two can have a profile of the same name).
    static func id(gateway: String, profile: String) -> String { gateway + "\u{1F}" + profile }

    /// The carousel in the mode: each gateway's roster in its own order, gateways in `ordered(_:)`. A gateway whose
    /// roster the iPhone doesn't have yet adds nothing. `read` holds the ids (`id(gateway:profile:)`) opened on the watch.
    static func bots(_ handoff: WatchHandoff, read: Set<String> = [],
                     activity local: [String: Double] = [:],
                     avatar: (WatchAccount, WatchRosterBot) -> WatchAvatar? = { _, _ in nil }) -> [WatchBot] {
        let accounts = ordered(handoff)
        var activity = accounts.reduce(0) { $0 + $1.bots.count }
        var result: [WatchBot] = []
        for account in accounts {
            guard account.knowsRoster(phoneCurrent: account.id == handoff.active?.id) else { continue }
            // Each gateway's group in its own Sort By (the iPhone's All Gateways list does the same); `local` is keyed by row id.
            var mine: [String: Double] = [:]
            for bot in account.bots { if let t = local[id(gateway: account.id, profile: bot.profile)] { mine[bot.profile] = t } }
            let byProfile = Dictionary(account.bots.map { ($0.profile, $0) }, uniquingKeysWith: { a, _ in a })
            for bot in account.arrangedProfiles(activity: mine).compactMap({ byProfile[$0] }) {
                let id = id(gateway: account.id, profile: bot.profile)
                result.append(WatchBot(id: id, name: bot.name, avatar: avatar(account, bot),
                                       unread: bot.unread && !read.contains(id) ? 1 : 0, attention: bot.attention == true, activity: activity,
                                       gateway: account.id, gatewayName: account.label, profile: bot.profile,
                                       sort: account.sortMode, pinned: bot.pinned ?? false, lastActive: bot.lastActive,
                                       preview: bot.preview, section: bot.section))
                activity -= 1
            }
        }
        return result
    }

    /// The gateway an open of `bot` has to switch to: nil when it is already the one read, or the bot isn't tied to one.
    static func gatewayToOpen(_ bot: WatchBot, current: String?) -> String? {
        guard let gateway = bot.gateway, gateway != current else { return nil }
        return gateway
    }
}
