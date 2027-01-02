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

    // MARK: The sign-in changes while the message is on its way

    private enum Meanwhile { case renewed, signedInAgain, signedOut, switchedGateway }

    /// One relayed message against a stand-in gateway and a Keychain item of the test's own. `change` happens once the
    /// chat has been opened, right before the last check and `prompt.submit`.
    private func send(signInID: String?, meanwhile change: Meanwhile) async throws -> (failure: ShareFailure?, submitted: Int) {
        let name = "watch-relay-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let vault = AccountVault(service: "tests.\(name)", signedOutKey: name)
        defer { defaults.removePersistentDomain(forName: name); vault.removeAll() }
        let gateway = ShareStubGateway()
        let known = gateway.roster()
        func cookies(_ value: String) -> [SavedCookie] {
            [SavedCookie(name: "hermes_session_at", value: "access-" + value, domain: gateway.host),
             SavedCookie(name: "hermes_session_rt", value: "refresh-" + value, domain: gateway.host)]
        }
        var signedIn = StoredAccount(url: gateway.url, username: ShareSamples.username, cookies: cookies("1"))
        signedIn.sessionIncarnation = signInID
        try vault.save(signedIn)
        let account = signedIn, key = signedIn.key
        let bot = ShareSamples.bot()
        let relay = WatchRelayMessage(profile: bot.profile, name: bot.name, text: "Water the fern", gateway: key, id: "watch-0002",
                                      ownerBinding: WatchOwnerResolver.binding(for: signedIn, defaults: defaults), session: bot.session)
        let next = cookies("2")
        gateway.beforeAnswer { _, label in
            guard label == "session.resume" else { return }
            switch change {
            case .renewed: _ = try? vault.update(key) { $0.cookies = next }
            case .signedInAgain:
                var again = account
                again.cookies = next
                again.sessionIncarnation = UUID().uuidString
                try? vault.save(again)
            case .signedOut: _ = try? vault.update(key) { $0.cookies = nil }
            case .switchedGateway:
                try? vault.save(StoredAccount(url: "https://other.example.com", username: "me", cookies: next))
            }
        }
        nonisolated(unsafe) let suite = defaults
        let failure = await shareFailure {
            try await WatchRelaySend.send(relay, sender: gateway.sender(gateway.keychain()), known: known,
                                          stillCurrent: { WatchRelaySend.validates($0, vault: vault, roster: known, defaults: suite) },
                                          target: { WatchRelaySend.target(of: $0, vault: vault, roster: known) })
        }
        return (failure, gateway.count("prompt.submit"))
    }

    @Test(arguments: ["sign-in-1", nil]) func aSignInRenewedOnTheWayStillSendsOnce(_ signInID: String?) async throws {
        let sent = try await send(signInID: signInID, meanwhile: .renewed)
        #expect(sent.failure == nil && sent.submitted == 1)
    }

    @Test(arguments: ["sign-in-1", nil]) func aNewSignInASignOutOrAnotherGatewayOnTheWaySendsNothing(_ signInID: String?) async throws {
        for change in [Meanwhile.signedInAgain, .signedOut, .switchedGateway] {
            let sent = try await send(signInID: signInID, meanwhile: change)
            #expect(sent.failure == .otherAccount && sent.submitted == 0, "\(change)")
        }
    }
}
