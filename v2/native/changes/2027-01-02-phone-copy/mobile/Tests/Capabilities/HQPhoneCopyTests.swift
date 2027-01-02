import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct HQPhoneCopyTests {
    private func app(_ client: any GatewayClient) -> AppModel {
        let chat = LiveChatSession(client: client, account: client.account, profile: "ivy",
                                   storedSessionId: "studio", title: "Ivy", head: nil,
                                   cache: makeTempCache(), resolveSessionId: nil)
        return AppModel(testingThreadParent: chat, cacheDirectory: BotsTest.tempDirectory())
    }

    @Test func helpHasItsOwnHeadingOnEveryGateway() throws {
        let previous = M2Wiring.model
        defer { if let previous { M2Wiring.install(model: previous) } }
        let mac = GatewayAccount(id: "https://studio.example.com|hq:studio", baseURL: URL(string: "https://studio.example.com")!,
                                 kind: .openclaw, username: nil, label: "Studio")
        for account in [FakeGatewayClient().account, FakeOpenClawNativeClient().account, mac] {
            let model = app(FakeGatewayClient(account: account))
            M2Wiring.install(model: model)
            let host = UITabBarController()
            let pages = PagesTabs(services: model, makeChat: { _ in UIViewController() }, host: host)
            for includingPinned in [false, true] {
                let sections = pages.moreSections(includingPinned: includingPinned)
                let help = try #require(sections.first { $0.id == "help" })
                #expect(help.header == "Help")
                let ids = BuildNotes.all.isEmpty ? ["hq2-guide"] : ["build-notes", "hq2-guide"]
                #expect(help.rows().map(\.id) == ids)
                let setup = sections.filter { $0.id == "system" }.flatMap { $0.rows() }
                #expect(setup.allSatisfy { $0.id.hasPrefix("openclaw-") })
                if !account.isOpenClaw || account.isHQ { #expect(setup.isEmpty) }
                let rows = sections.flatMap { $0.rows() }.filter { ids.contains($0.id) }
                #expect(rows.map(\.id) == ids)
                let items = rows.map { MoreSearch.Item(id: $0.id, title: $0.title) }
                for row in rows {
                    let results = MoreSearch.results(query: row.title, pages: items, bots: [], sessions: [], settings: [], actions: [])
                    #expect(results.flatMap(\.rows).map(\.id) == [row.id])
                }
            }
        }
    }

    @Test func bothChineseScriptsCoverDirectLabelsAndFactoryValues() throws {
        for script in ["zh-Hans", "zh-Hant"] {
            let folder = try #require(Bundle.main.url(forResource: script, withExtension: "lproj"))
            let bundle = try #require(Bundle(url: folder))
            func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: key, table: nil) }
            let simplified = script == "zh-Hans"
            #expect(text("Will be removed") == (simplified ? "将被移除" : "將被移除"))
            #expect(text("Connect project") == (simplified ? "连接项目" : "連接專案"))
            #expect(text("Hide question field") == (simplified ? "隐藏提问框" : "隱藏提問欄位"))
            for key in ["Ask about this artifact", "Open Composio", "New Chat", "Choose a Bot", "Dreaming unavailable",
                        "This OpenClaw version does not include the Dream Diary.", "The diary is waiting", "No dreams yet",
                        "See recent builds", "Requirement unknown"] {
                #expect(text(key) != key, "\(script) \(key)")
            }
            let name = "Settings %@"
            for key in ["Installed on %@",
                        "Dreams will appear here after the first dreaming cycle runs. Backfill writes entries for %@ from the daily workspace notes."] {
                #expect(text(key) != key)
                #expect(String(format: text(key), name).contains(name))
            }
            let now = Date(timeIntervalSince1970: 1_800_000_000)
            var task = KanbanTask(id: "one", title: name, status: "running")
            task.lastHeartbeatAt = now.timeIntervalSince1970 - 1200
            task.consecutiveFailures = 2
            let alerts = KanbanFactory.lines(task, now: now, text: text).map(\.text)
            #expect(alerts == (simplified ? ["已有 20 分钟没有活动", "最近 2 次运行失败"] : ["已有 20 分鐘沒有活動", "最近 2 次執行失敗"]))
            var quiet = KanbanTask(id: "quiet", title: name, status: "running")
            quiet.lastHeartbeatAt = now.timeIntervalSince1970 - 899
            #expect(KanbanFactory.lines(quiet, now: now, text: text).isEmpty)
            let inactivity: [(TimeInterval, String)] = [
                (900, simplified ? "已有 15 分钟没有活动" : "已有 15 分鐘沒有活動"),
                (3600, simplified ? "已有 1 小时没有活动" : "已有 1 小時沒有活動"),
                (86400, simplified ? "已有 1 天没有活动" : "已有 1 天沒有活動"),
                (172800, simplified ? "已有 2 天没有活动" : "已有 2 天沒有活動")
            ]
            for (elapsed, expected) in inactivity {
                quiet.lastHeartbeatAt = now.timeIntervalSince1970 - elapsed
                let lines = KanbanFactory.lines(quiet, now: now, text: text)
                #expect(lines.map(\.text) == [expected])
                #expect(lines.map(\.alert) == [true])
            }
            task.status = "ready"
            task.lastFailureError = "exited rate-limited"
            task.consecutiveFailures = 1
            #expect(KanbanFactory.lines(task, now: now, text: text).map(\.text) ==
                    [text("Model credits or limit reached"), text("Last run failed")])
            task.status = "done"
            task.consecutiveFailures = 0
            task.completionContract = "https://github.com/sample/print/pull/42"
            task.createdAt = now.timeIntervalSince1970 - 7200
            task.completedAt = now.timeIntervalSince1970
            let line = KanbanFactory.lines(task, now: now, text: text).first?.text
            #expect(line == (simplified ? "拉取请求 #42 · 检查通过" : "提取要求 #42 · 檢查通過"))
            let summary = KanbanFactory([task], fallback: "", now: now).summary(now: now, text: text)
            #expect(summary.contains("近 7 天完成 1"))
            #expect(summary.hasSuffix(simplified ? "2 小时" : "2 小時"))
            #expect(KanbanModel.runningFor(now.timeIntervalSince1970 - 172800, now: now, text: text) == "2 天")
        }
    }

    @Test func directAndSuggestedHandlesRejectReservedNamesAndLegacyCaseCollisions() async throws {
        let client = MoreFakeClient { _ in
            ["entries": [["name": "catalog", "title": "Journal", "version": "1", "bundled": true, "toolsets": ["file"]]],
             "installed": [["id": "other", "name": "Catalog-2"]]]
        }
        let model = try #require(MarketAgentsModel(app: app(client)))
        await model.refresh()
        model.beginReview("catalog")
        #expect(model.name == "catalog-3" && model.validation == nil)
        let entry = try #require(model.review)
        for id in ["all", "active", "sessions", "import", "catalog", "test", "default", "hermes", "root", "sudo", "tmp"] {
            #expect(!ProfileName.canCreate(id) && !BotCopyNames.isValid(id))
            #expect(ProfileName.check(id, current: "ivy", existing: []) == .invalid)
            #expect(ProfileName.check(id, current: id, existing: [id]) == .unchanged)
            model.name = id
            #expect(model.validation != nil)
            await model.confirm()
            await #expect(throws: ProfilesFailure.self) { try await MarketAgentCatalog.add(entry, name: id, via: client) }
        }
        #expect(ProfileName.check("catalog-2", current: "ivy", existing: ["Catalog-2"]) == .taken)
        #expect(ProfileName.check("catalog-3", current: "ivy", existing: ["Catalog-2"]) == .ok)
        model.name = "catalog-2"
        await model.confirm()
        model.cancelReview()
        #expect(client.logLines == ["GET /api/profiles/catalog"])
    }

    @Test func pinnedAndLegacyPluginReviewsMatchTheGateway() async throws {
        let revision = String(repeating: "a", count: 40)
        let pin = JSONValue.string(revision)
        let cases: [(JSONValue, String, String?, Bool)] = [
            (["ref": pin], "Required", revision, true),
            (["ref": pin, "required": true], "Required", revision, true),
            (["ref": pin, "required": false], "Optional", revision, true),
            (.object([:]), "Optional", nil, true),
            (["ref": "r1"], "Requirement unknown", nil, false),
            (["ref": pin, "required": .null], "Requirement unknown", revision, false),
            (["ref": "r1", "required": false], "Optional", nil, false),
            (["ref": pin, "required": "false"], "Requirement unknown", revision, false)
        ]
        for (fields, status, ref, complete) in cases {
            var plugin = try #require(fields.object)
            plugin["name"] = "studio-samples"
            let row: JSONValue = ["name": "journal", "title": "Journal", "version": "1", "bundled": true,
                                  "toolsets": ["file"], "plugins": [.object(plugin)]]
            let client = MoreFakeClient { _ in ["entries": [row], "installed": []] }
            let model = try #require(MarketAgentsModel(app: app(client)))
            await model.refresh()
            let entry = try #require(model.results.first)
            let line = try #require(entry.requirements.first)
            #expect(line.detail == hqText("Plugin") + " · " + hqText(status))
            #expect(line.note == ref)
            #expect(entry.reviewed == complete)
            model.beginReview("journal")
            #expect((model.review != nil) == complete)
            model.cancelReview()
            await model.confirm()
            #expect(client.logLines == ["GET /api/profiles/catalog"])
        }
    }
}
