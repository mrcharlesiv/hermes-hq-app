import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct HQMarketAgentsNativeTests {
    nonisolated static let entry: JSONValue = [
        "name": "field-journal", "title": "Field Journal", "category": "research", "maintainer": "Studio",
        "description": "Collect observations from a walk.", "tier": "community", "bundled": true,
        "version": "1.2.3", "sha": "1234567890abcdef1234567890abcdef12345678", "requiresHermes": ">=1.2",
        "toolsets": ["file", "memory"], "connectors": [["slug": "calendar", "required": false]],
        "mcpServers": [["name": "demo", "command": "example", "args": ["two words"],
                        "required": true, "headers": ["Authorization": "never display"]]],
        "envRequires": [["name": "JOURNAL_KEY", "required": true]],
        "starters": [["label": "Begin", "prompt": "What did we see today?"]],
        "routines": [["name": "Weekly recap", "schedule": "0 9 * * 5", "deliver": "inbox"]],
        "playbooks": [["name": "sketch", "title": "Nature sketch"]]
    ]
    nonisolated static let response: JSONValue = [
        "entries": [entry, ["name": "palette", "title": "Palette", "tier": "official", "category": "design",
                            "version": "1.0", "bundled": true, "toolsets": ["image"]]],
        "installed": [["name": "field-journal", "id": "field-journal", "display_name": "River"]],
        "model_key": ["name": "EXAMPLE_KEY"]
    ]

    private func app(_ client: any GatewayClient) -> AppModel {
        let chat = LiveChatSession(client: client, account: client.account, profile: "ivy",
                                   storedSessionId: "studio", title: "Ivy", head: nil,
                                   cache: makeTempCache(), resolveSessionId: nil)
        return AppModel(testingThreadParent: chat, cacheDirectory: BotsTest.tempDirectory())
    }

    @Test(arguments: [false, true]) func marketplaceOrderPinAndSearch(openClaw: Bool) throws {
        let client = FakeGatewayClient(account: openClaw ? FakeOpenClawNativeClient().account : nil)
        let app = app(client)
        let previous = M2Wiring.model
        M2Wiring.install(model: app)
        defer { if let previous { M2Wiring.install(model: previous) } }
        let host = UITabBarController()
        let pages = PagesTabs(services: app, makeChat: { _ in UIViewController() }, host: host)
        let rows = pages.moreSections(includingPinned: true).flatMap { $0.rows() }.filter { $0.marketplaceDetail != nil }
        let id = "market-agents"
        if openClaw {
            #expect(!rows.contains { $0.id == id })
            #expect(MarketAgentsModel(app: app) == nil)
            return
        }
        #expect(rows.map(\.id) == ["connect-apps", "marketplace", id])
        let row = try #require(rows.last)
        #expect(row.title == "Agents" && HQNavigation.page(id) != nil)
        #expect(row.make() is MarketAgentsController)
        let tab = try #require(PagesTabs.pageTab(row, openClaw: false))
        #expect(tab.viewControllers.first is MarketAgentsController)
        #expect(TabChoice(tag: tab.tabBarItem.tag) == .page(id))
        #expect(TabChoice(key: "page." + id) == .page(id))
        #expect(TabChoice.page(id).tag == TabChoice.page("inbox").tag + 1)
        #expect(TabOrderPage.fallback(id).title == "Agents")
        for destination in [MoreSearch.Item(id: id, title: row.title),
                            MoreSearch.Item(id: "tab-page-" + id, title: row.title,
                                            keywords: MoreSearch.pageKeywords[id] ?? [], tabPageID: id)] {
            for query in ["Marketplace", "Agents", "Hermes agents", "agent catalog", "add agent"] {
                let groups = MoreSearch.results(query: query, pages: [destination], bots: [], sessions: [], settings: [], actions: [])
                #expect(groups.flatMap(\.rows).map(\.id) == [destination.id])
            }
        }
    }

    @Test func deepLinksAndArtUseOnlyCatalogIDs() throws {
        func link(_ query: String) -> MarketplaceLinks.Target? {
            MarketplaceLinks.target(DeepLink.parse(URL(string: "hermes://agent/install?" + query)!, scheme: "hermes"))
        }
        #expect(link("catalog=field-journal&name=other&repo=https://example.invalid") == .agent("field-journal"))
        #expect(link("catalog=..%2Foutside") == nil)
        #expect(link("name=palette") == nil)
        let entry = try #require(MarketAgent(Self.entry))
        #expect(entry.portrait?.absoluteString == "https://nousresearch.github.io/hermes-agent/docs/api/agent-art/field-journal.webp")
        #expect(entry.page.absoluteString == "https://hermesagent.com/marketplace/agents/field-journal")
        #expect(entry.tier == "community")
        #expect(entry.starters.first?.detail == "What did we see today?")
        #expect(entry.routines.first?.detail == "0 9 * * 5 · inbox")
        #expect(entry.requirements.map(\.title) == ["calendar", "demo", "JOURNAL_KEY"])
        #expect(entry.reviewed)
        #expect(entry.requirements[1].note == "[\"example\",\"two words\"]\nAuthorization")
        #expect(entry.matches("sketch calendar") && !entry.matches("phone"))
        let outside = try #require(MarketAgent(["name": "notes", "title": "Notes", "avatarPath": "//example.invalid/a.webp"]))
        #expect(outside.portrait == nil)
        #expect(!outside.reviewed)
        #expect(outside.request(name: "notes") == ["id": "notes", "name": "notes"])
        #expect(MarketAgent(["name": "a/b", "title": "Notes"]) == nil)
    }

    nonisolated static let legacy: JSONValue = [
        "name": "journal", "title": "Journal", "tier": "official", "version": "1.0",
        "bundled": true, "toolsets": ["memory"], "instructions": "Getting started, not a Bot identity."
    ]
    private let pins = MarketAgentInstructions(revision: String(repeating: "a", count: 40), agents: [
        "journal": .init(version: "1.0", tier: "official", sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    ])

    @Test func instructionsRequireExactBundledRelease() async throws {
        let published = try #require(MarketAgentInstructions.published)
        #expect(published.agents["game-development-studio"] != nil && published.agents["x-pulse"] != nil)
        let listing = try #require(MarketAgent(Self.legacy))
        #expect(pins.release(for: listing) != nil)
        for (key, value): (String, JSONValue) in [("repo", "other"), ("subdir", "fork"), ("version", "2.0"),
                                                  ("tier", "verified"), ("sha", "abc"), ("bundled", false),
                                                  ("version", "1.0 "), ("recalled", true), ("published", false), ("locked", true)] {
            var fields = try #require(Self.legacy.object)
            fields[key] = value
            let other = try #require(MarketAgent(.object(fields)))
            #expect(pins.release(for: other) == nil)
        }
        await #expect(throws: ProfilesFailure.self) {
            try await self.pins.read(listing) { _, _ in Data("wrong".utf8) }
        }
    }

    @Test func olderGatewayHonorsCatalogLocksAndPartialRecalls() async throws {
        let client = MoreFakeClient { _ in ["installed": [["id": "journal", "recalled": true]]] }
        let model = try #require(MarketAgentsModel(app: app(client), releases: pins))
        await model.refresh { [Self.legacy] }
        model.beginReview("journal")
        #expect(model.review == nil && model.restriction == nil)
        client.respond { _ in ["installed": [], "read_only": true] }
        await model.refresh { [Self.legacy] }
        model.beginReview("journal")
        #expect(model.review == nil && model.restriction != nil && !model.canUpdate)
        #expect(client.logLines == ["GET /api/profiles/catalog", "GET /api/profiles/catalog"])
    }

    @Test func olderGatewayReviewsExactTextAndCreatesJustOneFreshBot() async throws {
        let client = MoreFakeClient { request in
            if request.method == "GET" { throw httpError(404, "Not Found") }
            return ["ok": true, "name": "journal", "soul_written": true, "warnings": ["Private gateway detail"]]
        }
        let model = try #require(MarketAgentsModel(app: app(client), releases: pins))
        await model.refresh { [Self.legacy, Self.entry] }
        #expect(model.canUpdate)
        model.beginReview("field-journal")
        #expect(model.review == nil)
        model.beginReview("journal")
        await model.confirm()
        #expect(model.review != nil && model.instructions == nil)
        await model.prepareInstructions { _, _ in Data("changed".utf8) }
        #expect(model.failure != nil && model.instructions == nil)
        await model.confirm()
        model.cancelReview()
        model.beginReview("journal")
        await model.prepareInstructions { url, limit in
            #expect(url.host == "raw.githubusercontent.com")
            #expect(url.path.hasSuffix("/agent-catalog/bundled/journal/SOUL.md"))
            #expect(limit == 65536)
            return Data("abc".utf8)
        }
        #expect(model.instructions == "abc" && !model.canUpdate)
        model.cancelReview()
        #expect(model.instructions == nil && client.logLines == ["GET /api/profiles/catalog"])
        model.beginReview("journal")
        await model.prepareInstructions { _, _ in Data("abc".utf8) }
        async let a: Void = model.confirm()
        async let b: Void = model.confirm()
        _ = await (a, b)
        #expect(client.logLines == ["GET /api/profiles/catalog", "RPC profiles.create"])
        #expect(client.log.last?.body == ["name": "journal", "description": "Journal", "soul": "abc",
                                          "no_skills": true, "no_alias": true, "mirror_credentials": false, "share_auth": false])
        #expect(model.basicBots.first?.name == "journal" && model.copies(for: "journal").isEmpty)
        #expect(model.warnings.count == 1 && !model.warnings[0].contains("Private gateway detail"))
        #expect(model.review == nil && model.instructions == nil)
        model.beginReview("journal")
        #expect(model.name == "journal-2")
    }

    @Test func olderGatewayRespectsLocksAndRequiresConfirmationFromHermes() async throws {
        let client = MoreFakeClient { request in
            if request.method == "GET" { return ["installed": []] }
            return ["ok": true, "name": "journal", "soul_written": false]
        }
        let model = try #require(MarketAgentsModel(app: app(client), releases: pins))
        await model.refresh { [Self.legacy] }
        model.beginReview("journal")
        await model.prepareInstructions { _, _ in Data("abc".utf8) }
        let key = client.account.policyKey
        let locked = GatewayLock.locked(key)
        defer { GatewayLock.set(locked, key: key) }
        GatewayLock.set(true, key: key)
        await model.confirm()
        #expect(client.log.count == 1 && !model.canUpdate)
        GatewayLock.set(false, key: key)
        await model.confirm()
        await model.confirm()
        #expect(model.mustRefresh && model.added == nil && model.basicBots.isEmpty)
        #expect(client.log.count == 2)
    }

    @Test func unavailableListingsStayBrowseOnly() async throws {
        let unpinned = try #require(MarketAgent(["name": "loose", "title": "Loose", "version": "2", "toolsets": ["file"]]))
        #expect(!unpinned.reviewed)
        let incomplete = try #require(MarketAgent(["name": "incomplete", "title": "Incomplete", "version": "2",
            "toolsets": ["file"], "bundled": true, "mcpServers": [["name": "missing"]]]))
        #expect(!incomplete.reviewed)
        let client = MoreFakeClient { _ in
            ["entries": [Self.entry], "installed": [["id": "field-journal", "name": "ivy", "recalled": "Removed"]]]
        }
        let model = try #require(MarketAgentsModel(app: app(client)))
        await model.refresh()
        model.beginReview("field-journal")
        #expect(model.review == nil)
        #expect(client.logLines == ["GET /api/profiles/catalog"])
    }

    @Test func unsupportedUsesBrowseOnlyFeedButFailuresStayVisible() async throws {
        let old = MoreFakeClient { _ in throw httpError(404, "Not Found") }
        let catalog = try await MarketAgentCatalog.load(old) { [Self.entry, Self.entry, nil] }
        #expect(catalog.publicOnly && catalog.entries.count == 1)
        #expect(old.logLines == ["GET /api/profiles/catalog"])
        let partial = MoreFakeClient { _ in ["installed": Self.response["installed"]!] }
        let preview = try await MarketAgentCatalog.load(partial) { [Self.entry] }
        #expect(preview.publicOnly && preview.copies.first?.name == "field-journal")
        let denied = MoreFakeClient { _ in throw httpError(403, "Denied") }
        await #expect(throws: HTTPError.self) {
            try await MarketAgentCatalog.load(denied) { Issue.record("Unexpected fallback"); return [] }
        }
        let bad = MoreFakeClient { _ in ["entries": ["invalid"], "installed": []] }
        await #expect(throws: ProfilesFailure.self) { try await MarketAgentCatalog.load(bad) }
    }

    @Test func reviewIsLocalAndOnlyConfirmationSendsThePinnedRelease() async throws {
        let client = MoreFakeClient { request in
            if request.method == "GET" { return Self.response }
            return ["name": "river-notes", "warnings": ["Set up Calendar"]]
        }
        let model = try #require(MarketAgentsModel(app: app(client)))
        await model.refresh()
        model.installedOnly = true
        #expect(model.results.map(\.id) == ["field-journal"])
        model.tier = "official"
        #expect(model.results.isEmpty)
        model.installedOnly = false
        model.category = "Design"
        #expect(model.results.map(\.id) == ["palette"])
        model.beginReview("field-journal")
        #expect(model.name == "field-journal-2")
        for name in ["default", "../bad", "field-journal", String(repeating: "x", count: 65)] {
            model.name = name
            #expect(model.validation != nil)
            await model.confirm()
        }
        model.cancelReview()
        await model.confirm()
        #expect(client.logLines == ["GET /api/profiles/catalog"])
        model.beginReview("field-journal")
        model.name = "river-notes"
        async let a: Void = model.confirm()
        async let b: Void = model.confirm()
        _ = await (a, b)
        #expect(client.logLines == ["GET /api/profiles/catalog", "POST /api/profiles/catalog"])
        #expect(client.log.last?.body == ["id": "field-journal", "name": "river-notes",
                                         "expected_version": "1.2.3", "expected_sha": Self.entry["sha"]!])
        #expect(model.review == nil && model.added?.name == "river-notes")
        #expect(model.copies(for: "field-journal").map(\.name) == ["field-journal", "river-notes"])
        #expect(model.warnings == ["Set up Calendar"])
        #expect(model.app.account?.id == client.account.id)
    }

    @Test func aLockDuringReviewAndUncertainWritesNeverRetry() async throws {
        let client = MoreFakeClient { request in
            if request.method == "GET" { return Self.response }
            return ["name": "different-profile"]
        }
        let model = try #require(MarketAgentsModel(app: app(client)))
        await model.refresh()
        model.beginReview("palette")
        let key = client.account.policyKey
        let locked = GatewayLock.locked(key)
        defer { GatewayLock.set(locked, key: key) }
        GatewayLock.set(true, key: key)
        await model.confirm()
        model.cancelReview()
        model.beginReview("palette")
        #expect(model.review == nil && client.log.count == 1)
        GatewayLock.set(false, key: key)
        model.beginReview("palette")
        model.name = "studio"
        await model.confirm()
        #expect(model.mustRefresh && model.added == nil)
        #expect(model.name == "studio" && model.failure != nil)
        await model.confirm()
        #expect(client.log.count == 2)
    }
}
