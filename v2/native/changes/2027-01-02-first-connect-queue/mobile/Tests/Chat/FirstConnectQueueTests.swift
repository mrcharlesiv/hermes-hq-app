import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite(.serialized) struct FirstConnectQueueTests {
    @Test func aMessageQueuedBeforeTheFirstReadyStateGoesOut() async throws {
        let h = try ChatHarness()
        h.setPage("24", rows: [])
        h.client.setConnection(.connecting)
        let s = h.make()
        #expect(await h.open())
        h.client.onCall { method, _ in method == "prompt.submit" ? ["status": "streaming"] : [:] }
        let record = try #require(VoiceChatRecord.message([.init(user: true, text: "Is the greenhouse warm?"),
                                                           .init(user: false, text: "Yes, 21 degrees.")], seconds: 65))
        s.sendVoiceRecord(record)
        #expect(h.client.calls("prompt.submit").isEmpty)
        #expect(s.queuedMessages.count == 1)
        h.client.setConnection(.ready)
        #expect(await waitUntil { h.client.calls("prompt.submit").count == 1 })
        #expect(s.queuedMessages.isEmpty)
    }
}
