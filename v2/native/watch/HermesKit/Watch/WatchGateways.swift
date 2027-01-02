import Foundation

// Which of the iPhone's gateways the watch shows (#1149). The iPhone sends every Hermes gateway it has saved, with the
// bots it last knew for each (`WatchAccount.bots`, `rosterKnown`). The watch follows the iPhone's current gateway until
// the person picks another one in the list under the clock; the pick is the watch's own (kept in its defaults) and
// holds until the iPhone's current gateway changes: whichever side changed last wins, as with the dictation setting
// (`WatchDictationChoice`). Compiled into the watch app and the tests; nothing secret is stored here.

nonisolated struct WatchGatewayChoice: Codable, Equatable, Sendable {
    /// The gateway the iPhone called current in the last handoff.
    private(set) var phone: String?
    /// The gateway picked on the watch; nil while the watch goes with the iPhone.
    private(set) var picked: String?

    /// The iPhone's current gateway as the last handoff carried it. A different one is a real change on the iPhone and
    /// takes over; the same one sent again with every handoff is not.
    mutating func phoneSent(current: String?) {
        guard let current, current != phone else { return }
        let first = phone == nil
        phone = current
        // The iPhone's first word doesn't undo a pick made on the watch before any handoff named a current gateway.
        if first && picked != nil { return }
        picked = nil
    }

    /// Picked in the gateway list on the watch.
    mutating func choose(_ id: String, in handoff: WatchHandoff) {
        // Picking the iPhone's own gateway is going with the iPhone again.
        picked = id == handoff.active?.id ? nil : id
    }

    /// The gateway the watch uses: its own pick if the iPhone still has that gateway, else the iPhone's current one.
    func selected(in handoff: WatchHandoff) -> WatchAccount? {
        if let picked, let account = handoff.accounts.first(where: { $0.id == picked }) { return account }
        return handoff.active
    }

    static let defaultsKey = "watch.gateway.choice"

    static func load(_ defaults: UserDefaults) -> WatchGatewayChoice {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(WatchGatewayChoice.self, from: $0) } ?? WatchGatewayChoice()
    }

    func save(_ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
    }
}

/// One line of the gateway list.
nonisolated struct WatchGatewayRow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let selected: Bool
    /// False for a gateway the watch can't use (SSH on the iPhone, Cloudflare Access): shown grey and not tappable.
    let enabled: Bool
    /// A small second line, or nil.
    let note: String?
}

nonisolated enum WatchGateways {
    static let sshNote = "Not available on Apple Watch"
    static let accessNote = "Not supported yet"
    static let tailnetNote = "iPhone nearby"

    /// The arrow and the list exist only when there is something to choose from.
    static func showsSwitcher(_ handoff: WatchHandoff?) -> Bool { (handoff?.accounts.count ?? 0) > 1 }

    /// The list, in the iPhone's order. A tailnet address works only while the iPhone is near: told, not enforced.
    /// With `allActive` (not nil: the mode can be offered) the first row is "All Gateways", ticked when the mode is on
    /// (then no single gateway is), as the iPhone's gateway menu does.
    static func rows(_ handoff: WatchHandoff, selected: String?, allActive: Bool? = nil) -> [WatchGatewayRow] {
        let all = allActive.map { [WatchGatewayRow(id: WatchAllGateways.rowID, name: WatchAllGateways.title, selected: $0,
                                                   enabled: true, note: nil)] } ?? []
        return all + handoff.accounts.map { account in
            let note: String?
            if account.overSSH { note = sshNote }
            else if account.behindAccess == true { note = accessNote }
            else if let host = account.host, WatchTailnet.isTailnetHost(host) { note = tailnetNote }
            else { note = nil }
            return WatchGatewayRow(id: account.id, name: account.label, selected: allActive != true && account.id == selected,
                                   enabled: account.reachesWatch, note: note)
        }
    }
}
