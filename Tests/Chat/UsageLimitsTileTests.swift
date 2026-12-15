// [usage-limits] #1243 (review round): the Limits tile's reads (another bot, throttle, offline, a cold gateway and its
// follow-up), what the tile says at each size and in each state, the standalone sheet, the one-time rename of saved
// tiles, and the one-sheet rule for every route to Usage & Limits. No network.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

nonisolated private func json(_ text: String) -> JSONValue {
    try! JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
}

private let now = ISO8601DateFormatter().date(from: "2026-12-13T12:00:00Z")!

/// A bot on Anthropic with a session (60% left) and a weekly allowance (90% left), and Nous with a day gauge (56% left).
nonisolated private func settled(provider: String = "anthropic") -> JSONValue {
    json("""
    {"model": "claude-sonnet-5-5", "provider": "\(provider)", "providers": [
      {"slug": "anthropic", "name": "Anthropic", "authenticated": true, "models": ["claude-sonnet-5-5"],
       "usage": {"windows": [{"label": "Session", "used_percent": 40, "resets_at": "2099-01-01T16:00:00+00:00"},
                             {"label": "Weekly", "used_percent": 10, "resets_at": "2099-01-05T12:00:00+00:00"}]}},
      {"slug": "nous", "name": "Nous Portal", "authenticated": true, "models": ["hermes-5"],
       "plan_usage": {"kind": "window", "plan": "Plus", "gauges": [{"label": "day", "left_fraction": 0.56, "style": "bar"}]}}
    ]}
    """)
}

/// The same bot while the gateway is still asking Anthropic: signed in, with models, and no usage yet.
nonisolated private func cold() -> JSONValue {
    json("""
    {"model": "claude-sonnet-5-5", "provider": "anthropic", "providers": [
      {"slug": "anthropic", "name": "Anthropic", "authenticated": true, "models": ["claude-sonnet-5-5"]},
      {"slug": "nous", "name": "Nous Portal", "authenticated": true, "models": ["hermes-5"],
       "plan_usage": {"kind": "window", "plan": "Plus", "gauges": [{"label": "day", "left_fraction": 0.56, "style": "bar"}]}}
    ]}
    """)
}

/// Another bot, on DeepSeek's cousin: 20% of its weekly allowance left.
nonisolated private func otherBot() -> JSONValue {
    json("""
    {"model": "kimi", "provider": "moonshot", "providers": [
      {"slug": "moonshot", "name": "Moonshot", "authenticated": true, "models": ["kimi"],
       "usage": {"windows": [{"label": "Weekly", "used_percent": 80, "resets_at": "2099-01-05T12:00:00+00:00"}]}}
    ]}
    """)
}

// MARK: - What a glance is made of

@Suite("Usage & Limits · the tile's words and sizes")
struct LimitsTileWordsTests {
    private func glances(_ options: JSONValue, provider: String = "anthropic", settled: Bool = true) -> [UsageGlance] {
        UsageGlances.all(ModelOptions(json: options), provider: provider, settled: settled, now: now)
    }

    @Test func everyAllowanceOfTheBotsProviderTightestFirst() {
        let all = glances(settled())
        #expect(all.map(\.title) == ["Session", "Weekly"])
        #expect(all.map(\.left) == [0.6, 0.9])
        #expect(UsageGlances.tightest(ModelOptions(json: settled()), provider: "anthropic", now: now) == all.first)
    }

    @Test func aColdProviderNeverShowsAnotherPlansNumbersAsTheBots() {
        let options = ModelOptions(json: cold())
        #expect(UsageGlances.isPending(options, provider: "anthropic"))
        #expect(glances(cold(), settled: false).isEmpty)
        // Once the follow-up has been asked the tile settles: another plan may stand in, as the sheet does.
        #expect(glances(cold(), settled: true).map(\.provider) == ["Nous"])
    }

    @Test func aProviderThatReportsIsNotPending() {
        #expect(!UsageGlances.isPending(ModelOptions(json: settled()), provider: "anthropic"))
        #expect(!UsageGlances.isPending(nil, provider: "anthropic"))
    }

