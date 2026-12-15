import Foundation
import Testing
@testable import HermesHQNative

/// [usage-bars] Issue #1242: Settings › Appearance › Usage Bars. Show Left (the default) draws what is left and drains;
/// Show Used draws what is used and fills. The mapping from an allowance's `left` to the bar, the words, the pace tick
/// and the sidebar's strings is `UsageBarDirection`; the colours stay by what is left.
@Suite(.serialized) struct UsageBarDirectionTests {
    private func gauge(_ left: Double) -> UsageGauge { UsageGauge(id: "g", title: "Weekly", left: left, reset: "resets in 2d") }

    @Test func showLeftIsTheDefaultAndAnUnknownValueReadsAsIt() {
        #expect(UsageBarDirection.stored(nil) == .left)
        #expect(UsageBarDirection.stored("sideways") == .left)
        #expect(UsageBarDirection.stored("used") == .used)
        #expect(UsageBarDirection.allCases.map(\.title) == ["Show Left", "Show Used"])
    }

    @Test func theBarIsWhatIsLeftOrWhatIsUsed() {
        #expect(UsageBarDirection.left.fill(left: 0.84) == 0.84)
        #expect(abs(UsageBarDirection.used.fill(left: 0.84) - 0.16) < 1e-9)
        #expect(UsageBarDirection.left.fill(left: 0) == 0)
        #expect(UsageBarDirection.used.fill(left: 0) == 1)
        #expect(UsageBarDirection.left.fill(left: 1) == 1)
        #expect(UsageBarDirection.used.fill(left: 1) == 0)
    }

    @Test func outOfRangeOrBrokenNumbersAreHeldInsideTheBar() {
        #expect(UsageBarDirection.left.fill(left: 1.4) == 1)
        #expect(UsageBarDirection.left.fill(left: -0.2) == 0)
        #expect(UsageBarDirection.used.fill(left: 1.4) == 0)
        #expect(UsageBarDirection.used.fill(left: -0.2) == 1)
        #expect(UsageBarDirection.used.fill(left: .nan) == 1)
        #expect(UsageBarDirection.left.percent(left: .nan) == "0%")
    }

    @Test func theLabelFollowsTheChoice() {
        #expect(UsageBarDirection.left.text(left: 0.84) == "84% left")
        #expect(UsageBarDirection.used.text(left: 0.84) == "16% used")
        #expect(UsageBarDirection.left.percent(left: 0.84) == "84%")
        #expect(UsageBarDirection.used.percent(left: 0.84) == "16%")
        #expect(UsageBarDirection.left.word == "left" && UsageBarDirection.used.word == "used")
    }

    @Test func leftAndUsedAlwaysAddUpToAHundred() {
        for step in 0...1000 {
            let left = Double(step) / 1000
            let a = Int(UsageBarDirection.left.percent(left: left).dropLast())!
            let b = Int(UsageBarDirection.used.percent(left: left).dropLast())!
            #expect(a + b == 100, "left \(left)")
        }
        // 84.5 % rounds up for left; used is the rest, not a second rounding (which would say 16 and add up to 101).
        #expect(UsageBarDirection.left.percent(left: 0.845) == "85%")
        #expect(UsageBarDirection.used.percent(left: 0.845) == "15%")
    }

    @Test func theEvenPaceTickMirrorsWithTheBar() {
        // A window 30 % gone: an even pace has 70 % left (tick at 70 % from the edge while the bar drains) and 30 % used.
        #expect(abs(UsageBarDirection.left.marker(elapsed: 0.3) - 0.7) < 1e-9)
        #expect(UsageBarDirection.used.marker(elapsed: 0.3) == 0.3)
        // An allowance with 50 % left has used more than an even pace (30 %) by now: its bar ends short of the tick when
        // draining and past it when filling, so burning faster than an even pace reads the same in both.
        let leftBehind = UsageBarDirection.left.fill(left: 0.5) < UsageBarDirection.left.marker(elapsed: 0.3)
        let usedAhead = UsageBarDirection.used.fill(left: 0.5) > UsageBarDirection.used.marker(elapsed: 0.3)
        #expect(leftBehind && usedAhead)
    }

    @Test func theWarningColoursStayByWhatIsLeft() {
        // The colour is chosen from `left` alone (`SidebarUsage.level(left:)`), never from the bar's width, so a nearly
        // full Show Used bar is the red one and the same allowance is the same colour in both modes.
        #expect(SidebarUsage.level(left: 0.05) == .low)
        #expect(SidebarUsage.level(left: 0.0999) == .low && SidebarUsage.level(left: 0.1) == .warning)
        #expect(SidebarUsage.level(left: 0.2499) == .warning && SidebarUsage.level(left: 0.25) == .fine)
        #expect(SidebarUsage.level(left: 0.6) == .fine)
        for left in stride(from: 0.0, through: 1.0, by: 0.05) {
            #expect(SidebarUsage.level(gauge(left)) == SidebarUsage.level(left: left), "left \(left)")
            #expect(gauge(left).low == (SidebarUsage.level(left: left) == .low))
            #expect(gauge(left).warning == (SidebarUsage.level(left: left) != .fine))
        }
        #expect(UsageBarDirection.used.fill(left: 0.05) > 0.9, "the red bar is the nearly full one in Show Used")
        #expect(UsageBarDirection.left.fill(left: 0.05) < 0.1, "and the nearly empty one in Show Left")
    }

