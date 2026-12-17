import Foundation
import Testing
@testable import HermesHQNative

@Suite("Usage availability · gateway JSON regressions")
struct UsageAvailabilityTests {
    private func catalog(_ slug: String, usage: String = "null") -> ModelOptions {
        let text = """
        {"providers":[{"slug":"\(slug)","name":"\(slug)","authenticated":true,"models":["example-model"],"usage":\(usage)}]}
        """
        return ModelOptions(json: try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))
    }

    /// Production wire shapes: no usage/plan/limit keys on the key provider; two unknown OAuth logins.
    /// Model names are stand-ins; their counts and every usage field match the catalog.
    private func productionCatalog(cachedQuota: Bool = false) -> ModelOptions {
        var key: [String: JSONValue] = ["slug": "openrouter", "name": "OpenRouter", "authenticated": true,
                                       "models": .array((1...46).map { .string("example-key-\($0)") })]
        if cachedQuota { key["usage"] = ["windows": [["label": "API key quota", "used_percent": 100]]] }
        return ModelOptions(json: ["providers": [
            ["slug": "nous", "name": "Nous", "authenticated": true, "models": ["example-model"],
             "plan_usage": ["gauges": [["label": "week", "left_fraction": 0.75]]]],
            .object(key),
            ["slug": "anthropic", "name": "Anthropic", "authenticated": true,
             "models": .array((1...17).map { .string("example-oauth-\($0)") }),
             "usage": ["accounts": [
                ["id": "fp:e3b18ea224528f94", "label": "anthropic-oauth-1", "windows": [], "state": "unknown", "resets_at": .null],
                ["id": "fp:ce80c92f8355456d", "label": "claude_code", "windows": [], "state": "unknown", "resets_at": .null]
             ]]],
            ["slug": "openai-codex", "name": "Codex", "authenticated": true, "models": ["example-model"],
             "usage": ["windows": [["label": "Weekly", "used_percent": 68]]]],
            ["slug": "xai-oauth", "name": "Grok", "authenticated": true, "models": ["example-model"]],
            ["slug": "typesafe", "name": "Typesafe", "authenticated": true, "models": ["example-model"]]
        ]])
    }

    @Test(arguments: [false, true]) func productionRowsDoNotRestoreQuotaOrHideClaude(provisional: Bool) throws {
        let incoming = productionCatalog()
        let old = productionCatalog(cachedQuota: true)
        #expect(incoming.providers[1].usage == nil)
        #expect(!SidebarUsage.hasPendingUsage(incoming.providers[1]))
        let merged = SidebarUsage.stabilized(incoming: incoming, sameProfile: old, displayed: old, isProvisional: provisional)
        let blocks = UsageLimitsModel.blocks(merged, currentProvider: "")
        #expect(!blocks.contains { $0.provider == "openrouter" })
        let claude = blocks.filter { $0.provider == "anthropic" }
        #expect(claude.count == 2)
        #expect(claude.allSatisfy { $0.gauges.isEmpty && $0.notes == ["Limits unavailable"] })
        let listed = SidebarUsage.rows(blocks)
        #expect(listed.rows.map(\.title) == ["Nous", "Codex", "Claude"])
        #expect(listed.more == 0)
        let pool = try #require(listed.rows.first { $0.id == "anthropic" })
        #expect(pool.accountCount == 2)
        #expect(pool.gauges.isEmpty)
        #expect(pool.note == "Limits unavailable")
        #expect(listed.rows.first { $0.id == "openai-codex" }?.gauges.map(SidebarUsage.figure) == ["32%"])
    }

    @Test func productionUnknownClaudePoolAlreadyRollsUpWithoutStabilization() {
        let blocks = UsageLimitsModel.blocks(productionCatalog(), currentProvider: "")
        let pool = SidebarUsage.rows(blocks).rows.first { $0.id == "anthropic" }
        #expect(pool?.accountCount == 2)
        #expect(pool?.note == "Limits unavailable")
        #expect(pool?.gauges.isEmpty == true)
    }

    #if targetEnvironment(macCatalyst)
    @MainActor @Test func macRailDoesNotSilentlyDropTheUnknownPool() {
        let blocks = UsageLimitsModel.blocks(productionCatalog(), currentProvider: "")
        let rows = SidebarUsage.rows(blocks)
        #expect(MacSidebar.usageRings >= rows.rows.count)
    }
    #endif

    @Test func demoCatalogMatchesRegressionWireShapes() {
        #expect(UsageCatalogDemo.catalog() == productionCatalog())
        #expect(UsageCatalogDemo.catalog(cachedQuota: true) == productionCatalog(cachedQuota: true))
        let incoming = productionCatalog()
        let apiOnly = ModelOptions(providers: incoming.providers.filter { ["openrouter", "xai-oauth", "typesafe"].contains($0.slug) })
        #expect(!UsageLimitsModel.worthAskingAgain(apiOnly))
        #expect(apiOnly.providers.allSatisfy { !SidebarUsage.hasPendingUsage($0) })
    }

    @MainActor @Test func productionRowsSurviveCatalogEventsAndProfileBounce() async {
        let engine = SidebarUsageEngine()
        engine.currentAccount = { "demo-gateway" }
        engine.sleep = { _ in await Task.yield() }
        var reads = 0
        engine.fetchCatalog = { _ in reads += 1; return productionCatalog(cachedQuota: reads == 1) }
        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Nous", "OpenRouter", "Codex"])
        engine.catalogStored(account: "demo-gateway", profile: nil, loaded: productionCatalog())
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Nous", "Codex", "Claude"])
        #expect(engine.rows.more == 0)
        engine.setProfile("otto")
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Nous", "Codex", "Claude"])
        engine.setProfile(nil)
        await engine.waitForIdle()
        #expect(engine.rows.rows.map(\.title) == ["Nous", "Codex", "Claude"])
        #expect(reads == 2)
        engine.forget()
    }

    @Test func unlimitedKeyNeverInheritsAnOldQuota() {
        // A catalog can previously have a key cap; a later successful /usage has no cap.
        let old = catalog("openrouter", usage: #"{"windows":[{"label":"API key quota","used_percent":0}]}"#)
        let incoming = catalog("openrouter", usage: #"{"windows":[],"details":["Credits balance: $12.34","API key usage: $5.00 total • $1.25 today"]}"#)
        let result = SidebarUsage.stabilized(incoming: incoming, sameProfile: old, displayed: old, isProvisional: false)
        let blocks = UsageLimitsModel.blocks(result, currentProvider: "openrouter")
        #expect(blocks.flatMap(\.gauges).isEmpty, "An empty successful key usage must clear the old API key quota, not show 100%")
        let report = UsageLimitsModel.reportedBalances("Provider: openrouter\nCredits balance: $12.34\nAPI key usage: $5.00 total")
        let balances = UsageLimitsModel.balanceRows(result, blocks: blocks, currentProvider: "openrouter", report: .done(report), billing: .notAsked, offline: false)
        #expect(balances.first?.balance == .amount("$12.34"))
    }

    @Test func claudeWithoutCachedUsageStaysVisible() {
        // inventory omits usage when the upstream OAuth usage fetch fails (including HTTP 429).
        let incoming = catalog("anthropic")
        let blocks = UsageLimitsModel.blocks(incoming, currentProvider: "")
        #expect(blocks.first?.notes == ["Limits unavailable"])
        #expect(SidebarUsage.rows(blocks).rows.first?.title == "Claude")
    }

    @Test func claudeErrorDoesNotTriggerImmediateFollowUp() {
        #expect(!UsageLimitsModel.worthAskingAgain(catalog("anthropic")), "A missing OAuth reading must not amplify a rate limit with a 4-second retry")
    }

    @Test func staleClaudeKeepsReadingAndOriginalTimestampEvenAfterReset() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let fresh = catalog("anthropic", usage: #"{"windows":[{"label":"Session","used_percent":40,"resets_at":"2027-01-15T09:00:00Z"}]}"#)
        let first = SidebarUsage.stabilized(incoming: fresh, sameProfile: nil, displayed: nil, isProvisional: false, now: at)
        let cold = catalog("anthropic")
        let stale = SidebarUsage.stabilized(incoming: cold, sameProfile: first, displayed: nil, isProvisional: false, now: at.addingTimeInterval(3600))
        let again = SidebarUsage.stabilized(incoming: cold, sameProfile: stale, displayed: nil, isProvisional: false, now: at.addingTimeInterval(7200))
        #expect(again.providers.first?.usage?.observedAt == at)
        #expect(again.providers.first?.usage?.isStale == true)
        let block = UsageLimitsModel.blocks(again, currentProvider: "", now: at.addingTimeInterval(86_400)).first
        #expect(block?.gauges.first?.left == 0.6)
        #expect(block?.notes.first?.contains("as of") == true)
        #expect(!SidebarUsage.hasMissingKnownProvider(in: cold, comparedTo: first))
        let recovered = SidebarUsage.stabilized(incoming: fresh, sameProfile: again, displayed: nil, isProvisional: false, now: at.addingTimeInterval(7200))
        #expect(recovered.providers.first?.usage?.isStale == false)
        #expect(recovered.providers.first?.usage?.observedAt == at.addingTimeInterval(7200))
    }

    @Test func explicitEmptyKeyClearsProvisionalCrossProfileQuotaToo() {
        let old = catalog("openrouter", usage: #"{"windows":[{"label":"API key quota","used_percent":0}]}"#)
        let empty = catalog("openrouter", usage: #"{"windows":[]}"#)
        let merged = SidebarUsage.stabilized(incoming: empty, sameProfile: nil, displayed: old, isProvisional: true)
        #expect(UsageLimitsModel.blocks(merged, currentProvider: "").flatMap(\.gauges).isEmpty)
        #expect(!SidebarUsage.hasPendingUsage(empty.providers[0]))
    }

    @Test func firstUnlimitedKeyAndUsageDetailsDoNotCreateBars() {
        let incoming = catalog("openrouter", usage: #"{"windows":[],"details":["Credits balance: $12.34","API key usage: $5.00 total"]}"#)
        #expect(UsageLimitsModel.blocks(incoming, currentProvider: "").isEmpty)
        #expect(SidebarUsage.rows(UsageLimitsModel.blocks(incoming, currentProvider: "")).rows.isEmpty)
    }

    @Test func signedOutAndOtherAPIProvidersAreNotMisrepresented() {
        var out = catalog("anthropic")
        out.providers[0].authenticated = false
        #expect(UsageLimitsModel.blocks(out, currentProvider: "").isEmpty)
        #expect(UsageLimitsModel.blocks(catalog("deepseek"), currentProvider: "").isEmpty)
        #expect(UsageLimitsModel.blocks(catalog("anthropic", usage: #"{"windows":[]}"#), currentProvider: "").first?.notes == ["Limits unavailable"])
    }

    @MainActor @Test func missingClaudeUsesOneReadAndKeepsNormalThrottle() async {
        var at = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { at }
        engine.currentAccount = { "demo-gateway" }
        engine.sleep = { _ in await Task.yield() }
        var reads = 0
        engine.fetchCatalog = { _ in reads += 1; return catalog("anthropic") }
        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(reads == 1)
        #expect(engine.rows.rows.first?.title == "Claude")
        engine.refresh(reason: .foreground)
        await engine.waitForIdle()
        #expect(reads == 1)
        at = at.addingTimeInterval(SidebarUsage.foregroundStaleAfter)
        engine.refresh(reason: .foreground)
        await engine.waitForIdle()
        #expect(reads == 2)
        engine.forget()
    }

    @Test func keyWithExplicitQuotaStillHasItsBar() {
        let incoming = catalog("openrouter", usage: #"{"windows":[{"label":"API key quota","used_percent":25}]}"#)
        #expect(UsageLimitsModel.blocks(incoming, currentProvider: "").first?.gauges.first?.left == 0.75)
    }
}