    @Test func howManyAllowancesEachSizeShows() {
        #expect(LimitsTileWords.allowances(for: .small) == 1 && LimitsTileWords.allowances(for: .mini) == 1)
        #expect(LimitsTileWords.allowances(for: .wide) == 4 && LimitsTileWords.allowances(for: .banner) == 4)
        #expect(LimitsTileWords.allowances(for: .tallCard) == 5 && LimitsTileWords.allowances(for: .large) == 6 && LimitsTileWords.allowances(for: .extraLarge) == 8)
    }

    @Test func eachSizeHasItsOwnLayout() {
        #expect(LimitsTileLayout.of(.small, count: 4) == .single && LimitsTileLayout.of(.mini, count: 4) == .single)
        #expect(LimitsTileLayout.of(.wide, count: 4) == .split)
        #expect(LimitsTileLayout.of(.wide, count: 1) == .single)   // nothing to put on the right
        #expect(LimitsTileLayout.of(.tallCard, count: 4) == .stack)
        #expect(LimitsTileLayout.of(.banner, count: 4) == .strip)
        #expect(LimitsTileLayout.of(.large, count: 4) == .grid(columns: 2) && LimitsTileLayout.of(.large, count: 6) == .grid(columns: 2))
        #expect(LimitsTileLayout.of(.extraLarge, count: 4) == .grid(columns: 2))
        #expect(LimitsTileLayout.of(.extraLarge, count: 6) == .grid(columns: 3))
        #expect(LimitsTileLayout.of(.extraLarge, count: 8) == .grid(columns: 4))
        #expect(LimitsTileLayout.namesBot(.large) && LimitsTileLayout.namesBot(.extraLarge) && !LimitsTileLayout.namesBot(.wide))
    }

    @Test func gridRowsKeepTheOrderAndTheLastMayBeShort() {
        #expect(LimitsTileLayout.rows([1, 2, 3, 4, 5], columns: 2) == [[1, 2], [3, 4], [5]])
        #expect(LimitsTileLayout.rows([1, 2], columns: 3) == [[1, 2]])
        #expect(LimitsTileLayout.rows([Int](), columns: 2).isEmpty)
        #expect(LimitsTileLayout.rows([1, 2, 3], columns: 0) == [[1], [2], [3]])
    }

    @Test func fewAllowancesGetBiggerFiguresSoNoGapIsLeft() {
        #expect(LimitsTileLayout.bigFigures(count: 2, size: .tallCard) && !LimitsTileLayout.bigFigures(count: 4, size: .tallCard))
        #expect(!LimitsTileLayout.bigFigures(count: 5, size: .tallCard))
        #expect(LimitsTileLayout.bigFigures(count: 4, size: .large) && !LimitsTileLayout.bigFigures(count: 6, size: .large))
        #expect(!LimitsTileLayout.bigFigures(count: 1, size: .small))
    }

    @Test func aRowsResetIsShortAndGoneWhenPassed() {
        let utc = { () -> Calendar in var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
        let us = Locale(identifier: "en_US")
        func short(_ iso: String?) -> String? {
            UsageGlance(title: "Weekly", left: 0.4, resetsAt: iso.flatMap { ISO8601DateFormatter().date(from: $0) }, provider: "Claude", level: .fine)
                .shortReset(now: now, calendar: utc, locale: us)
        }
        #expect(short("2026-12-13T19:00:00Z") == "7 PM")          // later today, on the hour
        #expect(short("2026-12-13T19:26:00Z") == "7:26 PM")       // later today, with minutes
        #expect(short("2026-12-18T18:00:00Z")?.hasSuffix("6 PM") == true)   // this week: the weekday first
        #expect(short("2026-12-30T18:00:00Z") == "Dec 30")        // further off: the date
        #expect(short("2026-12-13T11:00:00Z") == nil)             // passed
        #expect(short(nil) == nil)
    }

    @Test func voiceOverHearsEachStateAndTheProviderWithTheNumbers() {
        let have = glances(settled())
        func said(_ list: [UsageGlance], size: QuickTileSize = .small, dimmed: Bool = false, loading: Bool = false, online: Bool = true) -> String {
            LimitsTileWords.spoken(glances: list, size: size, dimmed: dimmed, loading: loading, online: online, now: now,
                                   calendar: .init(identifier: .gregorian), locale: Locale(identifier: "en_US"))
        }
        #expect(said([], loading: true) == "Checking your plans")
        #expect(said([], online: false) == "Offline")
        #expect(said([]) == "No limits reported")
        #expect(said(have, dimmed: true) == "Not on this gateway")
        #expect(said(have).hasPrefix("Claude. Session 60% left"))
        #expect(!said(have).contains("Weekly"))
        #expect(said(have, size: .wide).contains("Weekly 90% left"))
    }
}

// MARK: - The standalone sheet

@MainActor @Suite("Usage & Limits · the sheet opened for a bot", .serialized)
struct StandaloneLimitsSheetTests {
    private func openRouter() -> ModelOptions {
        ModelOptions(json: json("""
        {"model": "kimi", "provider": "openrouter", "providers": [
          {"slug": "openrouter", "name": "OpenRouter", "authenticated": true, "models": ["kimi"]}]}
        """))
    }

