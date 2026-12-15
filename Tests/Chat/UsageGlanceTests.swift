// [usage-limits] #1243: Usage & Limits at a glance (the Favorites Limits tile), who the More row opens it for, the
// rename of the analytics page to Token Usage, and the rows' places in More, search and Favorites. No network.

import Foundation
import Testing
@testable import HermesHQNative

private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

private let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()
private let us = Locale(identifier: "en_US")
private let now = ISO8601DateFormatter().date(from: "2026-12-13T12:00:00Z")!

/// Three plans: Anthropic (session 60% left, weekly 90%), Nous (a day gauge 56% left, resetting 19:26 UTC today),
/// and DeepSeek, which reports nothing.
private let catalog = json("""
{"model": "claude-sonnet-5-5", "provider": "anthropic", "providers": [
  {"slug": "anthropic", "name": "Anthropic", "authenticated": true, "models": ["claude-sonnet-5-5"],
   "usage": {"windows": [{"label": "Session", "used_percent": 40, "resets_at": "2026-12-13T16:00:00+00:00"},
                         {"label": "Weekly", "used_percent": 10, "resets_at": "2026-12-18T12:00:00+00:00"}]}},
  {"slug": "nous", "name": "Nous Portal", "authenticated": true, "models": ["hermes-5"],
   "plan_usage": {"kind": "window", "plan": "Plus", "gauges": [
     {"label": "day", "left_fraction": 0.56, "style": "bar", "resets_at_ms": \(Int(ISO8601DateFormatter().date(from: "2026-12-13T19:26:00Z")!.timeIntervalSince1970 * 1000))}]}},
  {"slug": "deepseek", "name": "DeepSeek", "authenticated": true, "models": ["deepseek-v4"]}
]}
""")

@Suite("Usage & Limits at a glance")
struct UsageGlanceTests {
    private func glance(_ provider: String?, options: JSONValue = catalog) -> UsageGlance? {
        UsageGlances.tightest(ModelOptions(json: options), provider: provider, now: now)
    }

    @Test func theBotsOwnProviderLeadsWithItsTightestAllowance() throws {
        let anthropic = try #require(glance("anthropic"))
        #expect(anthropic.title == "Session" && anthropic.left == 0.6)
        #expect(anthropic.provider == "Claude")
        // Nous has less left overall, but it is not this bot's provider.
        let nous = try #require(glance("nous"))
        #expect(nous.title == "Today" && nous.left == 0.56)
        #expect(nous.leftLine == "Today 56% left")
    }

    @Test func theLineSaysWhatIsLeftAndWhenItResets() throws {
        let nous = try #require(glance("nous"))
        #expect(nous.line(now: now, calendar: utc, locale: us) == "Today 56% left · resets 7:26 PM")
        #expect(nous.resetLine(now: now, calendar: utc, locale: us) == "resets 7:26 PM")
        // Twenty-four hour clocks say it as the gateway's owner would: "19:26".
        #expect(nous.line(now: now, calendar: utc, locale: Locale(identifier: "pl_PL")) == "Today 56% left · resets 19:26")
    }

    @Test func aResetThatHasPassedIsNotSaid() throws {
        let nous = try #require(glance("nous"))
        let later = now.addingTimeInterval(8 * 3600)
        #expect(nous.resetLine(now: later) == nil)
        #expect(nous.line(now: later) == "Today 56% left")
    }

    @Test func aProviderWithNoAllowanceFallsBackToTheTightestOfTheOtherPlans() throws {
        let fallback = try #require(glance("deepseek"))
        #expect(fallback.title == "Today" && fallback.provider == "Nous")
        #expect(try #require(glance(nil)).title == "Today")
    }

    @Test func nothingReportedIsNoGlance() {
        #expect(UsageGlances.tightest(nil, provider: "anthropic") == nil)
        let quiet = json("""
        {"model": "m", "provider": "deepseek", "providers": [{"slug": "deepseek", "name": "DeepSeek", "authenticated": true, "models": ["m"]}]}
        """)
        #expect(glance("deepseek", options: quiet) == nil)
        #expect(UsageGlances.tightest([]) == nil)
    }

