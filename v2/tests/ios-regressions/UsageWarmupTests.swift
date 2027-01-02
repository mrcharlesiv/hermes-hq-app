import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite("Usage refresh limits")
struct UsageWarmupTests {
    private func catalog(_ slug: String = "anthropic", usage: JSONValue? = nil) -> ModelOptions {
        var row: [String: JSONValue] = ["slug": .string(slug), "name": "Example provider", "authenticated": true, "models": ["example-model"]]
        if let usage { row["usage"] = usage }
        return ModelOptions(json: ["providers": [.object(row)]])
    }

    @Test(arguments: ["anthropic", "claude", "claude-code", "claude-subscription", "claude-subscription-directsdk-experimental"])
    func missingUsageKeepsSubscriptionVisible(slug: String) {
        for usage: JSONValue? in [nil, .null, [:], ["windows": []]] {
            let options = catalog(slug, usage: usage)
            let blocks = UsageLimitsModel.blocks(options, currentProvider: "")
            #expect(blocks.first?.provider == slug)
            #expect(blocks.first?.notes == [UsageLimitsModel.limitsUnavailable])
            #expect(blocks.first?.gauges.isEmpty == true)
            #expect(!UsageLimitsModel.worthAskingAgain(options))
            #expect(!SidebarUsage.hasPendingUsage(options.providers[0]))
        }
    }

    private func noted(_ slug: String, _ note: String, usage: JSONValue? = nil, seen: JSONValue? = nil) -> ModelOptions {
        var row: [String: JSONValue] = ["slug": .string(slug), "name": "Example provider", "authenticated": true,
                                        "models": ["example-model"], "usage_note": .string(note),
                                        "usage_pending": true]
        if let usage { row["usage"] = usage }
        if let seen { row["usage_seen"] = seen }
        return ModelOptions(json: ["providers": [.object(row)]])
    }

    @Test func aProviderWithoutANumberSaysWhy() {
        for (note, words) in [("rejected", "Key or sign-in rejected"), ("after_reply", "Shows after the next reply"),
                              ("unreachable", "Couldn’t reach this provider"), ("failed", "Couldn’t read limits"),
                              ("throttled", "Provider is limiting usage checks")] {
            for slug in ["openrouter", "openai-codex", "anthropic"] {
                let options = noted(slug, note)
                #expect(UsageLimitsModel.blocks(options, currentProvider: "").first?.notes == [words])
                #expect(!UsageCatchUp.needed(options))
                #expect(!UsageLimitsModel.worthAskingAgain(options))
                #expect(!SidebarUsage.hasPendingUsage(options.providers[0]))
            }
        }
        let never = noted("zai", "unsupported")
        #expect(UsageLimitsModel.blocks(never, currentProvider: "").isEmpty)
        #expect(UsageLimitsModel.blocks(never, currentProvider: "zai").first?.notes == ["Doesn’t report limits"])
        #expect(UsageLimitsModel.blocks(noted("zai", "something new"), currentProvider: "zai", settled: true).isEmpty)
        let live = noted("openrouter", "failed", usage: ["windows": [["label": "Weekly", "used_percent": 40]]])
        #expect(UsageLimitsModel.blocks(live, currentProvider: "").first?.notes.isEmpty == true)
    }

