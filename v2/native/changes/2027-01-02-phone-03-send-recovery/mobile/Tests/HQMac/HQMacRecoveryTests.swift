import Foundation
import Testing
@testable import HermesHQNative

extension HQMacTests {
    @MainActor @Suite(.serialized) struct PhoneRecovery {
        @Test func twoScreensWithDurableQueuesUseOnlyTheMacsSharedOutbox() async throws {
            let mac = try await TalkingMac()
            let client = mac.client()
            let account = client.account
            let lost = LostSends(base: BotsTest.tempDirectory())
            func chat() -> LiveChatSession {
                let result = LiveChatSession(client: client, account: account, profile: "otto", storedSessionId: TalkingMac.chat,
                    title: "otto", head: nil, cache: makeTempCache(), resolveSessionId: nil)
                result.lostSends = lost
                result.keepQueue()
                return result
            }
            let first = chat(), second = chat()
            defer {
                first.stopObserving(); first.stopListening()
                second.stopObserving(); second.stopListening()
                QueueStash.shared.purge(accountId: account.id)
                client.shutdown(); mac.stop()
            }
            HQMacOutbox.shared.purge(accountId: account.id)
            HQMacOutbox.shared.connect(client)
            first.start(); second.start()
            try #require(await BotsTest.waitUntil(.seconds(20)) {
                first.openSettled && second.openSettled && first.connection == .ready && second.connection == .ready
            })
            #expect(!first.checksOrdinarySend("lantern") && !second.checksOrdinarySend("kite"))
            mac.away(true)
            try #require(await BotsTest.waitUntil(.seconds(20)) { first.connection != .ready && second.connection != .ready })
            first.send("lantern")
            second.hqAdopt()
            second.send("kite")
            first.hqAdopt()
            #expect(HQMacOutbox.stored(accountId: account.id).map(\.text) == ["lantern", "kite"])
            #expect(first.messages.filter { $0.role == .user }.count == 2)
            #expect(second.messages.filter { $0.role == .user }.count == 2)
            mac.away(false)
            try #require(await BotsTest.waitUntil(.seconds(30)) {
                mac.seen("chat.send").count == 2 && HQMacOutbox.stored(accountId: account.id).isEmpty
            })
            try await Task.sleep(for: .milliseconds(350))
            let sent = mac.seen("chat.send")
            #expect(sent.map { $0["message"]?.string } == ["lantern", "kite"])
            #expect(Set(sent.compactMap { $0["idempotencyKey"]?.string }).count == 2)
            #expect(sent.allSatisfy { $0["sessionKey"]?.string == TalkingMac.chat && $0["expectedSessionId"]?.string == "s-1" })
            #expect(mac.seen("prompt.submit").isEmpty)
            #expect(first.queuedMessages.isEmpty && second.queuedMessages.isEmpty)
            #expect(first.deliveryWatches.isEmpty && second.deliveryWatches.isEmpty)
            #expect(lost.count(accountId: account.id) == 0)
        }

        @Test(arguments: ["truncated", "archived"])
        func aWaitingMarkerCannotBlessAnUnprovenDurableRow(flag: String) throws {
            var row: [String: JSONValue] = ["role": "user", "row_id": 7, "content": "Keep the lantern",
                "display_metadata": ["submission_ids": ["hqm-waiting-demo", .string(HQMac.waitingMark)]]]
            row[flag] = true
            let raw = JSONValue.object(row)
            #expect(SendDelivery.visibleInputs(raw).isEmpty)
            let bubble = try #require(Hydration.fold([raw]).messages.first)
            #expect(bubble.rowId == 7)
            #expect(bubble.storedInputIds.isEmpty)
        }

        @Test(arguments: [true, false])
        func aMacSendKeepsItsIdentityWhileItsPlaceIsStillWaiting(waiting: Bool) throws {
            let id = "hqm-waiting-demo"
            let sent: JSONValue = ["id": .string(id), "waiting": .bool(waiting)]
            let message: JSONValue = ["role": "user", "content": [["type": "text", "text": "Keep the lantern"]],
                "timestamp": 1_790_000_000_000, "__openclaw": ["id": "m-1", "seq": 1, "sent": sent]]
            let page = OpenClawTranslation.historyPage(sessionKey: TalkingMac.chat, profile: "otto",
                payload: ["messages": [message]], requestedLimit: nil, requestedOffset: 0, hq: true)
            let row = try #require(page["messages"]?.array?.first)
            let bubble = try #require(Hydration.fold([row]).messages.first)
            #expect(bubble.plainText == "Keep the lantern")
            #expect(bubble.storedInputIds == [id] + (waiting ? [HQMac.waitingMark] : []))
            if waiting {
                #expect(bubble.rowId == nil, "the Mac has it, but no reply took it up yet")
                #expect(SendDelivery.visibleInputs(row).isEmpty, "a waiting bubble is not proof for ordinary-send recovery")
            } else {
                #expect(bubble.rowId != nil)
                #expect(SendDelivery.visibleInputs(row) == [id])
            }
        }
    }
}
