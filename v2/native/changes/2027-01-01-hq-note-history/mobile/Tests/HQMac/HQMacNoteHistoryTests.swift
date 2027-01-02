import Foundation
import Testing
@testable import HermesHQNative

extension HQMacTests {
    @MainActor @Suite("Bot note history", .serialized) struct NoteHistory {
        private nonisolated static let methods = [
            "hq.notes.get", "hq.notes.save", "hq.notes.history", "hq.notes.version", "hq.notes.restore", "hq.notes.clearHistory"
        ]
        private nonisolated static let current: JSONValue = [
            "agentId": "otto", "text": "Today", "revision": "b", "limit": 12000
        ]
        private nonisolated static let list: JSONValue = [
            "agentId": "otto", "keep": 30,
            "current": ["id": "b", "revision": "b", "text": "Today", "at": 1000, "actor": "bot", "size": 5, "restored": false, "limit": 12000],
            "versions": [["id": "a", "at": 900, "actor": "desktop", "size": 3, "restored": false]]
        ]
        private nonisolated static let preview: JSONValue = [
            "agentId": "otto", "revision": "a", "text": "Old", "added": ["Old"], "removed": ["Today"]
        ]
        private nonisolated static let restored: JSONValue = [
            "agentId": "otto", "keep": 30,
            "current": ["id": "c", "revision": "c", "text": "Old", "at": 1100, "actor": "phone", "size": 3, "restored": true, "limit": 12000],
            "versions": [["id": "b", "at": 1000, "actor": "bot", "size": 5, "restored": false],
                         ["id": "a", "at": 900, "actor": "desktop", "size": 3, "restored": false]]
        ]
        private nonisolated static let undone: JSONValue = [
            "agentId": "otto", "keep": 30,
            "current": ["id": "d", "revision": "d", "text": "Today", "at": 1200, "actor": "phone", "size": 5, "restored": true, "limit": 12000],
            "versions": [["id": "c", "at": 1100, "actor": "phone", "size": 3, "restored": true]]
        ]
        private nonisolated static let cleared: JSONValue = [
            "agentId": "otto", "keep": 30,
            "current": ["id": "d", "revision": "d", "text": "Today", "at": 1200, "actor": "phone", "size": 5, "restored": true, "limit": 12000],
            "versions": []
        ]

        private func open(_ mac: TalkingMac, _ client: OpenClawGatewayClient) async throws -> HQMacNoteHistoryModel {
            mac.on("hq.notes.get") { _ in .ok(Self.current) }
            mac.on("hq.notes.history") { _ in .ok(Self.list) }
            mac.on("hq.notes.version") { _ in .ok(Self.preview) }
            try #require(await BotsTest.waitUntil(.seconds(20)) { client.connectionState == .ready })
            let editor = HQMacTextModel(mac: try #require(HQMacBots(client)), kind: .notes("otto"))
            await editor.load()
            return HQMacNoteHistoryModel(editor: editor, bot: "otto")
        }

        @Test func compareRestoreUndoAndClear() async throws {
            let mac = try await TalkingMac(extra: Self.methods)
            defer { mac.stop() }
            let client = mac.client()
            defer { client.shutdown() }
            let model = try await open(mac, client)
            #expect(model.editor.historyBot == "otto")
            await model.load()
            let version = try #require(model.history?.versions.first)
            #expect(!model.canRecover)
            #expect(model.history?.head.actor == "bot" && version.actor == "desktop")
            #expect(mac.seen("hq.notes.version").isEmpty)
            await model.compare(version)
            #expect(model.preview?.added == ["Old"] && model.preview?.removed == ["Today"])
            #expect(model.editor.text == "Today" && mac.seen("hq.notes.restore").isEmpty)
            #expect(mac.seen("hq.notes.version") == [["agentId": "otto", "revision": "b", "id": "a"]])
            mac.on("hq.notes.restore") { params in .ok(params["id"]?.string == "a" ? Self.restored : Self.undone) }
            await model.change(.restore)
            #expect(model.history?.head.restored == true && model.undo == "b" && model.editor.text == "Old")
            await model.change(.undo)
            #expect(model.history?.head.id == "d" && model.undo == nil && model.editor.text == "Today")
            #expect(mac.seen("hq.notes.restore") == [
                ["agentId": "otto", "revision": "b", "id": "a", "confirm": true],
                ["agentId": "otto", "revision": "c", "id": "b", "confirm": true]
            ])
            mac.on("hq.notes.clearHistory") { _ in .ok(Self.cleared) }
            await model.change(.clear)
            #expect(mac.seen("hq.notes.clearHistory") == [["agentId": "otto", "revision": "d", "confirm": true]])
            #expect(model.history?.versions.isEmpty == true && !model.canClear)
            #expect(!model.editor.changed && model.editor.text == "Today")
            #expect(mac.seen("hq.notes.save").isEmpty && mac.seen("chat.send").isEmpty)
        }