    @Test func aBalanceThatNeedsAChatSaysSoInTheRightWords() {
        let options = openRouter()
        let blocks = UsageLimitsModel.blocks(options, currentProvider: "openrouter", now: now)
        func note(standalone: Bool) -> String? {
            UsageLimitsModel.balanceRows(options, blocks: blocks, currentProvider: "openrouter", report: .notAsked, billing: .notAsked,
                                         offline: false, standalone: standalone).first?.note
        }
        #expect(note(standalone: false) == "Shows once this chat has started")
        #expect(note(standalone: true) == "Shows in a chat with this bot")
    }

    /// The bot menu: opposite the close button (leading on a phone, trailing on the Mac).
    private func switcher(_ page: MorePageController<UsageLimitsView>) -> UIBarButtonItem? {
        #if targetEnvironment(macCatalyst)
        page.navigationItem.leftBarButtonItem
        #else
        page.navigationItem.rightBarButtonItem
        #endif
    }

    private func page(bot: String = "Otto", bots: [(id: String, name: String)] = []) throws
        -> (page: MorePageController<UsageLimitsView>, model: UsageLimitsPageModel, client: FakeGatewayClient) {
        let client = FakeGatewayClient()
        client.onCall { method, _ in method == "model.options" ? settled() : .object([:]) }
        let account = GatewayAccount(id: "standalone-\(UUID().uuidString)", baseURL: URL(string: "http://127.0.0.1:9731")!,
                                     kind: .password, username: "tester", label: "fixture")
        let chat = LiveChatSession(client: client, account: account, profile: "default", storedSessionId: nil, title: bot, head: nil,
                                   cache: makeTempCache(), resolveSessionId: nil)
        chat.connection = .ready
        let menu = ModelMenuContext(chat: chat, prefs: ModelPrefs(accountId: account.id))
        let sheet = UsageLimitsSheet.make(context: menu, chat: chat, standalone: true, bot: bot, bots: bots) { _ in }
        let page = try #require(sheet.viewControllers.first as? MorePageController<UsageLimitsView>)
        let model = try #require(page.retained.compactMap { $0 as? UsageLimitsPageModel }.first)
        return (page, model, client)
    }

    @Test func itNamesTheBotAndLeavesOutWhatNeedsAChat() async throws {
        let (page, model, _) = try page()
        #expect(model.standalone && model.botName == "Otto")
        await model.reload()
        #expect(model.blocks.first?.current == true)
        model.showFreshness()
        #expect(page.navigationItem.subtitle?.hasPrefix("Otto") == true)
        // No chat rows, and the headline block says "This Bot" (the badge's word is the model's `standalone`).
        #expect(model.chatRows.isEmpty)
    }

    @Test func severalBotsGetASwitcherInTheBarAndOneBotDoesNot() throws {
        let one = try page()
        #expect(switcher(one.page) == nil)
        #expect(one.page.navigationItem.leftBarButtonItem?.accessibilityIdentifier == "sheet.close", "the close button stays")
        let several = try page(bots: [(id: "default", name: "Otto"), (id: "ivy", name: "Ivy")])
        let item = try #require(switcher(several.page))
        #expect(item.accessibilityIdentifier == "usage.bot")
        #expect(item.menu?.children.count == 2)
    }

