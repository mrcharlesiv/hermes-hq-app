#if DEBUG
import Foundation

/// DEBUG `-WatchDemoScreen gateways` / `gatewaySwitched` / `allGateways` / `settings`: three made-up gateways the iPhone
/// "saved", each with its own bots. Demo and Studio can be used; Lab is reached through SSH on the iPhone, so it is grey
/// in the list and left out of All Gateways Together.
enum WatchDemoGateways {
    static let handoff = WatchHandoff(current: "demo", accounts: [
        WatchAccount(id: "demo", label: "Demo", url: "https://demo.example.com", bearer: "demo-token",
                     bots: [WatchRosterBot(profile: "atlas", name: "Atlas", session: "demo-atlas", unread: true, preview: "If the weather changes, swap the walk for a small museum."),
                            WatchRosterBot(profile: "nova", name: "Nova", session: "demo-nova", unread: true, preview: "Run this command? cd /tmp/demo && printf 'Demo ready'"),
                            WatchRosterBot(profile: "scout", name: "Scout", session: "demo-scout", preview: "Trail notes: take the shorter loop for a gentle afternoon.")], rosterKnown: true),
        WatchAccount(id: "studio", label: "Studio", url: "https://studio.tail1234.ts.net", bearer: "demo-token",
                     bots: [WatchRosterBot(profile: "juno", name: "Juno", session: "studio-juno", unread: true, preview: "The market opens at nine; I saved the stall list for you."),
                            WatchRosterBot(profile: "wren", name: "Wren", session: "studio-wren", preview: "Your photos are sorted into three albums."),
                            WatchRosterBot(profile: "ivy", name: "Ivy", session: "studio-ivy", preview: "Reminder set for Friday afternoon.")], rosterKnown: true),
        WatchAccount(id: "lab", label: "Lab", url: "http://127.0.0.1:19119", bearer: "demo-token", overSSH: true,
                     bots: [], rosterKnown: false)
    ])

    @MainActor static func source(for account: WatchAccount) -> any WatchConversationSource {
        guard account.id != "demo" else { return DemoWatchConversationSource() }
        return DemoWatchConversationSource(gateway: account.label, bots: account.bots.enumerated().map { index, bot in
            WatchBot(id: bot.profile, name: bot.name,
                     avatar: account.id.hasPrefix("fixture-") ? .remote(WatchFaces.expected(profile: bot.profile, gateway: account.id)) : nil,
                     unread: index == 0 ? 1 : 0, activity: account.bots.count - index, preview: bot.preview)
        })
    }

    /// The bundled portraits of the demo bots on the first gateway; the others show their initial.
    static func face(_ account: WatchAccount, _ bot: WatchRosterBot) -> WatchAvatar? {
        switch bot.profile {
        case "atlas": .asset("AvatarAtlas")
        case "nova": .asset("AvatarNova")
        case "scout": .asset("AvatarScout")
        default: nil
        }
    }

    @MainActor static func store(screen: WatchDemoScreen, defaults: UserDefaults) -> WatchStore {
        if ProcessInfo.processInfo.arguments.contains("-WatchGatewayAvatarDemo") {
            let accounts = ["a", "b"].map { id in
                WatchAccount(id: "fixture-\(id)", label: "Gateway \(id.uppercased())", url: "https://\(id).example.com", bearer: "fixture-token",
                             bots: [WatchRosterBot(profile: "default", name: "Demo \(id.uppercased())", session: "fixture-\(id)", faceKey: id)], rosterKnown: true)
            }
            for (index, account) in accounts.enumerated() {
                let file = Bundle.main.url(forResource: index == 0 ? "gateway-a" : "gateway-b", withExtension: "png")
                if let file {
                    WatchFaces.store(file, profile: "default", gateway: account.id, faceKey: index == 0 ? "a" : "b")
                    WatchAvatarImages.shared.invalidate(WatchFaces.expected(profile: "default", gateway: account.id))
                }
            }
            let store = WatchStore(source: DemoWatchConversationSource(), appState: .bots, defaults: defaults,
                                   handoff: WatchHandoff(current: accounts[0].id, accounts: accounts),
                                   live: { source(for: $0) },
                                   faces: { account, bot in .remote(WatchFaces.expected(profile: bot.profile, gateway: account.id)) })
            store.setAllGateways(true)
            return store
        }
        let store = WatchStore(source: DemoWatchConversationSource(), appState: .bots, defaults: defaults, handoff: handoff,
                               live: { source(for: $0) }, faces: face)
        if screen == .gatewaySwitched { store.selectGateway("studio") }
        if screen == .allGateways { store.setAllGateways(true) }
        return store
    }
}
#endif