    @Test func aGaugeSaysItInTheChosenWords() {
        #expect(gauge(0.62).text(.left) == "62% left")
        #expect(gauge(0.62).detail(.left) == "62% left · resets in 2d")
        #expect(gauge(0.62).text(.used) == "38% used")
        #expect(gauge(0.62).detail(.used) == "38% used · resets in 2d")
    }

    @Test func theSidebarsFiguresFollowTheChoice() {
        let row = SidebarUsageRow(id: "a", title: "Claude", accountCount: 1, gauges: [gauge(0.62)], note: nil, all: [gauge(0.62), gauge(0.24)])
        #expect(SidebarUsage.figure(gauge(0.62), .left) == "62%")
        #expect(SidebarUsage.figure(gauge(0.62), .used) == "38%")
        #expect(row.ringText(.left) == "24%")
        #expect(row.ringText(.used) == "76%", "the ring's figure is the tightest allowance, as used")
        #expect(SidebarUsage.spoken(row, .left).contains("62% left"))
        #expect(SidebarUsage.spoken(row, .used).contains("38% used") && !SidebarUsage.spoken(row, .used).contains("left"))
        #expect(SidebarUsage.tip(row, .used).contains("Weekly: 38% used · resets in 2d"))
        #expect(SidebarUsage.tip(row, .left).contains("Weekly: 62% left"))
        let noted = SidebarUsageRow(id: "b", title: "Other", accountCount: 1, gauges: [], note: "Rate limited · back in 2h", all: [])
        #expect(noted.ringText(.used) == "!")
    }

    @Test func theFoldedRingDrawsWhatTheChoiceSaysAndNothingForARateLimit() {
        let row = SidebarUsageRow(id: "a", title: "Claude", accountCount: 1, gauges: [gauge(0.62)], note: nil, all: [gauge(0.62), gauge(0.24)])
        #expect(row.ringFill(.left) == 0.24)
        #expect(abs(row.ringFill(.used) - 0.76) < 1e-9)
        // Rate limited with no number: "!" and an empty ring in both modes. Show Used must not paint a full orange ring,
        // which would claim the plan is used up to a figure nobody sent.
        let noted = SidebarUsageRow(id: "b", title: "Other", accountCount: 1, gauges: [], note: "Rate limited · back in 2h", all: [])
        #expect(noted.ringFill(.left) == 0 && noted.ringFill(.used) == 0)
        // An allowance with nothing used draws nothing in Show Used, nothing left draws nothing in Show Left.
        let fresh = SidebarUsageRow(id: "c", title: "Fresh", accountCount: 1, gauges: [gauge(1)], note: nil, all: [gauge(1)])
        #expect(fresh.ringFill(.used) == 0 && fresh.ringFill(.left) == 1)
    }

    @Test func theMenuSubtitleAndPlanTileFollowTheChoice() throws {
        // The ⋯ row's subtitle, built from the gateway's catalog by the real function, in both directions.
        let options = ModelOptions(json: [
            "providers": [["slug": "anthropic", "name": "Anthropic", "models": ["opus"], "authenticated": true,
                           "usage": ["windows": [["label": "Weekly", "used_percent": 38.0]]]]],
        ])
        let now = Date()
        let subtitleLeft = try #require(UsageLimitsModel.menuSubtitle(options, provider: "anthropic", now: now, direction: .left))
        let subtitleUsed = try #require(UsageLimitsModel.menuSubtitle(options, provider: "anthropic", now: now, direction: .used))
        #expect(subtitleLeft == "Weekly · 62% left")
        #expect(subtitleUsed == "Weekly · 38% used")
        // The Plan tile reads the figure over the window either way.
        let left = ModelPanelModel.planFact(subtitleLeft)
        #expect(left.value == "62% left" && left.caption == "Weekly" && left.spoken == "Weekly · 62% left")
        let used = ModelPanelModel.planFact(subtitleUsed)
        #expect(used.value == "38% used" && used.caption == "Weekly" && used.spoken == "Weekly · 38% used")
        let parts = ModelPanelModel.factParts([used])
        #expect(parts.first?.figure == "38%" && parts.first?.words == " weekly used")
        // A limit that isn't an allowance still reads as before.
        let limited = ModelPanelModel.planFact("Rate limited · back in 2h")
        #expect(limited.value == "Rate limited" && limited.caption == "Back in 2h")
    }