    @Test func aChatsOwnSheetIsNotStandalone() throws {
        let client = FakeGatewayClient()
        let account = GatewayAccount(id: "chat-\(UUID().uuidString)", baseURL: URL(string: "http://127.0.0.1:9732")!,
                                     kind: .password, username: "tester", label: "fixture")
        let chat = LiveChatSession(client: client, account: account, profile: "default", storedSessionId: nil, title: "Chat", head: nil,
                                   cache: makeTempCache(), resolveSessionId: nil)
        let menu = ModelMenuContext(chat: chat, prefs: ModelPrefs(accountId: account.id))
        let page = try #require(UsageLimitsSheet.make(context: menu, chat: chat).viewControllers.first as? MorePageController<UsageLimitsView>)
        let model = try #require(page.retained.compactMap { $0 as? UsageLimitsPageModel }.first)
        #expect(!model.standalone && model.botName == nil)
        #expect(switcher(page) == nil)
    }
}

// MARK: - The tile's reads

@MainActor @Suite("Usage & Limits · the Limits tile's reads", .serialized)
struct LimitsTileLoadTests {
    final class Gateway {
        let client = FakeGatewayClient()
        var online = true
        let account = "limits-\(UUID().uuidString)"
        /// The answers to `model.options`, in turn, per profile (the last one repeats); an `nil` answer is a failure.
        var answers: [String: [JSONValue?]] = [:]
        private var asked: [String: Int] = [:]

        init() {
            let state = self
            client.onCall { method, params in
                guard method == "model.options" else { return .object([:]) }
                let profile = params["profile"]?.string ?? ""
                return try await MainActor.run {
                    let list = state.answers[profile] ?? []
                    let index = min(state.asked[profile, default: 0], max(0, list.count - 1))
                    state.asked[profile, default: 0] += 1
                    guard index < list.count, let answer = list[index] else { throw RPCError(code: -32000, message: "unreachable") }
                    return answer
                }
            }
        }

        func source(_ profile: String) -> FavoritesLiveModel.LimitsSource {
            FavoritesLiveModel.LimitsSource(account: account, profile: profile, client: client, isOnline: { [unowned self] in online })
        }

        var reads: Int { client.calls("model.options").count }
    }

    @Test func aReadFillsTheTileAndAsksForTheBotItIsFor() async {
        let gateway = Gateway()
        gateway.answers["ivy"] = [settled()]
        let model = FavoritesLiveModel()
        await model.loadLimits(force: false, source: gateway.source("ivy"))
        #expect(model.limitsGlance?.title == "Session" && model.limitsGlance?.left == 0.6)
        #expect(model.limitsGlances.count == 2 && model.limitsRead && !model.limitsLoading)
        #expect(model.limitsProfile == "ivy")
        #expect(gateway.client.calls("model.options").first?.params == ["profile": "ivy", "explicit_only": true])
    }

    @Test func anotherBotClearsTheOldNumbersAtOnceAndReadsAgain() async {
        let gateway = Gateway()
        gateway.answers[""] = [settled()]
        gateway.answers["wren"] = [nil, otherBot()]
        let model = FavoritesLiveModel()
        await model.loadLimits(force: false, source: gateway.source(""))
        #expect(model.limitsGlance?.provider == "Claude")
        // The most recent chat is another bot's now; its read fails: the first bot's numbers must not stay up under it.
        await model.loadLimits(force: false, source: gateway.source("wren"))
        #expect(model.limitsProfile == "wren")
        #expect(model.limitsGlances.isEmpty, "the first bot's allowance is not the second's")
        // Not throttled by the first bot's read: the next one asks again and shows the second bot's own.
        await model.loadLimits(force: false, source: gateway.source("wren"))
        #expect(model.limitsGlance?.provider == "Moonshot" && abs((model.limitsGlance?.left ?? 0) - 0.2) < 0.001)
        #expect(gateway.reads == 3)
    }

    @Test func aReadWithinFiveMinutesIsNotAskedAgainUnlessForced() async {
        let gateway = Gateway()
        gateway.answers[""] = [settled()]
        let model = FavoritesLiveModel()
        await model.loadLimits(force: false, source: gateway.source(""))
        await model.loadLimits(force: false, source: gateway.source(""))
        #expect(gateway.reads == 1)
        await model.loadLimits(force: true, source: gateway.source(""))
        #expect(gateway.reads == 2)
    }

