// [watch] The bots of a gateway the iPhone is not using now, as the Bots list last saw them. The iPhone doesn't connect
// to a gateway just for the watch: it reads the roster cache that gateway's Bots list left on disk
// (`RosterDisk`, `roster-<key>.json` and `botstate-<key>.json`, the files the gateway switcher's news check reads too)
// and lays it out with the same builder as the Bots list (`RosterBuilder`), so the order, hidden bots and unread dots
// agree with what the iPhone showed. A gateway that was never opened here has no cache: the watch then says to open it
// once on the iPhone.

import Foundation

nonisolated enum WatchParkedRoster {
    /// A gateway with more bots than this sends the first ones (the watch's list is a carousel, not an inventory).
    static let maxBots = 40

    /// The Bots list's rows from the cached files; nil when there is no roster (never opened, or an empty cache).
    static func bots(roster: RosterCacheFile?, state: BotDeviceState?) -> [Bot]? {
        guard let roster, !roster.profiles.isEmpty else { return nil }
        var seen = Set<String>()
        let profiles = roster.profiles.compactMap { RosterProfile(json: $0) }.filter { seen.insert($0.name).inserted }
        guard !profiles.isEmpty else { return nil }
        var input = RosterBuilder.Input(profiles: profiles, meta: state?.meta ?? [:], sections: state?.sections ?? [],
                                        pinOrder: state?.pinOrder ?? [], unread: state?.unread ?? BotUnreadState())
        input.rowOrder = state?.rowOrder
        return RosterBuilder.build(input).layout.flat
    }

    /// Sort By › Manual is what that gateway's Bots list last saved (`BotDeviceState.rowOrder`; nil is Recent Activity).
    static func isManual(_ state: BotDeviceState?) -> Bool { state?.rowOrder != nil }

    /// What the watch lists for it: no hidden bots, at most `maxBots`.
    static func rows(bots: [Bot]) -> [WatchRosterBot] {
        Array(WatchSyncRoster(account: "", bots: bots).rows.prefix(maxBots))
    }
}

/// The parked rosters read from disk, kept until a cache file changes (a handoff is made on every change of a sign-in,
/// so the files must not be read again each time).
@MainActor final class WatchParkedRosters {
    struct Entry { let stamp: Date?; let bots: [Bot]?; let manual: Bool }
    private var entries: [String: Entry] = [:]
    private let directory: URL

    init(directory: URL = AppModel.listsCacheDirectory) { self.directory = directory }

    /// The bots last saved for each gateway of `saved` (by `StoredAccount.key`); a gateway without a roster is absent.
    func bots(for saved: SavedAccounts) -> [String: [Bot]] {
        var result: [String: [Bot]] = [:]
        var live = Set<String>()
        for stored in saved.accounts where stored.resolvedEngine == .hermes && stored.ssh == nil {
            guard let account = stored.gatewayAccount else { continue }
            let key = stored.key
            live.insert(key)
            let rosterURL = RosterDisk.url(directory, RosterDisk.rosterKind, account)
            let stateURL = RosterDisk.url(directory, RosterDisk.botStateKind, account)
            let stamp = Self.stamp(rosterURL, stateURL)
            if entries[key]?.stamp != stamp || entries[key] == nil {
                let roster = RosterDisk.read(RosterCacheFile.self, from: rosterURL)
                let state = RosterDisk.read(BotDeviceState.self, from: stateURL)
                entries[key] = Entry(stamp: stamp, bots: WatchParkedRoster.bots(roster: roster, state: state),
                                     manual: WatchParkedRoster.isManual(state))
            }
            if let bots = entries[key]?.bots { result[key] = bots }
        }
        entries = entries.filter { live.contains($0.key) }
        return result
    }

    /// The gateways (by `StoredAccount.key`) whose saved Sort By is Manual, as of the last `bots(for:)`.
    var manualGateways: Set<String> { Set(entries.filter { $0.value.manual }.keys) }

    private static func stamp(_ urls: URL...) -> Date? {
        urls.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
    }
}
