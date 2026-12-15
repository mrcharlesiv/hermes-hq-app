import Foundation
import Testing
@testable import HermesHQNative

/// [usage-by-account] The sidebar's plan-usage block lists each login once, however many bots share it; the selected bot
/// only marks its own (`current`), never filters, and a bot or gateway change redraws nothing else.
@MainActor
struct SidebarUsageByAccountTests {
    private func gauge(_ left: Double) -> UsageGauge { UsageGauge(id: "g", title: "Session", left: left, reset: nil, resetsAt: nil) }

    private func block(_ id: String, provider: String, account: String? = nil, left: Double = 0.5) -> UsageBlock {
        UsageBlock(id: id, provider: provider, title: provider, account: account, current: false, gauges: [gauge(left)], notes: [])
    }

    private func scope(_ account: String, _ profile: String, _ blocks: [UsageBlock]) -> SidebarUsage.ScopeBlocks {
        .init(account: account, profile: profile, blocks: blocks)
    }

    private func shape(_ blocks: [UsageBlock]) -> [String] { blocks.map { "\($0.id)|\($0.provider)|\($0.account ?? "")" } }

    // MARK: pure

    @Test func twoBotsSharingOneAccountShowOneBlock() {
        let claude = block("anthropic", provider: "anthropic")
        let shown = SidebarUsage.union([scope("A", "default", [claude]), scope("A", "otto", [claude])], selected: ("A", "otto"))
        #expect(shown.count == 1)
        #expect(SidebarUsage.rows(shown).rows.count == 1)
    }

    @Test func theSameLoginUnderAnotherProviderNameIsStillOne() {
        let a = block("anthropic", provider: "anthropic")
        let b = block("claude", provider: "claude")
        #expect(SidebarUsage.union([scope("A", "", [a]), scope("A", "otto", [b])], selected: nil).count == 1)
    }

    @Test func twoBotsWithDifferentAccountsShowTwoBlocks() {
        let personal = block("anthropic.cl-personal", provider: "anthropic", account: "Personal")
        let work = block("anthropic.cl-work", provider: "anthropic", account: "Work")
        let shown = SidebarUsage.union([scope("A", "default", [personal]), scope("A", "otto", [work])], selected: ("A", "default"))
        #expect(shown.count == 2)
        #expect(shown.filter(\.current).map(\.account) == ["Personal"])   // highlighted, but Work is there too
        #expect(SidebarUsage.rows(shown).rows.first?.accountCount == 2)
    }

