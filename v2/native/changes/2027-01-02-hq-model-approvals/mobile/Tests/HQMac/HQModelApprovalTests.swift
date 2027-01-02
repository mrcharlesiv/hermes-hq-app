import Foundation
import Testing
import UIKit
@testable import HermesHQNative

extension HQMacTests {
    @MainActor @Suite("HQ approvals in the model selector", .serialized)
    struct ModelApprovals {
        static let methods = ["hq.bot.get", "agents.update", "hq.phone.full", "hq.bot.approvals"]

        func reply(_ mac: TalkingMac, revision: Int, access: String, on: Bool, barred: Bool = false) {
            let bot: JSONValue = ["agentId": "otto", "name": "Otto", "instructions": "", "model": "demo/plain",
                                  "revision": .number(Double(revision)), "access": .string(access),
                                  "autoApprove": .bool(on), "phone": .string(barred ? "read" : "full")]
            mac.on("hq.bot.get") { _ in .ok(bot) }
        }

        @Test(arguments: [true, false])
        func sheetAndCardSaveOnlyTheCurrentBot(_ sheet: Bool) async throws {
            let mac = try await TalkingMac(extra: Self.methods, full: true)
            defer { mac.stop() }
            reply(mac, revision: 7, access: "ask", on: false)
            let client = mac.client()
            defer { client.shutdown() }
            try #require(await BotsTest.waitUntil(.seconds(20)) { client.connectionState == .ready })
            let host = try #require(HQMacBots(client))
            var confirmations = 0
            var accepted = false
            var checks = 0
            var current = true
            let unlock = HQMacUnlock(check: { _ in checks += 1; return checks == 1 ? .refused : .passed }, center: NotificationCenter())
            let picker = try #require(HQModelApproval(mac: host, profile: "otto", unlock: unlock, current: { current }) { title, _, save in
                #expect(title.contains("Otto"))
                confirmations += 1
                if accepted { save() }
            })
            var state = ModelPanelModel.debugSample
            state.showsSettings = false
            let panel = sheet ? ModelPanelView.debugSheet(state, width: 320) { $0.hqApproval = picker }.panel
                              : ModelPanelView.debugLaidOut(state, hostWidth: 744) { $0.hqApproval = picker }.panel
            defer { withExtendedLifetime(panel) {} }
            let row = picker.row
            try #require(await BotsTest.waitUntil { row.isEnabled })
            #expect(row.isDescendant(of: panel) && row.superview?.isHidden == false)
            #expect(row.note?.contains("Otto") == true && !row.lit && row.showsToggle)
            #expect(mac.seen("agents.update").isEmpty && mac.seen("models.list").isEmpty)
            row.sendActions(for: .touchUpInside)
            #expect(confirmations == 1 && checks == 0 && !row.lit)
            accepted = true
            row.sendActions(for: .touchUpInside)
            try #require(await BotsTest.waitUntil { row.isEnabled && checks == 1 })
            #expect(!row.lit && mac.seen("agents.update").isEmpty)

            mac.on("agents.update") { _ in .ok(["ok": true, "agentId": "otto", "revision": 8]) }
            reply(mac, revision: 8, access: "full", on: true)
            row.sendActions(for: .touchUpInside)
            try #require(await BotsTest.waitUntil { row.isEnabled && row.lit })
            #expect(confirmations == 3 && checks == 2)
            #expect(mac.seen("agents.update") == [["agentId": "otto", "expectedRevision": 7, "access": "full",
                                                    "autoApprove": true, "confirmAutoApprove": true, "confirmFullAccess": true]])
            panel.refresh()
            #expect(row.lit && row.warning)
            #expect(row.accessibilityTraits.contains(.toggleButton) && row.accessibilityValue == hqText("On"))
            for style in [UIUserInterfaceStyle.light, .dark] {
                panel.traitOverrides.userInterfaceStyle = style
                panel.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
                panel.refresh()
                row.layoutIfNeeded()
                #expect(row.bounds.height >= 44 && row.bounds.width > 0)
                for label in row.subviews.compactMap({ $0 as? FitLabel }) where !label.isHidden {
                    #expect(label.debugFitsFrame)
                }
            }
            current = false
            row.sendActions(for: .touchUpInside)
            #expect(mac.seen("agents.update").count == 1)
            current = true
            reply(mac, revision: 9, access: "full", on: false)
            mac.on("agents.update") { _ in .ok(["ok": true, "agentId": "otto", "revision": 9]) }
            row.sendActions(for: .touchUpInside)
            try #require(await BotsTest.waitUntil { row.isEnabled && !row.lit })
            #expect(mac.seen("agents.update").last == ["agentId": "otto", "expectedRevision": 8, "autoApprove": false])
            #expect(checks == 2 && confirmations == 3)

            // Another device changes only auto-approval while Full access stays the same.
            reply(mac, revision: 10, access: "full", on: true)
            client.desk.setBots([["id": "otto", "revision": 10, "access": "full"]])
            try #require(await BotsTest.waitUntil { row.isEnabled && row.lit })
            #expect(mac.seen("agents.update").count == 2)
        }

        @Test func switchingChatsWhileAllowingThePhoneDoesNotChangeTheBot() async throws {
            let mac = try await TalkingMac(extra: Self.methods)
            defer { mac.stop() }
            reply(mac, revision: 7, access: "ask", on: false)
            mac.on("hq.phone.full") { _ in .late(0.4, ["full": true]) }
            let client = mac.client()
            defer { client.shutdown() }
            try #require(await BotsTest.waitUntil(.seconds(20)) { client.connectionState == .ready })
            let host = try #require(HQMacBots(client))
            let unlock = HQMacUnlock(check: { _ in .passed }, center: NotificationCenter())
            var current = true
            let picker = try #require(HQModelApproval(mac: host, profile: "otto", unlock: unlock, current: { current }) { _, _, save in save() })
            picker.display(offline: false)
            try #require(await BotsTest.waitUntil { picker.row.isEnabled })
            picker.row.sendActions(for: .touchUpInside)
            try #require(await BotsTest.waitUntil { !mac.seen("hq.phone.full").isEmpty })
            current = false
            try #require(await BotsTest.waitUntil { picker.error != nil })
            #expect(!picker.row.lit && mac.seen("agents.update").isEmpty)
        }

        @Test func respectsOldHostsOfflineAndDeviceLimits() async throws {
            for old in [true, false] {
                let mac = try await TalkingMac(extra: old ? ["hq.bot.get", "agents.update"] : Self.methods)
                defer { mac.stop() }
                reply(mac, revision: 4, access: "full", on: true, barred: true)
                let client = mac.client()
                defer { client.shutdown() }
                try #require(await BotsTest.waitUntil(.seconds(20)) { client.connectionState == .ready })
                let host = try #require(HQMacBots(client))
                let approval = HQModelApproval(mac: host, profile: "otto", current: { true }) { _, _, _ in Issue.record("unexpected confirmation") }
                if old { #expect(approval == nil); continue }
                let picker = try #require(approval)
                picker.display(offline: true)
                #expect(!picker.row.isEnabled && mac.seen("hq.bot.get").isEmpty)
                client.desk.setReadOnly(["otto"])
                picker.display(offline: false)
                try #require(await BotsTest.waitUntil { picker.row.lit })
                #expect(!picker.row.isEnabled)
                picker.row.sendActions(for: .touchUpInside)
                #expect(mac.seen("agents.update").isEmpty)
                reply(mac, revision: 4, access: "full", on: true)
                client.desk.setFull(true)
                client.desk.setReadOnly([])
                try #require(await BotsTest.waitUntil { picker.row.isEnabled })
            }
        }
    }
}
