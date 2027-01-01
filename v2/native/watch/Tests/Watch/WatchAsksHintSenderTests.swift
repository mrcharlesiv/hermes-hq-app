import Foundation
import Testing
@testable import HermesHQNative

@Suite("Phone asks hints") @MainActor struct WatchAsksHintSenderTests {
    @Test func immediateDeduplicatedAndTrailingRateLimit() {
        var date = Date(timeIntervalSince1970: 100)
        var nonces: [String] = []
        let sender = WatchAsksHintSender { nonces.append($0) }
        sender.now = { date }
        sender.attention(identity: "owner|otto|chat|A")
        sender.attention(identity: "owner|otto|chat|A")
        #expect(nonces.count == 1)
        sender.attention(identity: "owner|otto|chat|B")
        sender.attention(identity: "owner|otto|chat|C")
        #expect(nonces.count == 1)
        date.addTimeInterval(1)
        sender.flush()
        #expect(nonces.count == 2)
        #expect(Set(nonces).count == 2)
        #expect(nonces.allSatisfy { UUID(uuidString: $0) != nil })
        // A replay after the rate window is still deduplicated.
        date.addTimeInterval(2)
        sender.attention(identity: "owner|otto|chat|A")
        #expect(nonces.count == 2)
        sender.attention(identity: "other-owner|otto|chat|A")
        #expect(nonces.count == 3)
    }

    @Test func repeatedRequestExpiresFromBoundedMemory() {
        var date = Date(timeIntervalSince1970: 100)
        var count = 0
        let sender = WatchAsksHintSender { _ in count += 1 }
        sender.now = { date }
        sender.attention(identity: "A")
        date.addTimeInterval(61)
        sender.attention(identity: "A")
        #expect(count == 2)
    }

    @Test(arguments: [true, false]) func transportCarriesOnlyNonceAndRetainsHandoff(reachable: Bool) {
        let nonce = UUID().uuidString
        let roster = Data("fixture-handoff".utf8)
        var contexts: [[String: Any]] = [], messages: [[String: Any]] = [], transfers: [[String: Any]] = []
        WatchAsksHintSender.deliver(nonce: nonce, reachable: reachable, context: [WatchHandoff.contextKey: roster],
            update: { contexts.append($0) }, transfer: { transfers.append($0) }, message: { messages.append($0) })
        #expect(contexts.count == 1)
        #expect(contexts[0][WatchHandoff.contextKey] as? Data == roster)
        #expect(Set(contexts[0].keys) == [WatchHandoff.contextKey, WatchAsksHint.key])
        #expect(messages.count == (reachable ? 1 : 0))
        #expect(transfers.isEmpty)
        if let message = messages.first {
            #expect(Set(message.keys) == [WatchAsksHint.key])
            #expect(WatchAsksHint.nonce(in: message) == nonce)
        }
    }

    @Test func theFirstPreviewsHandoffIsNotSentAgain() {
        var sent: [String: Any] = [:]
        WatchAsksHintSender.deliver(nonce: UUID().uuidString, reachable: false,
            context: ["hermesWatchHandoff": Data("fixture-with-a-refresh-cookie".utf8)],
            update: { sent = $0 }, transfer: { _ in }, message: { _ in })
        #expect(Set(sent.keys) == [WatchAsksHint.key])
    }

    @Test func contextFailureQueuesOnlyNonce() {
        var queued: [String: Any] = [:]
        let nonce = UUID().uuidString
        WatchAsksHintSender.deliver(nonce: nonce, reachable: false, context: [:],
            update: { _ in throw URLError(.notConnectedToInternet) }, transfer: { queued = $0 },
            message: { _ in Issue.record("Unreachable session must not use sendMessage") })
        #expect(Set(queued.keys) == [WatchAsksHint.key])
        #expect(WatchAsksHint.nonce(in: queued) == nonce)
    }

    @Test func handoffIncludesExactNotificationOwners() {
        let stored = StoredAccount(url: "https://studio.example.com", username: "fixture", cookies: [])
        let h = WatchSync.handoff(saved: .init(current: stored.key, accounts: [stored]), roster: nil)
        #expect(h.accounts[0].notificationOwner == PushPolicy.owner(url: stored.url, username: stored.username))
        #expect(h.accounts[0].notificationAccount == stored.gatewayAccount?.id)
    }
}