    @Test func aBotChangeOrAGatewayChangeMovesOnlyTheHighlight() {
        let scopes = [scope("A", "default", [block("anthropic.cl-personal", provider: "anthropic", account: "Personal")]),
                      scope("A", "otto", [block("anthropic.cl-work", provider: "anthropic", account: "Work")]),
                      scope("B", "default", [block("openai-codex", provider: "openai-codex")])]
        let picks: [(String, String)] = [("A", "default"), ("A", "otto"), ("B", "default"), ("B", "nobody")]
        let all = picks.map { SidebarUsage.union(scopes, selected: $0) }
        for blocks in all { #expect(shape(blocks) == shape(all[0])) }   // same blocks, same order
        #expect(all.map { $0.filter(\.current).map(\.id) } == [["A/anthropic.cl-personal"], ["A/anthropic.cl-work"], ["B/openai-codex"], []])
    }

    @Test func allGatewaysWithTwoDefaultProfilesListsBothGatewaysAccounts() {
        let a = scope("A", "default", [block("anthropic", provider: "anthropic")])
        let b = scope("B", "default", [block("openai-codex", provider: "openai-codex")])
        for selected in ["A", "B"] {
            let shown = SidebarUsage.union([a, b], selected: (selected, "default"))
            #expect(Set(shown.map(\.provider)) == ["anthropic", "openai-codex"])
            #expect(shown.filter(\.current).map(\.provider) == [selected == "A" ? "anthropic" : "openai-codex"])
        }
        // The same provider on both gateways: two logins (identity is per gateway), not one.
        let twin = SidebarUsage.union([scope("A", "default", [block("anthropic", provider: "anthropic")]),
                                       scope("B", "default", [block("anthropic", provider: "anthropic")])], selected: ("B", "default"))
        #expect(twin.count == 2)
        #expect(Set(twin.map(\.id)).count == 2)
        #expect(twin.filter(\.current).count == 1)
    }

    @Test func aBotThatHasNotHeardItsNumbersYetDoesNotBlankTheLogin() {
        var cold = block("anthropic", provider: "anthropic"); cold.gauges = []
        let warm = block("anthropic", provider: "anthropic", left: 0.4)
        #expect(SidebarUsage.union([scope("A", "", [cold]), scope("A", "otto", [warm])], selected: ("A", "")).first?.gauges.count == 1)
        #expect(SidebarUsage.union([scope("A", "", [warm]), scope("A", "otto", [cold])], selected: ("A", "otto")).first?.gauges.count == 1)
    }

    @Test func aSwitchedOffProviderStaysOutAndTheRowsFollowTheHighlight() {
        let blocks = SidebarUsage.union([scope("A", "", [block("anthropic", provider: "anthropic"), block("openai-codex", provider: "openai-codex")])], selected: ("A", ""))
        var prefs = ProviderPrefs()
        prefs.setOff(true, provider: "anthropic")
        #expect(SidebarUsage.shown(blocks, prefs: prefs).map(\.provider) == ["openai-codex"])
        #expect(SidebarUsage.rows(blocks).rows.allSatisfy { $0.isCurrent })
    }

    // MARK: engine, two gateways with two `default` bots

    private func catalog(_ providers: JSONValue...) -> ModelOptions { ModelOptions(json: ["providers": .array(providers)]) }

    private func provider(_ slug: String, accounts: [(String, String, Double)]) -> JSONValue {
        .object(["slug": .string(slug), "name": .string(slug), "authenticated": true, "models": ["m"],
                 "usage": ["accounts": .array(accounts.map { id, label, used in
                     ["id": .string(id), "label": .string(label), "state": "ready",
                      "windows": [["label": "Session", "used_percent": .number(used), "resets_at": "2030-01-01T00:00:00+00:00"]]]
                 })]])
    }

    @Test func theEngineHoldsEveryGatewaysAccountsWhicheverBotIsSelected() async {
        let clock = Date(timeIntervalSince1970: 1_800_000_000)
        var focused = "A"
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { focused }
        engine.sleep = { _ in await Task.yield() }
        engine.scopes = { [("A", ""), ("A", "otto"), ("B", ""), ("B", "juno")] }
        var reads: [String] = []
        engine.fetcherFor = { account in
            { profile in
                reads.append("\(account)/\(profile ?? "default")")
                switch account {
                case "A": return profile == "otto" ? self.catalog(self.provider("anthropic", accounts: [("cl-personal", "Personal", 30)]))
                                                  : self.catalog(self.provider("anthropic", accounts: [("cl-personal", "Personal", 30)]),
                                                                 self.provider("nous", accounts: [("n1", "Nous", 10)]))
                default: return self.catalog(self.provider("openai-codex", accounts: [("cx-1", "Codex", 20)]))
                }
            }
        }
        engine.setProfile("default")   // gateway A, its main bot
        await engine.waitForIdle()
        for _ in 0..<50 { await Task.yield() }
        func titles() -> [String] { engine.rows.rows.map(\.title) }
        let first = engine.blocks.map(\.id)
        #expect(Set(titles()) == ["Claude", "Nous", "Codex"])
        #expect(Set(reads) == ["A/default", "A/otto", "B/default", "B/juno"])
        #expect(engine.rows.rows.first { $0.title == "Claude" }?.accountCount == 1)   // two A bots, one login

        // Another bot of A, then the other gateway's `default` (the same profile name): nothing appears or goes.
        engine.setProfile("otto")
        #expect(engine.blocks.map(\.id) == first)
        focused = "B"
        engine.setProfile("default")
        #expect(engine.blocks.map(\.id) == first)
        #expect(engine.blocks.filter(\.current).map(\.provider) == ["openai-codex"])
        focused = "A"
        engine.setProfile("default")
        #expect(engine.blocks.map(\.id) == first)
        #expect(Set(engine.blocks.filter(\.current).map(\.provider)) == ["anthropic", "nous"])
        #expect(reads.count == 4)   // switching asked the gateways for nothing more
    }

    @Test func twoBotsWithDifferentPlansOfOneProviderStayTwoLogins() {
        let max = block("anthropic.plan", provider: "anthropic", account: "Max")
        let pro = block("anthropic.plan", provider: "anthropic", account: "Pro")
        #expect(SidebarUsage.union([scope("A", "", [max]), scope("A", "otto", [pro])], selected: nil).count == 2)
        #expect(SidebarUsage.union([scope("A", "", [max]), scope("A", "otto", [max])], selected: nil).count == 1)   // one login, two bots
    }

    @Test func aGatewayThatFailsIsNotAskedAgainAtEveryRefresh() async {
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let engine = SidebarUsageEngine()
        engine.now = { clock }
        engine.currentAccount = { "A" }
        engine.sleep = { _ in await Task.yield() }
        engine.scopes = { [("A", ""), ("B", "")] }
        var reads: [String] = []
        engine.fetcherFor = { account in
            { _ in
                reads.append(account)
                if account == "B" { throw URLError(.cannotConnectToHost) }
                return self.catalog(self.provider("anthropic", accounts: [("c", "C", 10)]))
            }
        }
        engine.setProfile("default")
        await engine.waitForIdle()
        for _ in 0..<5 { engine.refresh(reason: .foreground); await engine.waitForIdle() }
        #expect(reads.filter { $0 == "B" }.count == 1)   // focus changes make no traffic to a gateway that just failed
        clock.addTimeInterval(SidebarUsage.sweepRetryAfter + 1)
        engine.refresh(reason: .foreground)
        await engine.waitForIdle()
        #expect(reads.filter { $0 == "B" }.count == 2)   // later, once
        engine.refresh(reason: .manual)
        await engine.waitForIdle()
        #expect(reads.filter { $0 == "B" }.count == 3)   // a click on Refresh always asks
    }

    @Test func eachGatewayKeepsItsOwnSwitchedOffProviders() async {
        let engine = SidebarUsageEngine()
        engine.now = { Date(timeIntervalSince1970: 1_800_000_000) }
        engine.currentAccount = { "A" }
        engine.sleep = { _ in await Task.yield() }
        engine.scopes = { [("A", ""), ("B", "")] }
        engine.fetcherFor = { _ in { _ in self.catalog(self.provider("anthropic", accounts: [("c", "C", 10)])) } }
        engine.prefsFor = { account in
            var prefs = ProviderPrefs()
            if account == "B" { prefs.setOff(true, provider: "anthropic") }
            return prefs
        }
        engine.setProfile("default")
        await engine.waitForIdle()
        for _ in 0..<50 { await Task.yield() }
        #expect(engine.blocks.count == 1)   // A's login stays, B's is switched off on B
        engine.prefsChanged()
        #expect(engine.blocks.count == 1)
    }
}