    @Test func offlineAsksNothingAndShowsNothingInvented() async {
        let gateway = Gateway()
        gateway.answers[""] = [settled()]
        gateway.online = false
        let model = FavoritesLiveModel()
        await model.loadLimits(force: true, source: gateway.source(""))
        #expect(gateway.reads == 0 && model.limitsGlances.isEmpty && !model.limitsLoading)
        // Back online: it reads.
        gateway.online = true
        await model.loadLimits(force: false, source: gateway.source(""))
        #expect(gateway.reads == 1 && model.limitsGlance != nil)
        // Offline again: what was read stays.
        gateway.online = false
        await model.loadLimits(force: true, source: gateway.source(""))
        #expect(gateway.reads == 1 && model.limitsGlance != nil)
    }

    @Test func aCatalogThatArrivesWhileTheReadFailsStillShows() async {
        let gateway = Gateway()
        let model = FavoritesLiveModel()
        let source = gateway.source("ivy")
        let key = ModelCatalogCache.Key(account: source.account, profile: "ivy", scope: "global")
        // The gateway cannot answer the tile's read, but a chat's catalog lands in the cache meanwhile (nothing was there
        // when the read began): the tile must not stay empty behind a spinner, or "Offline", with numbers at hand.
        gateway.client.onCall { _, _ in
            await MainActor.run { ModelCatalogCache.shared.store(ModelOptions(json: settled()), for: key) }
            throw RPCError(code: -32000, message: "unreachable")
        }
        await model.loadLimits(force: false, source: source)
        #expect(model.limitsGlance?.title == "Session" && model.limitsRead && !model.limitsLoading)
    }

    @Test func aColdGatewayShowsNoWrongPlanThenOneFollowUpFillsItIn() async {
        let gateway = Gateway()
        gateway.answers[""] = [cold(), settled()]
        let model = FavoritesLiveModel()
        await model.loadLimits(force: false, source: gateway.source(""), followUpAfter: .milliseconds(20))
        #expect(model.limitsGlances.isEmpty, "Nous reports, but the bot is on Anthropic, which is still being asked")
        #expect(model.limitsLoading, "the tile is still checking, not 'No limits reported'")
        #expect(model.limitsFollowUp != nil)
        await model.limitsFollowUp?.value
        #expect(model.limitsGlance?.provider == "Claude" && model.limitsGlance?.left == 0.6)
        #expect(!model.limitsLoading && model.limitsFollowUp == nil)
        #expect(gateway.reads == 2)
    }

    @Test func aProviderThatStaysColdSettlesOnceTheFollowUpHasAnswered() async {
        let gateway = Gateway()
        gateway.answers[""] = [cold()]
        let model = FavoritesLiveModel()
        await model.loadLimits(force: false, source: gateway.source(""), followUpAfter: .milliseconds(20))
        await model.limitsFollowUp?.value
        #expect(gateway.reads == 2, "one follow-up, not a loop")
        #expect(model.limitsGlance?.provider == "Nous", "after the one re-read another plan may stand in")
        #expect(!model.limitsLoading)
    }

    @Test func aColdAnswerAfterASettledOneKeepsTheNumbersOnScreen() async {
        let gateway = Gateway()
        gateway.answers[""] = [settled(), cold(), cold()]
        let model = FavoritesLiveModel()
        await model.loadLimits(force: false, source: gateway.source(""))
        await model.loadLimits(force: true, source: gateway.source(""), followUpAfter: .milliseconds(20))
        #expect(model.limitsGlance?.title == "Session" && model.limitsGlance?.provider == "Claude", "held against the last settled read")
        await model.limitsFollowUp?.value
        #expect(model.limitsGlance?.provider == "Claude")
    }

    @Test func aFollowUpForABotThatIsNoLongerShownIsDropped() async {
        let gateway = Gateway()
        gateway.answers[""] = [cold()]
        gateway.answers["wren"] = [otherBot()]
        let model = FavoritesLiveModel()
        await model.loadLimits(force: false, source: gateway.source(""), followUpAfter: .milliseconds(200))
        await model.loadLimits(force: false, source: gateway.source("wren"))
        #expect(model.limitsGlance?.provider == "Moonshot")
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.limitsGlance?.provider == "Moonshot" && model.limitsProfile == "wren")
        #expect(gateway.reads == 2, "the first bot's follow-up never asked")
    }
}

// MARK: - One sheet from every route