        @Test func recoverOneNoteRequiresSupportAndKeepsTheRest() async throws {
            let mac = try await TalkingMac(extra: Self.methods + ["hq.notes.recover"])
            defer { mac.stop() }
            let client = mac.client()
            defer { client.shutdown() }
            let model = try await open(mac, client)
            await model.load()
            let version = try #require(model.history?.versions.first)
            await model.compare(version)
            #expect(model.canRecover)
            await model.change(.recover, index: 1)
            #expect(mac.seen("hq.notes.recover").isEmpty)
            mac.on("hq.notes.recover") { _ in .ok([
                "agentId": "otto", "keep": 30,
                "current": ["id": "c", "revision": "c", "text": "Today\n- Old", "at": 1100, "actor": "phone", "size": 11, "restored": true, "limit": 12000],
                "versions": [["id": "b", "at": 1000, "actor": "bot", "size": 5, "restored": false]]
            ]) }
            await model.change(.recover, index: 0)
            #expect(model.editor.text == "Today\n- Old" && model.undo == "b")
            #expect(mac.seen("hq.notes.recover") == [["agentId": "otto", "revision": "b", "id": "a", "index": 0, "confirm": true]])
            #expect(mac.seen("hq.notes.restore").isEmpty && mac.seen("hq.notes.save").isEmpty)
        }

        @Test func draftsStaleReadsAndChangingRights() async throws {
            let mac = try await TalkingMac(extra: Self.methods)
            defer { mac.stop() }
            let client = mac.client()
            defer { client.shutdown() }
            let model = try await open(mac, client)
            model.editor.text = "Keep my draft"
            await model.load()
            let version = try #require(model.history?.versions.first)
            await model.compare(version)
            await model.change(.restore)
            await model.change(.clear)
            #expect(model.editor.text == "Keep my draft" && !model.canRestore && !model.canClear)
            model.editor.text = "Today"
            client.desk.setMacReadOnly(true)
            await model.change(.clear)
            await model.change(.restore)
            client.desk.setMacReadOnly(false)
            client.desk.setReadOnly(["otto"])
            await model.change(.clear)
            await model.change(.restore)
            #expect(mac.seen("hq.notes.restore").isEmpty && mac.seen("hq.notes.clearHistory").isEmpty)
            client.desk.setReadOnly([])
            mac.on("hq.notes.restore") { _ in .no("CONFLICT", "The notes changed meanwhile.") }
            await model.change(.restore)
            #expect(model.problem != nil && model.preview == nil && model.editor.text == "Today")
            await model.change(.restore)
            #expect(mac.seen("hq.notes.restore").count == 1)
            #expect(HQMacNoteHistory(Self.list, bot: "wren") == nil)
            #expect(HQMacNoteHistory.Preview(Self.preview, bot: "wren", version: version) == nil)
        }

        @Test func olderMacAndSharedTextHaveNoHistory() async throws {
            let mac = try await TalkingMac(extra: ["hq.notes.get", "hq.notes.save"])
            defer { mac.stop() }
            let client = mac.client()
            defer { client.shutdown() }
            let model = try await open(mac, client)
            #expect(model.editor.canSave && model.editor.historyBot == nil)
            await model.load()
            #expect(mac.seen("hq.notes.history").isEmpty)
            #expect(HQMacTextModel(mac: model.editor.mac, kind: .aboutYou).historyBot == nil)
            #expect(HQMacTextModel(mac: model.editor.mac, kind: .instructions("otto")).historyBot == nil)
        }
    }
}