    @Test func theTileIsColouredAsTheSheetColoursItsBars() {
        func level(_ left: Double) -> SidebarUsage.Level {
            let gauge = UsageGauge(id: "g", title: "Weekly", left: left)
            let block = UsageBlock(id: "b", provider: "anthropic", title: "Anthropic", account: nil, current: true, gauges: [gauge], notes: [])
            return UsageGlances.tightest([block])!.level
        }
        #expect(level(0.56) == .fine)
        #expect(level(0.25) == .fine)
        #expect(level(0.24) == .warning)
        #expect(level(0.10) == .warning)
        #expect(level(0.09) == .low)
        #expect(level(0) == .low)
    }

    @Test func theTightestOfTheLeadingProviderWinsATie() throws {
        let one = UsageBlock(id: "a", provider: "anthropic", title: "A", account: nil, current: true,
                             gauges: [UsageGauge(id: "1", title: "Session", left: 0.4), UsageGauge(id: "2", title: "Weekly", left: 0.4)], notes: [])
        #expect(try #require(UsageGlances.tightest([one])).title == "Session")
    }
}

@Suite("Usage & Limits · who it opens for")
struct UsageLimitsTargetTests {
    @Test func theMostRecentChatsBotWhenItIsStillThere() {
        #expect(UsageLimitsTarget.resolve(lastChatProfile: "wren", bots: ["default", "wren", "ivy"]) == .bot("wren"))
    }

    @Test func aBotThatIsGoneFallsToThePickerWhenThereAreSeveral() {
        #expect(UsageLimitsTarget.resolve(lastChatProfile: "gone", bots: ["default", "wren"]) == .pick)
        #expect(UsageLimitsTarget.resolve(lastChatProfile: nil, bots: ["default", "wren"]) == .pick)
        #expect(UsageLimitsTarget.resolve(lastChatProfile: "  ", bots: ["default", "wren"]) == .pick)
    }

    @Test func theOnlyBotNeedsNoPicker() {
        #expect(UsageLimitsTarget.resolve(lastChatProfile: nil, bots: ["default"]) == .bot("default"))
        #expect(UsageLimitsTarget.resolve(lastChatProfile: "gone", bots: ["default"]) == .bot("default"))
    }

    @Test func noBotsYetIsNoTarget() {
        #expect(UsageLimitsTarget.resolve(lastChatProfile: "wren", bots: []) == nil)
    }
}

@Suite("Usage & Limits · Token Usage rename")
struct TokenUsageRenameTests {
    @Test func theAnalyticsPageIsTokenUsageUnderTheSameId() {
        #expect(CommandCenterNames.usage == "Token Usage")
        #expect(CommandCenterNames.limits == "Usage & Limits")
        #expect(TabChoice.pageIDs.contains("usage"))   // saved tabs and layouts keep their place
    }

    @Test func aTileSavedWithTheOldDefaultNameFollowsTheRename() {
        #expect(CommandCenterNames.usageTileTitle("Usage") == "Token Usage")
        #expect(CommandCenterNames.usageTileTitle("") == "Token Usage")
        #expect(CommandCenterNames.usageTileTitle("  ") == "Token Usage")
        #expect(CommandCenterNames.usageTileTitle("Spend") == "Spend")
    }

    @Test func newUsageTilesAreNamedTokenUsageAndLimitsIsLimits() {
        #expect(QuickTileKind.usage.defaultName(bot: nil, job: nil, page: nil) == "Token Usage")
        #expect(QuickTileKind.limits.defaultName(bot: nil, job: nil, page: nil) == "Limits")
        let usageTiles = FavoritePreset.allCases.flatMap { $0.tiles(bot: nil) }.filter { $0.known == .usage }
        #expect(!usageTiles.isEmpty && usageTiles.allSatisfy { $0.name == "Token Usage" })
    }

