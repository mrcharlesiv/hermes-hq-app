import Testing
import UIKit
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

    @Test("Search, pinned pages and controller titles agree, including shared More routes")
    func pageTitles() throws {
        let client = FakeOpenClawNativeClient()
        let account = client.account
        let pages = SettingsSearch.openClawPages
        for page in pages {
            let id = page.id.replacingOccurrences(of: "openclaw:", with: "openclaw-")
            if TabChoice.pageIDs.contains(id) {
                #expect(TabOrderPage.fallback(id).title == page.label)
            }
        }
        let factories: [(String, String?, () -> UIViewController)] = [
            ("dashboards", nil, { OpenClawDashboardsScreen.make(client: client, account: account) }),
            ("models", nil, { OpenClawModelsScreen.make(client: client, account: account) }),
            ("status", "command-center", { OpenClawGatewayControlScreen.make(client: client, account: account) }),
            ("devices", nil, { OpenClawGatewayControlScreen.make(client: client, account: account, initialTab: .devices) }),
            ("channels", "messaging", { OpenClawChannelsScreen.make(client: client, account: account) }),
            ("files", "files", { OpenClawAgentFilesScreen.make(client: client, account: account, bots: []) }),
            ("systems", nil, { OpenClawSystemsWorktreesScreen.make(client: client, account: account) }),
            ("meetings", nil, { OpenClawMeetingsLogbookScreen.make(client: client, account: account) }),
        ]
        for (name, rowID, make) in factories {
            let entry = try #require(pages.first { $0.id == "openclaw:" + name })
            let page = make()
            #expect(page.title == entry.label)
            #expect(page.navigationItem.largeTitleDisplayMode == .never)
            if let rowID { #expect(MorePages.openClawTitle(for: rowID) == entry.label) }
        }
    }

    @Test("Previous page names still resolve to the existing route")
    func previousNames() {
        for (query, route) in [("Model Providers", "models"), ("Terminal, Browser & Desktop", "live"),
                               ("Exec Approvals & Grants", "approvals"), ("Profile, GitHub & Artifacts", "profile"),
                               ("Meetings & Logbook", "meetings"), ("Debug & Diagnostics", "debug"),
                               ("Status, Updates & Logs", "status"), ("Skills, Workshop & Tools", "skills")] {
            let hits = SettingsSearch.results(query, in: SettingsSearch.openClawPages)
            #expect(hits.first?.target == .root("openclaw:" + route))
        }
    }
}