@MainActor @Suite("Usage & Limits · one sheet from every route", .serialized)
struct LimitsRouteTests {
    private func context() -> MorePages.Context {
        let services = FakeAppServices()
        let client = FakeGatewayClient()
        return MorePages.Context(services: services, pages: services, client: client, account: client.account,
                                 makeChat: { _ in UIViewController() })
    }

    @Test func openingTheRowsPageAsARoutinesOpenPageStepDoesOpensExactlyOneSheet() {
        let saved = UsageLimitsLauncher.opener
        defer { UsageLimitsLauncher.opener = saved }
        var opened = 0
        UsageLimitsLauncher.opener = { _, _, _ in opened += 1 }
        #expect(QuickActionsRouter.openPage("usage-limits", root: nil, context: context()))
        #expect(opened == 1)
        // The row's page factory makes no page, so nothing else can open a second sheet.
        MorePages.install()
        #expect(MorePages.factories["usage-limits"]?(context()) == nil)
        #expect(opened == 1)
    }

    @Test func noSheetOnAGatewayWithoutPlanUsage() {
        let saved = UsageLimitsLauncher.opener
        defer { UsageLimitsLauncher.opener = saved }
        var opened = 0
        UsageLimitsLauncher.opener = { _, _, _ in opened += 1 }
        let client = FakeGatewayClient()
        let account = GatewayAccount(id: "oc", baseURL: URL(string: "http://127.0.0.1:9733")!, kind: .openclaw, username: nil, label: "oc")
        let services = FakeAppServices()
        let openClaw = MorePages.Context(services: services, pages: services, client: client, account: account, makeChat: { _ in UIViewController() })
        #expect(!QuickActionsRouter.openPage("usage-limits", root: nil, context: openClaw))
        #expect(opened == 0)
    }

    @Test func otherPagesStillNeedARoot() {
        #expect(!QuickActionsRouter.openPage("usage", root: nil, context: context()))
    }
}

// MARK: - Saved tiles follow the rename, once

@Suite("Usage & Limits · saved Usage tiles follow the rename", .serialized)
struct TokenUsageSavedTilesTests {
    private func defaults() -> UserDefaults {
        let name = "usage-rename-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func pageTile(_ name: String, page: String = "usage", pageName: String? = nil) -> QuickTile {
        var tile = QuickTile(kind: .page, name: name)
        tile.page = page
        tile.pageName = pageName ?? name
        return tile
    }

    @Test func aPageTileSavedWithTheOldDefaultNameIsRenamedOnceAndOthersStay() {
        let defaults = defaults()
        var routine = QuickTile(kind: .routine, name: "Morning")
        routine.steps = [QuickRoutineStep(kind: .openPage, page: "usage", pageName: "Usage"),
                         QuickRoutineStep(kind: .openPage, page: "tasks", pageName: "Usage")]
        let list = QuickTileList(tiles: [pageTile("Usage"), pageTile("Spend"), pageTile("Usage", page: "files"), routine], seeded: true)
        _ = QuickTileStore.save(list, defaults, notifySync: false)
        let loaded = QuickTileStore.load(defaults)
        #expect(loaded.tiles.map(\.name) == ["Token Usage", "Spend", "Usage", "Morning"])
        #expect(loaded.tiles[0].pageName == "Token Usage" && loaded.tiles[1].pageName == "Spend" && loaded.tiles[2].pageName == "Usage")
        #expect(loaded.tiles[3].steps?.map { $0.pageName } == ["Token Usage", "Usage"], "only the step that opens the usage page")
        #expect(loaded.tiles[0].page == "usage", "the id is untouched")
        // Stored: the next load reads the same, and a name chosen afterwards is not taken back.
        var again = QuickTileStore.load(defaults)
        again.tiles[1].name = "Usage"
        _ = QuickTileStore.save(again, defaults, notifySync: false)
        #expect(QuickTileStore.load(defaults).tiles[1].name == "Usage")
    }

    @Test func theRenameIsPureAndIdempotent() {
        let list = QuickTileList(tiles: [pageTile("Usage")], seeded: true)
        let once = QuickTileStore.renamingUsagePage(list)
        #expect(once.tiles[0].name == "Token Usage")
        #expect(QuickTileStore.renamingUsagePage(once) == once)
    }
}