    @MainActor @Test func moreListsBothRowsAndSearchFindsEachByItsWords() throws {
        let tokens = try #require(MorePages.pages.first { $0.id == "usage" })
        let limits = try #require(MorePages.pages.first { $0.id == "usage-limits" })
        #expect(tokens.title == "Token Usage" && limits.title == "Usage & Limits")
        #expect(tokens.section == "insights" && limits.section == "insights" && limits.order > tokens.order)
        #expect(MorePages.keywords(for: "usage").contains("usage") && MorePages.keywords(for: "usage").contains("tokens"))
        for word in ["limits", "allowance", "quota", "reset"] { #expect(MorePages.keywords(for: "usage-limits").contains(word)) }
        // More search ranks the page by its keywords, as it does the others.
        let items = MorePages.pages.filter { ["usage", "usage-limits"].contains($0.id) }
            .map { MoreSearch.Item(id: $0.id, title: $0.title, keywords: $0.keywords + (MoreSearch.pageKeywords[$0.id] ?? [])) }
        #expect(MoreSearch.rank(items, query: "quota").map(\.id) == ["usage-limits"])
        #expect(MoreSearch.rank(items, query: "allowance").map(\.id) == ["usage-limits"])
        #expect(MoreSearch.rank(items, query: "reset").map(\.id) == ["usage-limits"])
        #expect(MoreSearch.rank(items, query: "tokens").map(\.id) == ["usage"])
        #expect(MoreSearch.rank(items, query: "token usage").first?.id == "usage")
        #expect(Set(MoreSearch.rank(items, query: "usage").map(\.id)) == ["usage", "usage-limits"])
    }

    @MainActor @Test func theLimitsRowIsNotOnOpenClawAndHasNoPlaceThere() {
        #expect(!MorePages.openClawPageIDs.contains("usage-limits"))
        // A place on the Mac (its Tools, `UsageLimitsPlaceTests`), never on an OpenClaw gateway's sidebar or bar.
        #expect(TabChoice.pageIDs.contains("usage-limits"))
        #expect(TabOrder.displayed([.page("usage-limits")], openClaw: true).isEmpty)
    }
}

@Suite("Usage & Limits · Favorites Limits tile")
struct LimitsTileTests {
    @Test func theTileIsALiveCardThatRoundTripsAndOpensTheSheet() throws {
        #expect(QuickTileKind.limits.isLiveCard && QuickTileKind.limits.isWidget)
        #expect(QuickTileKind(rawValue: "limits") == .limits)
        let tile = QuickTile(id: "t-limits", kind: .limits, name: "Limits", size: .small)
        let again = try JSONDecoder().decode(QuickTile.self, from: JSONEncoder().encode(tile))
        #expect(again == tile && again.known == .limits)
        #expect(QuickTileRoute.make(tile, world: QuickTileWorld()) == .limits)
        #expect(!QuickTileRoute.limits.staysOnPage)
    }

    @Test func aPageTileOfTheRowOpensTheSameSheet() {
        var page = QuickTile(kind: .page, name: "Usage & Limits")
        page.page = "usage-limits"
        page.pageName = "Usage & Limits"
        #expect(QuickTileRoute.make(page, world: QuickTileWorld(pages: ["usage-limits": "Usage & Limits"])) == .limits)
    }

    @Test func aGatewayWithoutTheRowHasNoTile() {
        let tile = QuickTile(kind: .limits, name: "Limits")
        #expect(QuickTileRules.missing(tile, world: QuickTileWorld(pages: ["usage": "Token Usage"])) == "Usage & Limits isn’t on this gateway.")
        #expect(QuickTileRules.missing(tile, world: QuickTileWorld(pages: ["usage-limits": "Usage & Limits"])) == nil)
        #expect(QuickTileRules.missing(tile, world: QuickTileWorld()) == nil)   // pages not known yet
        #expect(!QuickTileRules.isOtherGateway(tile, world: QuickTileWorld(pages: ["usage-limits": "x"], currentGatewayId: "a")))
    }
}
