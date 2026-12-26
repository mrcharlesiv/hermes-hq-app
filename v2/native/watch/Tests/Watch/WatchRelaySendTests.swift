// [watch] #1149: what the iPhone checks before it sends a message the watch relays (`WatchRelaySend`). Each case
// stops before anything goes to a gateway. Made-up data.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("A relayed watch message is sent only where it was written") struct WatchRelaySendTests {
    private let chat = "20260101_090000_aa0001"

    private func roster(session: String) -> ShareRoster {
        ShareRoster(account: ShareSamples.key, url: ShareSamples.url, username: ShareSamples.username, limitBytes: 1_000_000,
                    bots: [ShareBot(key: ShareRules.key(profile: "otto"), name: "Otto", profile: "otto", session: session)], savedAt: 1)
    }

    private func relay(profile: String = "otto") -> WatchRelayMessage {
        WatchRelayMessage(profile: profile, name: "Otto", text: "Water the fern", gateway: ShareSamples.key, id: "watch-0001",
                          ownerBinding: "binding", session: chat)
    }

    @Test func aBotTheRosterLacksIsNotSent() async {
        await #expect(throws: ShareFailure.noRoster) {
            try await WatchRelaySend.send(relay(profile: "ivy"), known: roster(session: chat), stillCurrent: { _ in true })
        }
    }

    @Test func aChangedGatewayOrSignInSendsNothing() async {
        await #expect(throws: ShareFailure.otherAccount) {
            try await WatchRelaySend.send(relay(), known: roster(session: chat), stillCurrent: { _ in false })
        }
    }

    @Test func aBotChatThatMovedOnSendsNothing() async {
        await #expect(throws: ShareFailure.otherAccount) {
            try await WatchRelaySend.send(relay(), known: roster(session: "20260101_090000_aa0002"), stillCurrent: { _ in true })
        }
    }
}
