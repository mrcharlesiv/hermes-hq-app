import Foundation
import SwiftUI
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite("OpenClaw layouts and usage reports")
struct OpenClawLookTests {
    @Test func dailyTotalsNeedNotContainTokenTypes() async throws {
        let client = FakeOpenClawNativeClient()
        client.on("sessions.usage") { _, _ in
            ["aggregates": [
                "costDaily": [["date": "2026-10-01", "totalCost": 1.2]],
                "daily": [["date": "2026-10-01", "tokens": 820, "cost": 1.2]]
            ]]
        }
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        await report.loadAll()
        #expect(report.hasCurrentReport)
        #expect(!report.hasDailyBreakdown)
        #expect(report.daily.first?.totalTokens == 820)
        #expect(report.daily.first?.cost == 1.2)
        client.on("sessions.usage") { _, _ in
            ["costDaily": [["date": "2026-10-01", "input": 700, "output": 120]]]
        }
        await report.loadAll()
        #expect(report.hasDailyBreakdown)
        #expect(report.daily.first?.totalTokens == 820)
    }

    @Test func failedRangeChangeDoesNotRelabelEarlierNumbers() async {
        let client = FakeOpenClawNativeClient()
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        client.on("sessions.usage") { _, _ in ["totals": ["totalTokens": 120]] }
        await report.loadAll()
        client.on("sessions.usage") { _, _ in throw URLError(.notConnectedToInternet) }
        await report.loadAll()
        #expect(report.hasCurrentReport)
        #expect(report.errorMessage != nil)
        report.selectedRange = "7d"
        await report.loadAll()
        #expect(!report.hasCurrentReport)
        #expect(report.errorMessage != nil)
    }

    @Test func newestReportWinsAndFinishesItsOwnRefresh() async {
        let client = FakeOpenClawNativeClient()
        let report = OpenClawUsageExtraModel(client: client, pinScope: UUID().uuidString)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (resume, gate) = AsyncStream<Void>.makeStream()
        client.on("sessions.usage") { params, _ in
            if params["range"]?.string == "30d" {
                signal.finish()
                for await _ in resume {}
                return ["totals": ["totalTokens": 900]]
            }
            return ["totals": ["totalTokens": 55]]
        }
        let first = Task { await report.loadAll() }
        for await _ in started {}
        report.selectedRange = "7d"
        await report.loadAll()
        #expect(!report.loading)
        gate.finish()
        await first.value
        #expect(report.hasCurrentReport)
        #expect(report.totalTokens == 55)
    }

    @Test func pinnedSessionFiltersFollowEditsAndClearing() {
        let client = FakeOpenClawNativeClient()
        let id = UUID().uuidString
        let report = OpenClawUsageExtraModel(client: client, pinScope: id)
        report.togglePinnedView()
        defer { report.togglePinnedView() }
        report.filterText = "agent:otto"
        report.filterChannel = "web"
        let reopened = OpenClawUsageExtraModel(client: client, pinScope: id)
        #expect(reopened.filterText == "agent:otto")
        #expect(reopened.filterChannel == "web")
        reopened.clearFilters()
        #expect(!OpenClawUsageExtraModel(client: client, pinScope: id).hasFilters)
    }

    @Test func scratchpadRequiresSuccessfulLoadAndGuardsByteLimit() async {
        let client = FakeOpenClawNativeClient()
        let notes = OpenClawCronScratchpadModel(client: client, jobId: "release", jobTitle: "Release")
        client.on("cron.scratch.get") { _, _ in throw URLError(.notConnectedToInternet) }
        await notes.load()
        await notes.save(clear: true)
        #expect(!client.recordedCalls.contains { $0.method == "cron.scratch.set" })
        client.on("cron.scratch.get") { _, _ in ["scratch": ["content": "Hi"], "currentRevision": 1, "maxBytes": 4] }
        await notes.load()
        notes.content = "Hi 🏡"
        #expect(notes.overLimit)
        await notes.save()
        #expect(!client.recordedCalls.contains { $0.method == "cron.scratch.set" })
        notes.content = "🏡"
        #expect(!notes.overLimit)
        client.on("cron.scratch.set") { params, _ in
            #expect(params["expectedRevision"]?.int == 1)
            return ["ok": true, "currentRevision": 2]
        }
        await notes.save()
        #expect(notes.content == "🏡")
        #expect(!notes.isDirty)
        #expect(notes.revision == 2)
        let readOnly = OpenClawCronScratchpadModel(client: client, jobId: "release", jobTitle: "Release", readOnly: true)
        await readOnly.load()
        await readOnly.save(clear: true)
        #expect(client.recordedCalls.filter { $0.method == "cron.scratch.set" }.count == 1)
    }

    @Test func configNeedsConfirmationToReplaceADraft() async {
        let client = FakeOpenClawNativeClient()
        let config = OpenClawConfigModel(client: client, account: client.account)
        config.originalText = "{}"
        config.rawText = "{ tools: {} }"
        await config.load()
        await config.requestReload()
        #expect(config.confirmReload)
        #expect(config.isDirty)
        #expect(client.recordedCalls.isEmpty)
        client.on("config.get") { _, _ in throw URLError(.notConnectedToInternet) }
        await config.requestReload(discardDraft: true)
        #expect(config.errorMessage != nil)
        #expect(config.rawText == "{ tools: {} }")
        client.on("config.get") { _, _ in ["raw": "{}", "valid": true, "hash": "updated"] }
        client.on("config.schema") { _, _ in ["schema": [:]] }
        await config.requestReload(discardDraft: true)
        #expect(!config.isDirty)
        #expect(config.hasSnapshot)
        #expect(config.baseHash == "updated")
    }

    @Test func mcpArgumentBoundariesSurviveEditingWithoutAppearingInList() async throws {
        let client = FakeOpenClawNativeClient()
        let arguments = ["--directory", "Demo folder", "", "a'b", "quoted \"hello\"", "a\\b", "a\tb"]
        client.on("config.get") { _, _ in
            let server: JSONValue = ["command": "demo-server", "args": .array(arguments.map(JSONValue.string))]
            return ["sourceConfig": ["mcp": ["servers": ["files": server]]]]
        }
        let model = OpenClawMCPModel(client: client, account: client.account)
        await model.load()
        let row = try #require(model.servers.first)
        #expect(row.displayTarget == "demo-server")
        model.beginEdit(row)
        #expect(OpenClawMCPSupport.splitShellArgs(model.draftArgs) == arguments)
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility3])
    func narrowPaneKeepsDetailsVisible(size: DynamicTypeSize) {
        let width: CGFloat = 272
        func measure(_ content: some View) -> CGSize {
            let host = UIHostingController(rootView: content.environment(\.dynamicTypeSize, size))
            return host.sizeThatFits(in: CGSize(width: width, height: 5000))
        }
        let short = measure(OCRow("Branch", value: "main", monoValue: true))
        let long = measure(OCRow("Branch", value: "feature/prepare-for-the-annual-workspace-migration → origin/main", monoValue: true))
        #expect(long.width <= width + 1)
        #expect(long.height > short.height)
        let track = measure(OCSeg("Access", options: [("Current instance", 0), ("All shared workspaces", 1),
                                                     ("Historical lineage", 2)], selection: .constant(1)))
        #expect(track.width <= width + 1)
        #expect(track.height >= 32)
    }
}
