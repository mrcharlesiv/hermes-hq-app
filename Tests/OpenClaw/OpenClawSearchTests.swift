import Testing
@testable import HermesHQNative

@MainActor
@Suite("OpenClaw page search")
struct OpenClawSearchTests {
    @Test("Connected search resolves every native page, while disconnected search keeps local settings")
    func gatewayScope() {
        let connected = SettingsSearch.openClawIndex(connected: true)
        let disconnected = SettingsSearch.openClawIndex(connected: false)
        for page in SettingsSearch.openClawPages {
            #expect(connected.filter { $0.id == page.id }.map(\.target) == [.root(page.id)])
            #expect(SettingsNavigator.openClawCategory(of: page.id) != nil)
            #expect(!disconnected.contains { $0.id == page.id })
        }
        #expect(disconnected.contains { $0.id == "app:theme" })
        #expect(!SettingsSearch.index(side: .hermes).contains { $0.id.hasPrefix("openclaw:") })
        for query in ["update hermes", "hermes desktop", "dictate with hermes", "nous portal", "composio"] {
            #expect(SettingsSearch.results(query, in: connected).isEmpty)
        }
    }

    @Test("More and sidebar pages keep their own route and gain native search words")
    func placedPages() throws {
        for (id, query) in [("openclaw-search", "OpenClaw firecrawl"), ("messaging", "OpenClaw WhatsApp"),
                            ("files", "OpenClaw bootstrap"), ("command-center", "OpenClaw tail")] {
            let keywords = try #require(SettingsSearch.openClawMoreKeywords[id])
            let pages = [MoreSearch.Item(id: id, title: "Page", keywords: keywords)]
            let settings = SettingsSearch.openClawIndex(connected: true, excludingMoreIDs: [id])
            let groups = MoreSearch.results(query: query, pages: pages, bots: [], sessions: [], settings: settings, actions: [])
            #expect(groups.map(\.kind) == [.goTo])
            #expect(groups.first?.rows.map(\.id) == [id])
        }
    }

    @Test("Mac Settings retains native subpages when sibling pages move into the sidebar")
    func movedPages() {
        let index = SettingsSearch.openClawIndex(connected: true, excludingMoreIDs: ["command-center", "openclaw-systems", "messaging"])
        #expect(!index.contains { ["openclaw:status", "openclaw:systems", "openclaw:channels"].contains($0.id) })
        for (query, route) in [("setup code", "devices"), ("localhost", "portals"), ("runtime", "about"), ("bootstrap", "files")] {
            let hits = SettingsSearch.results("OpenClaw " + query, in: index)
            #expect(hits.map(\.target) == [.root("openclaw:" + route)])
        }
    }
}
