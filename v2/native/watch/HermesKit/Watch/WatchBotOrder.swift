import Foundation

// The order of the bots on the watch (#1149 v5): the one the iPhone's Bots list shows, by the person's Filter › Sort By
// (`BotSortOrder`, kept per gateway on the iPhone: `BotDeviceState.rowOrder`, nil is Recent Activity).
//
// - The handoff lists each gateway's bots in the iPhone's own list order (`WatchAccount.bots`) and says which sort it
//   was (`WatchAccount.sort`) and, for every bot, whether it is pinned and when it was last active.
// - Manual: the order sent is the person's own; the watch never moves a bot.
// - Recent Activity: pinned bots first (in the iPhone's order of the pins: the tiles keep the order they were dragged
//   to, so activity doesn't move them), then the newest activity first. The order sent is already that; the watch only
//   moves a bot ahead of the other unpinned ones when it knows of newer activity than the iPhone sent: a message it
//   sent or an answer it read (`arranged`). The same comparison orders the iPhone's list (`recencySorted`), so there is
//   one rule for "pinned, then newest".
// - An iPhone that sends no sort (an older build) leaves the order as it is, as the watch always did.
// - Pinned bots are first in every case (v8), in both views, Manual included: as the iPhone's Pinned tiles are above its
//   list. They keep the order the iPhone sent them in (`pinnedFirst`, a stable partition).
//
// Pure and Foundation-only; compiled into the iPhone app, the watch app and the tests.

nonisolated enum WatchSortMode: String, Sendable {
    case recent, manual
}

nonisolated enum WatchBotOrder {
    /// Pinned first, then the newest `time` first; ties keep their place (`BotList.sorted` on the iPhone).
    static func recencySorted<T>(_ items: [T], pinned: (T) -> Bool, time: (T) -> Double) -> [T] {
        items.enumerated().sorted { a, b in
            let pa = pinned(a.element), pb = pinned(b.element)
            if pa != pb { return pa }
            let ta = time(a.element), tb = time(b.element)
            return ta != tb ? ta > tb : a.offset < b.offset
        }.map(\.element)
    }

    /// Pinned items first, each group in the order it had.
    static func pinnedFirst<T>(_ items: [T], pinned: (T) -> Bool) -> [T] {
        items.filter(pinned) + items.filter { !pinned($0) }
    }

    struct Entry: Equatable, Sendable {
        var id: String
        var pinned: Bool
        /// Seconds since 1970 of the bot's last message, as the iPhone's row knows it.
        var lastActive: Double?
    }

    /// The ids of `entries` (the iPhone's order) as the watch lists them. `activity` holds the time the watch itself saw
    /// something happen with a bot (by `Entry.id`); it counts only when it is newer than what the iPhone sent.
    static func arranged(_ entries: [Entry], mode: WatchSortMode?, activity: [String: Double] = [:]) -> [String] {
        let entries = pinnedFirst(entries, pinned: \.pinned)
        guard mode == .recent, !activity.isEmpty else { return entries.map(\.id) }
        let bumped = entries.filter { !$0.pinned && (activity[$0.id] ?? 0) > ($0.lastActive ?? 0) }
        guard !bumped.isEmpty else { return entries.map(\.id) }
        let first = recencySorted(bumped, pinned: { _ in false }, time: { activity[$0.id] ?? 0 })
        let moved = Set(first.map(\.id))
        let pins = entries.filter(\.pinned)
        let rest = entries.filter { !$0.pinned && !moved.contains($0.id) }
        return (pins + first + rest).map(\.id)
    }
}

nonisolated extension WatchAccount {
    /// The iPhone's Sort By for this gateway; nil from a build that didn't send it (or one with a sort this build lacks).
    var sortMode: WatchSortMode? { sort.flatMap(WatchSortMode.init(rawValue:)) }

    /// This gateway's bots as `WatchBotOrder` takes them, ids being the profile names.
    var orderEntries: [WatchBotOrder.Entry] {
        bots.map { WatchBotOrder.Entry(id: $0.profile, pinned: $0.pinned ?? false, lastActive: $0.lastActive) }
    }

    /// The profiles in the order the watch lists them.
    func arrangedProfiles(activity: [String: Double] = [:]) -> [String] {
        WatchBotOrder.arranged(orderEntries, mode: sortMode, activity: activity)
    }
}
