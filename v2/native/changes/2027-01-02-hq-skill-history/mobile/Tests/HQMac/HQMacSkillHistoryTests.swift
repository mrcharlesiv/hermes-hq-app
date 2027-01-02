import Foundation
import Testing
@testable import HermesHQNative

extension HQMacTests {
    @MainActor @Suite("Skill version history", .serialized) struct SkillHistory {
        private nonisolated static let methods = [
            "hq.skills.list", "hq.skills.set", "hq.skills.history", "hq.skills.version", "hq.skills.restore", "hq.skills.clearHistory"
        ]
        private nonisolated static let list: JSONValue = [
            "agentId": "otto", "name": "garden", "revision": "r1", "keep": 12, "canChange": true, "canClear": true,
            "current": ["id": "b", "at": 1000, "actor": "bot", "size": 9, "restored": false],
            "versions": [["id": "a", "at": 900, "actor": "desktop", "size": 7, "restored": false, "canRestore": true]]
        ]
        private nonisolated static let preview: JSONValue = [
            "agentId": "otto", "name": "garden", "revision": "r1", "id": "a",
            "current": ["description": "Grow", "instructions": "Today"],
            "earlier": ["description": "Grow", "instructions": "Old"],
            "change": ["line": 1, "add": "Old", "remove": "Today"]
        ]
        private nonisolated static let restored: JSONValue = [
            "agentId": "otto", "name": "garden", "revision": "r2", "keep": 12, "canChange": true, "canClear": true,
            "current": ["id": "c", "at": 1100, "actor": "phone", "size": 7, "restored": true],
            "versions": [["id": "b", "at": 1000, "actor": "bot", "size": 9, "restored": false, "canRestore": true]]
        ]
        private nonisolated static let undone: JSONValue = [
            "agentId": "otto", "name": "garden", "revision": "r3", "keep": 12, "canChange": true, "canClear": true,
            "current": ["id": "d", "at": 1200, "actor": "phone", "size": 9, "restored": true],
            "versions": [["id": "c", "at": 1100, "actor": "phone", "size": 7, "restored": true, "canRestore": true]]
        ]
        private nonisolated static let cleared: JSONValue = [
            "agentId": "otto", "name": "garden", "revision": "r4", "keep": 12, "canChange": true, "canClear": true,
            "current": ["id": "d", "at": 1200, "actor": "phone", "size": 9, "restored": true], "versions": []
        ]

        private func open(_ mac: TalkingMac, _ client: OpenClawGatewayClient) async throws -> HQMacSkillHistoryModel {
            mac.on("hq.skills.list") { _ in
                .ok(["skills": [["name": "garden", "on": true, "revision": "b"], ["name": "private", "on": false, "revision": "z"]]])
            }
            mac.on("hq.skills.history") { _ in .ok(Self.list) }
            mac.on("hq.skills.version") { _ in .ok(Self.preview) }
            try #require(await BotsTest.waitUntil(.seconds(20)) { client.connectionState == .ready })
            let editor = HQMacSkillsModel(mac: try #require(HQMacBots(client)), botId: "otto")
            await editor.load()
            return HQMacSkillHistoryModel(editor: editor, name: "garden")
        }

        @Test func reviewRestoreUndoAndClearByIDOnly() async throws {
            let mac = try await TalkingMac(extra: Self.methods)
            defer { mac.stop() }
            let client = mac.client()
            defer { client.shutdown() }
            let model = try await open(mac, client)
            await model.load()
            #expect(model.history?.current.actor == "bot" && mac.seen("hq.skills.version").isEmpty)
            await model.change(.restore)
            #expect(mac.seen("hq.skills.restore").isEmpty)
            await model.compare("a")
            #expect(model.preview?.earlier.steps == "Old" && model.preview?.current.steps == "Today")
            #expect(model.preview?.line == 1 && model.preview?.remove == "Today")
            #expect(mac.seen("hq.skills.version") == [["agentId": "otto", "name": "garden", "revision": "r1", "id": "a"]])
            mac.on("hq.skills.restore") { params in .ok(params["id"]?.string == "a" ? Self.restored : Self.undone) }
            await model.change(.restore)
            #expect(model.history?.current.restored == true && model.undo == "b" && model.preview == nil)
            await model.change(.undo)
            #expect(model.history?.current.id == "d" && model.undo == nil)
            #expect(mac.seen("hq.skills.restore") == [
                ["agentId": "otto", "name": "garden", "revision": "r1", "id": "a", "confirm": true],
                ["agentId": "otto", "name": "garden", "revision": "r2", "id": "b", "confirm": true]
            ])
            mac.on("hq.skills.clearHistory") { _ in .ok(Self.cleared) }
            await model.change(.clear)
            #expect(mac.seen("hq.skills.clearHistory") == [["agentId": "otto", "name": "garden", "revision": "r3", "confirm": true]])
            #expect(model.history?.versions.isEmpty == true && !model.canClear)
            #expect(mac.seen("hq.skills.set").isEmpty && mac.seen("chat.send").isEmpty)
        }

        @Test func permissionsConflictAndWrongTarget() async throws {
            let mac = try await TalkingMac(extra: Self.methods)
            defer { mac.stop() }
            let client = mac.client()
            defer { client.shutdown() }
            let model = try await open(mac, client)
            let off = try #require(model.editor.skills.first { $0.name == "private" })
            #expect(!model.editor.offersHistory(off))
            await model.load()
            await model.compare("a")
            client.desk.setMacReadOnly(true)
            await model.change(.restore)
            await model.change(.clear)
            client.desk.setMacReadOnly(false)
            client.desk.setReadOnly(["otto"])
            await model.change(.restore)
            await model.change(.clear)
            #expect(mac.seen("hq.skills.restore").isEmpty && mac.seen("hq.skills.clearHistory").isEmpty)
            client.desk.setReadOnly([])
            mac.on("hq.skills.restore") { _ in .no("CONFLICT", "Changed") }
            await model.change(.restore)
            #expect(model.problem != nil && model.preview == nil && model.history == nil)
            await model.change(.restore)
            #expect(mac.seen("hq.skills.restore").count == 1)
            #expect(HQMacSkillHistory(Self.list, bot: "wren", name: "garden") == nil)
            #expect(HQMacSkillHistory(Self.list, bot: "otto", name: "other") == nil)
        }

        @Test func noHistoryOnOlderMac() async throws {
            let mac = try await TalkingMac(extra: ["hq.skills.list", "hq.skills.set"])
            defer { mac.stop() }
            let client = mac.client()
            defer { client.shutdown() }
            let model = try await open(mac, client)
            await model.load()
            #expect(mac.seen("hq.skills.history").isEmpty)
        }
    }
}
