import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

/// A share nobody confirmed goes out by itself for an hour. After that its chat shows it with Send Again.
@Suite(.serialized) @MainActor struct ShareResendLimitTests {
    typealias Base = ShareSettleTests

    @Test(arguments: [3_000, 3_600, 7 * 3_600] as [TimeInterval], [false, true]) func onlyInsideTheHour(age: TimeInterval, photo: Bool) async throws {
        let box = Base.Box(), wire = Base.Wire(), client = FakeGatewayClient(ready: ["session_authority": true])
        let account = client.account.id
        let record = try Base.record(account, at: Date().addingTimeInterval(-age), photo: photo)
        try box.store.begin(record).release()
        Base.script(client, wire: wire)
        for _ in 0..<2 {
            await ShareRecovery.drain(store: box.store, client: client, login: Base.login, lost: box.lost, isCurrent: { true })
        }
        #expect(box.store.deliveryFiles(account: account).isEmpty)
        if age < 3_600 {
            #expect(client.calls("prompt.submit").count == 1 && box.lost.count(accountId: account) == 0)
            return
        }
        #expect(client.calls("prompt.submit").isEmpty && box.lost.count(accountId: account) == 1)

        // The app was closed in between: only what is on disk counts.
        let chat = LiveChatSession(client: client, account: client.account, profile: "ivy", storedSessionId: record.target,
                                   title: "Ivy", head: nil, cache: makeTempCache(), resolveSessionId: nil, lastActive: nil)
        chat.lostSends = LostSends(base: box.folder.appending(path: "journal"))
        chat.deliveryLogin = { Base.login }
        chat.start()
        defer { chat.stopObserving() }
        try #require(await waitUntil { chat.openSettled && chat.messages.contains { $0.sendsAgain } })
        chat.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(client.calls("prompt.submit").isEmpty)
        let bubble = try #require(chat.messages.first { $0.sendsAgain })
        chat.retryAction(.again, id: bubble.id)
        try #require(await waitUntil { chat.lostSends?.count(accountId: account) == 0 })
        let sent = client.calls("prompt.submit").map(\.params)
        #expect(sent.count == 1 && sent.first?["submission_id"]?.string == Base.input(record))
        #expect((sent.first?["attachments"]?.array?.count ?? 0) == (photo ? 1 : 0))
    }
}