    @Test func theMacFactsLineAndPlusMenuNameThePlansWindowInShowUsed() {
        // Next to the context's own "18% used" the plan's share would read the same: it names its window instead.
        let context = ModelPanelState.Fact(title: "Context used", value: "18%", caption: "Context")
        let price = ModelPanelModel.priceFact("Included")
        let usedPlan = ModelPanelModel.planFact("Weekly · 38% used")
        let line = ModelPanelModel.factParts([context, price, usedPlan]).map { $0.figure + $0.words }
        #expect(line.first == "18% used" && line.last == "38% weekly used", "\(line)")
        #expect(Set(line).count == line.count)
        #expect(ModelPanelModel.factParts([usedPlan]).first?.spoken == "Weekly · 38% used", "VoiceOver keeps the whole sentence")
        // The + menu's subtitle reads the same phrase.
        #expect(ModelPanelModel.planSummary(usedPlan) == "38% weekly used")
        #expect(ModelPanelModel.planSummary(ModelPanelModel.planFact("Weekly · 62% left")) == "62% left", "Show Left is as it was")
        #expect(ModelPanelModel.planSummary(ModelPanelModel.planFact("Opus week · 10% used")) == "10% opus week used")
        #expect(ModelPanelModel.planSummary(ModelPanelModel.planFact("Rate limited · back in 2h")) == "Rate limited")
        #expect(ModelPanelModel.factParts([ModelPanelModel.planFact("Weekly · 62% left")]).first.map { $0.figure + $0.words } == "62% left")
    }

    @Test func theOpenClawQuotaWindowsFollowTheChoice() {
        let window = OpenClawProviderQuotaWindow(id: "w", label: "Weekly", usedPercent: 38, resetAt: nil)
        #expect(UsageBarDirection.left.text(left: window.leftFraction) == "62% left")
        #expect(UsageBarDirection.used.text(left: window.leftFraction) == "38% used")
        #expect(abs(UsageBarDirection.left.fill(left: window.leftFraction) - 0.62) < 1e-9)
        #expect(abs(UsageBarDirection.used.fill(left: window.leftFraction) - 0.38) < 1e-9)
        // A used-up window is red in both modes (nothing left), a fresh one is neither.
        let spent = OpenClawProviderQuotaWindow(id: "s", label: "Daily", usedPercent: 96, resetAt: nil)
        #expect(SidebarUsage.level(left: spent.leftFraction) == .low)
        #expect(SidebarUsage.level(left: window.leftFraction) == .fine)
        #expect(UsageBarDirection.used.fill(left: OpenClawProviderQuotaWindow(id: "f", label: "Daily", usedPercent: 0, resetAt: nil).leftFraction) == 0, "nothing used draws nothing")
    }

    @Test func aMoneyAllowanceReadsInTheChosenWords() {
        #expect(UsageBarDirection.left.amountLine(remaining: "$7.50", spent: "$2.50", total: "$10.00", left: 0.75) == "$7.50 of $10.00 left")
        // Show Used says what was spent when the gateway sent it, the share only as a fallback.
        #expect(UsageBarDirection.used.amountLine(remaining: "$7.50", spent: "$2.50", total: "$10.00", left: 0.75) == "$2.50 of $10.00 used")
        #expect(UsageBarDirection.used.amountLine(remaining: "$7.50", spent: nil, total: "$10.00", left: 0.75) == "25% of $10.00 used")
        #expect(UsageBarDirection.used.amountLine(remaining: nil, spent: nil, total: nil, left: 0.75) == "25% used")
        #expect(UsageBarDirection.used.amountLine(remaining: nil, spent: "$2.50", total: nil, left: 0.75) == "25% used")
        #expect(UsageBarDirection.left.amountLine(remaining: nil, spent: nil, total: nil, left: 0.75) == " of  left", "as the page always read")
    }

    @Test func theChoiceIsStoredAndSyncs() {
        #expect(SyncedSettingKeys.settings.contains(UsageBarDirection.key))
        let saved = UserDefaults.standard.object(forKey: UsageBarDirection.key)
        defer {
            if let saved { UserDefaults.standard.set(saved, forKey: UsageBarDirection.key) } else { UserDefaults.standard.removeObject(forKey: UsageBarDirection.key) }
        }
        UserDefaults.standard.removeObject(forKey: UsageBarDirection.key)
        #expect(UsageBarDirection.chosen == .left)
        UsageBarDirection.chosen = .used
        #expect(UserDefaults.standard.string(forKey: UsageBarDirection.key) == "used")
        #expect(UsageBarDirection.chosen == .used)
        UsageBarDirection.chosen = .left
        #expect(UsageBarDirection.chosen == .left)
    }

    @Test func theSettingIsFoundInSearchAndOnAppearance() {
        func find(_ words: String) -> [SettingsSearchEntry] { SettingsSearch.results(words, in: SettingsSearch.appRows) }
        #expect(find("usage bars").first?.target == .root(AppearanceRows.usageBars))
        #expect(find("show used").first?.label == "Usage Bars")
        #expect(find("allowance").first?.label == "Usage Bars" && find("remaining").first?.label == "Usage Bars")
        // Its words don't outrank a row called by them: "left" finds Swipe Left first.
        #expect(find("left").first?.label == SettingsSearch.swipeLeftLabel, "\(find("left").map(\.label))")
        #expect(AppearanceRows.contains(AppearanceRows.usageBars))
        #expect(SettingsRootModel.category(ofRow: AppearanceRows.usageBars) == .appearance)
    }
}
