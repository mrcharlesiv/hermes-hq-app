import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

extension UnconfirmedAfterReconnectReadTests {
    @Test func sameWordsFromAnotherDeviceLeaveTheResultUnknown() async throws {
        let lost = LostSends(base: BotsTest.tempDirectory())
        let (h, s, store) = try await open(lostSends: lost)
        timingOut(h)
        s.send(text)
        try #require(await waitUntil { marked(s) && s.reconcilingSends.isEmpty })
        let id = try #require(copies(s).first?.id)
        store.set(earlier() + [ChatRows.user(12, text, at: now + 2)])
        #expect(await s.checkDelivery(id) == nil)
        #expect(marked(s))
        #expect(lost.count(accountId: s.account.id) == 1)
        #expect(h.client.calls("prompt.submit").count == 1)
    }
}