    @Test func oneOfSeveralLoginsShowsItsOlderReadingWithItsAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let accounts: JSONValue = ["accounts": [["id": "one", "label": "Work", "state": "unknown", "windows": []],
                                                ["id": "two", "label": "Home", "state": "unknown", "windows": []]]]
        let options = noted("anthropic", "after_reply", usage: accounts, seen: ["two": 7, "one": [
            "as_of": .string(now.addingTimeInterval(-7200).ISO8601Format()),
            "expires_at": .string(now.addingTimeInterval(3600).ISO8601Format()),
            "windows": [["label": "Weekly", "used_percent": 40]]]])
        let blocks = UsageLimitsModel.blocks(options, currentProvider: "", now: now)
        #expect(blocks.map(\.notes) == [["Last read 2h ago"], [UsageLimitsModel.limitsUnavailable]])
        #expect(blocks[0].gauges.first?.left == 0.6)
        #expect(blocks[0].gauges.first?.stale == true)
        // The login nobody could read isn't counted as used up.
        #expect(SidebarUsage.rows(blocks).rows.first?.gauges.first?.left == 0.6)
        #expect(UsageLimitsModel.blocks(options, currentProvider: "", now: now.addingTimeInterval(3600)).flatMap(\.gauges).isEmpty)
    }

    @Test func unknownKeysClearPreviousGaugesEvenProvisionally() {
        let old = catalog("openrouter", usage: ["windows": [["label": "API key quota", "used_percent": 0]]])
        for usage: JSONValue? in [nil, .null, ["windows": [], "details": ["Credits balance: $12.34"]],
                                 ["accounts": [["id": "example-key", "label": "API key", "state": "unknown", "windows": []]]]] {
            let incoming = catalog("openrouter", usage: usage)
            for provisional in [false, true] {
                let merged = SidebarUsage.stabilized(incoming: incoming, sameProfile: old, displayed: old, isProvisional: provisional)
                let blocks = UsageLimitsModel.blocks(merged, currentProvider: "")
                #expect(blocks.flatMap(\.gauges).isEmpty)
                if usage?["accounts"] != nil { #expect(blocks.first?.notes == [UsageLimitsModel.notReported]) }
                #expect(!UsageLimitsModel.worthAskingAgain(merged))
            }
        }
    }

    @MainActor @Test func failedSubscriptionUsesOneReadAndKeepsNormalThrottle() async {
        for usage: JSONValue? in [nil, .null, ["windows": []], ["unavailable": true]] {
            let engine = SidebarUsageEngine()
            var reads = 0
            var sleeps = 0
            engine.currentAccount = { "example-gateway" }
            engine.sleep = { _ in sleeps += 1; await Task.yield() }
            engine.fetchCatalog = { _ in reads += 1; return catalog(usage: usage) }
            engine.refresh(reason: .initial)
            await engine.waitForIdle()
            #expect(reads == 1)
            #expect(sleeps == 0)
            #expect(engine.blocks.first?.notes == [usage?["unavailable"]?.bool == true ? "Usage temporarily unavailable" : UsageLimitsModel.limitsUnavailable])
            engine.refresh(reason: .foreground)
            await engine.waitForIdle()
            #expect(reads == 1)
            engine.forget()
        }
    }

    @MainActor @Test func failedColdReadbackStopsTheBurst() async {
        let engine = SidebarUsageEngine()
        var reads = 0
        engine.currentAccount = { "example-gateway" }
        engine.sleep = { _ in await Task.yield() }
        engine.fetchCatalog = { _ in
            reads += 1
            if reads > 1 { throw CancellationError() }
            return catalog("openai-codex")
        }
        engine.refresh(reason: .initial)
        await engine.waitForIdle()
        #expect(reads == 2)
        engine.forget()
    }

    @MainActor @Test func unavailablePanelSimulatorEvidence() async throws {
        let options = ModelOptions(providers:
            catalog("nous", usage: ["windows": [["label": "Weekly", "used_percent": 25]]]).providers
            + catalog().providers
            + catalog("openrouter", usage: ["accounts": [["id": "example-key", "label": "API key", "state": "unknown", "windows": []]]]).providers
            + catalog("openai-codex", usage: ["windows": [["label": "Weekly", "used_percent": 68]]]).providers)
        let blocks = UsageLimitsModel.blocks(options, currentProvider: "anthropic")
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 375, height: 500)
        window.rootViewController = UsageAvailabilityFixture.make(blocks)
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            window.overrideUserInterfaceStyle = style
            window.rootViewController?.view.setNeedsLayout()
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
                window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
            let data = try #require(image.pngData())
            try data.write(to: URL.documentsDirectory.appendingPathComponent("usage-unavailable-\(name).png"))
        }
    }

    @Test func explicitLastKnownRetainsDateAndExpires() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let options = catalog(usage: ["last_known": [
            "as_of": .string(now.addingTimeInterval(-300).ISO8601Format()),
            "expires_at": .string(now.addingTimeInterval(3600).ISO8601Format()),
            "reason": "throttled", "windows": [["label": "Session", "used_percent": 40]]
        ]])
        let block = UsageLimitsModel.blocks(options, currentProvider: "", now: now).first
        #expect(block?.gauges.first?.stale == true)
        #expect(block?.gauges.first?.left == 0.6)
        #expect(block?.notes.first?.contains("Last read 5m ago") == true)
        #expect(!UsageLimitsModel.worthAskingAgain(options))
        #expect(UsageLimitsModel.blocks(options, currentProvider: "", now: now.addingTimeInterval(3600)).flatMap(\.gauges).isEmpty)
    }

    @Test func commandCodePlanWindowsWarmAndUseShortName() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let reset = now.addingTimeInterval(3600).ISO8601Format()
        for slug in ["commandcode", "commandcode-chat", "commandcode-anthropic", "commandcode-claude",
                     "commandcode-oauth", "commandcode-alpha"] {
            let row: JSONValue = ["slug": .string(slug), "name": "", "authenticated": true,
                "models": ["deepseek/deepseek-v4.1-flash"],
                "usage": ["windows": [
                    ["label": "5-hour", "used_percent": 35, "resets_at": .string(reset)],
                    ["label": "Weekly", "used_percent": 60, "resets_at": .string(reset)],
                ]]]
            let options = ModelOptions(json: ["providers": [row]])
            // Hermes reads the plan windows only through the sign-in plugin. An API key never reports any.
            #expect(UsageLimitsModel.canWarmUsage(options.providers[0]) == ["commandcode-oauth", "commandcode-alpha"].contains(slug))
            let blocks = UsageLimitsModel.blocks(options, currentProvider: slug, now: now)
            #expect(blocks.first?.provider == slug)
            #expect(blocks.first?.title == "CommandCode")
            #expect(blocks.first?.gauges.map(\.title) == ["5-hour", "Weekly"])
            #expect(abs((blocks.first?.gauges.first?.left ?? 0) - 0.65) < 0.001)
            #expect(abs((blocks.first?.gauges.last?.left ?? 0) - 0.4) < 0.001)
            #expect(SidebarUsage.providerName(slug: slug, fallback: "") == "CommandCode")
            #expect(ModelNames.providerDisplayName(slug) == "CommandCode")
        }
        let coldRow: JSONValue = ["slug": "commandcode-oauth", "name": "CommandCode", "authenticated": true,
            "models": ["deepseek/deepseek-v4.1-flash"], "usage": ["windows": []]]
        let cold = ModelOptions(json: ["providers": [coldRow]])
        #expect(UsageLimitsModel.worthAskingAgain(cold))
        #expect(SidebarUsage.hasPendingUsage(cold.providers[0]))
        let keyRow: JSONValue = ["slug": "commandcode", "name": "CommandCode", "authenticated": true,
            "models": ["deepseek/deepseek-v4.1-flash"]]
        let key = ModelOptions(json: ["providers": [keyRow]])
        #expect(!UsageLimitsModel.worthAskingAgain(key))
        #expect(!SidebarUsage.hasPendingUsage(key.providers[0]))
    }

    @Test func builtInSubscriptionBackendsWarmAndFetchModeOnDemandParses() {
        for slug in ["opencode-go", "github-copilot", "kimi-coding", "minimax-oauth", "openai-codex"] {
            let missing = catalog(slug, usage: nil)
            let empty = catalog(slug, usage: ["windows": []])
            #expect(UsageLimitsModel.canWarmUsage(missing.providers[0]))
            #expect(UsageLimitsModel.worthAskingAgain(missing))
            #expect(UsageLimitsModel.worthAskingAgain(empty))
            #expect(SidebarUsage.hasPendingUsage(empty.providers[0]))
        }
        // Pay-as-you-go Nous with empty windows array does not spin catalog warm retries.
        let nousEmpty = catalog("nous", usage: ["windows": []])
        #expect(!UsageLimitsModel.worthAskingAgain(nousEmpty))
        #expect(ModelOptions(json: ["provider": "nous-portal", "providers": []]).needsNousBars)

        let rowDemand = ModelOptions(json: [
            "providers": [
                ["slug": "studio", "name": "Studio", "authenticated": true, "fetch_mode": "on_demand", "models": ["demo"]]
            ]
        ])
        #expect(rowDemand.providers[0].usage?.isOnDemand == true)
        #expect(rowDemand.demandProviders.count == 1)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lastKnownWithUnavailable = catalog("anthropic", usage: [
            "unavailable": true,
            "windows": [],
            "last_known": [
                "as_of": .string(now.addingTimeInterval(-120).ISO8601Format()),
                "expires_at": .string(now.addingTimeInterval(600).ISO8601Format()),
                "reason": "throttled",
                "windows": [["label": "Session", "used_percent": 30]],
            ],
        ])
        let stale = UsageLimitsModel.blocks(lastKnownWithUnavailable, currentProvider: "anthropic", now: now).first
        #expect(stale?.gauges.first?.left == 0.7)
        let expired = UsageLimitsModel.blocks(lastKnownWithUnavailable, currentProvider: "anthropic", now: now.addingTimeInterval(600)).first
        #expect(expired?.gauges.isEmpty == true)
        #expect(expired?.notes == ["Usage temporarily unavailable"])

        let openRouter = OpenRouterUsage.notes([
            "nous_route": false,
            "lines": ["Provider: openrouter", "Credits balance: $1,234.50", "API key usage: $1,000.00 total • $12.34 today"],
        ])
        #expect(openRouter == ["$1,234.50 credits left", "$1,000.00 spent on this key • $12.34 today"])
        #expect(OpenRouterUsage.notes(["nous_route": false, "lines": ["Provider: openrouter", "Credits balance: unlimited"]]) == ["unlimited credits left"])

        let claw = OpenClawUsageStatusSnapshot.parse([
            "providers": [
                ["provider": "anthropic", "display_name": "Claude", "error": "raw-secret", "windows": []],
                ["provider": "openai-codex", "display_name": "Codex", "windows": [["label": "Session", "used_percent": 20]]],
            ],
        ])
        let clawBlocks = claw.toUsageBlocks(now: now)
        #expect(clawBlocks.count == 2)
        #expect(clawBlocks[0].notes == ["Some usage couldn’t be refreshed"])
        #expect(abs((clawBlocks[1].gauges.first?.left ?? 0) - 0.8) < 0.001)
    }
}
