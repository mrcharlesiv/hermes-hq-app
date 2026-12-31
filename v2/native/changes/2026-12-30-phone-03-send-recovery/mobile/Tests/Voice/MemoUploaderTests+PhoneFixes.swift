import Foundation
import Testing
@testable import HermesHQNative

extension MemoUploaderTests {
    @Test(arguments: [false, true]) func memoWaitsForTypedDelivery(proof: Bool) async throws {
        let (client, memo) = try setUp()
        let s = await session(client)
        defer { s.stopObserving() }
        let item = QueuedMessage(id: "queued-first", text: "First")
        if proof {
            s.deliveryWatches[item.bubbleID] = DeliveryWatch(input: "hq-" + item.bubbleID, stored: stored, holdsQueue: true,
                                                            runtime: s.runtimeSessionId, expires: .now + .seconds(30))
        } else {
            let retry = SendRetry(s, item: item, queued: false, auto: false, context: nil)
            retry.phase = .waiting
            s.sendRetries[item.bubbleID] = retry
        }
        try #require(s.deliveryHeld && !s.isRunning)
        s.sendMemo(memo, text: "Second")
        #expect(s.queuedMessages.first?.memo?.path == memo.path)
        #expect(s.memoSends.isEmpty)
        #expect(client.entries("rpc prompt.submit").isEmpty)
    }

    @Test func aMemoCannotJumpAnEarlierTextOrBeOvertakenByANewerOne() async throws {
        let (client, memo) = try setUp()
        let s = await session(client)
        s.send("Begin")
        s.send("Before", mode: .queue)
        s.sendMemo(memo, text: "Middle", attachments: [], mode: .auto)
        s.send("After", mode: .steer)
        await s.typedSteerChain?.value
        #expect(s.queuedMessages.map(\.text) == ["Before", "Middle", "After"])
        #expect(s.queuedMessages.compactMap(\.memo) == [memo])
        #expect(client.entries("rpc session.redirect").isEmpty && client.entries("rpc file.attach").isEmpty)
    }

    @Test func refusedMemoStaysAheadOfLaterCorrectionsAndQueueTaps() async throws {
        let (client, memo) = try setUp()
        client.onCall { method, params, attempt in
            if method == "session.redirect" { return ["status": "rejected", "delivered": false] }
            return try VoiceFakeClient.defaultCall(method, params, attempt)
        }
        let s = await session(client)
        s.send("Begin")
        s.sendMemo(memo, text: "Voice")
        s.send("Correction")
        s.send("Last", mode: .queue)
        await s.typedSteerChain?.value
        #expect(s.queuedMessages.map(\.text) == ["Voice", "Correction", "Last"])
        #expect(s.queuedMessages.first?.memo == memo)
        #expect(client.entries("rpc session.redirect").count == 1)
        #expect(client.entries("rpc file.attach").count == 1)
    }
}
