// [all-gateways] D10 (spec 3x-all-gateways-view-settings): one set of view settings for a page that lists every gateway,
// and the section order that a focus change never moves. Pure and UIKit-free.

import Foundation

/// [all-gateways] D10: what a sections page's view settings are while All Gateways is on. ONE set for the whole page,
/// saved on this device under the page's own key, never the gateway in use's: focusing another gateway's bot changes
/// nothing on the page. The first read seeds it once from the settings in use then (the focused gateway's); after that
/// the seed is never read again. One-gateway mode keeps each gateway's own settings and never touches this set.
/// Bots uses it now (`BotsViewSettings`); Sessions, Tasks and Tiles take their own `Settings` as they get sections.
nonisolated enum AllGatewaysView {
    static let didChange = Notification.Name("hqn.allGateways.view.didChange")
    static func key(_ page: String) -> String { "hqn.allGateways.view.\(page)" }
}

nonisolated struct AllGatewaysViewSettings<Settings: Codable & Equatable & Sendable> {
    let page: String
    private let defaults: UserDefaults

    init(page: String, defaults: UserDefaults = .standard) {
        self.page = page
        self.defaults = defaults
    }

    var key: String { AllGatewaysView.key(page) }

    /// The saved set; nil before the first read (or if it can no longer be read, so it is seeded again).
    var stored: Settings? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
    }

    /// The page's set, seeding it from `seed` (read only when there is no set yet).
    func current(seed: () -> Settings) -> Settings {
        if let stored { return stored }
        let first = seed()
        write(first)
        return first
    }

    /// A change from the page's menu: saved for every gateway's section on the page.
    func update(seed: () -> Settings, _ change: (inout Settings) -> Void) {
        var next = current(seed: seed)
        change(&next)
        guard next != stored else { return }
        write(next)
        NotificationCenter.default.post(name: AllGatewaysView.didChange, object: page)
    }

    private func write(_ settings: Settings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

/// [all-gateways] D1: the gateways' section order, saved on the device. A gateway the saved order lacks is added once.
nonisolated enum GatewaySectionOrder {
    /// The order to save when `current` has a gateway the saved order lacks (nil: nothing to save). The saved accounts
    /// are most-recently-used first (`SavedAccounts.select` moves the one in use to the top), so a gateway missing
    /// from the saved order would jump to the top on every focus; once each gateway is saved, a focus moves nothing.
    static func settledOrder(saved: [String], current: [String]) -> [String]? {
        let known = Set(saved)
        guard current.contains(where: { !known.contains($0) }) else { return nil }
        return GatewayDisambiguation.mergedOrder(saved: saved, current: current)
    }
}
