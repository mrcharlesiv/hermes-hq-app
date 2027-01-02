// [watch] #1149: what of a sign-in leaves the iPhone for the watch. Only what runs out by itself does: never a refresh
// cookie, a refresh token or a Cloudflare Access key, whatever the kind of sign-in. The iPhone renews what has run out
// when the watch asks. Made-up gateways and secrets only.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Only a short-lived sign-in goes to the watch") @MainActor struct WatchSignInTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let secrets = ["refresh-cookie", "provider-cookie", "other-cookie", "refresh-token", "access-id", "access-secret"]

    private func cookies(prefix: String = "", gateway: String = "", access: String = "short-1", until: Double? = 1_800_040_000) -> [SavedCookie] {
        func cookie(_ name: String, _ value: String, _ expires: Double?) -> SavedCookie {
            SavedCookie(name: prefix + name + gateway, value: value, domain: "hermes.example.com", expires: expires, secure: !prefix.isEmpty)
        }
        return [cookie("hermes_session_at", access, until), cookie("hermes_session_rt", "refresh-cookie", 1_802_000_000),
                cookie("hermes_session_provider", "provider-cookie", 1_802_000_000), cookie("hermes_webapp_signin", "marker-1", 1_802_000_000),
                SavedCookie(name: "proxy_session", value: "other-cookie", domain: "hermes.example.com")]
    }
    private var tokens: NousTokens {
        NousTokens(accessToken: "short-token", refreshToken: "refresh-token", expiresAt: 1_800_003_600, userId: "user-1", obtainedAt: 1_800_000_000)
    }
    private var accessKeys: CloudflareAccess? { CloudflareAccess(clientId: "access-id", clientSecret: "access-secret") }
    private var tunnel: SSHTunnel {
        SSHTunnel(host: "ssh.example.com", port: 22, user: "me", remotePort: 9119, localPort: 19119,
                  privateKey: Data(repeating: 1, count: 32), hostKey: "ssh-ed25519 AAAAexample")
    }
    private func sent(_ account: StoredAccount) throws -> (account: WatchAccount, text: String) {
        let handoff = WatchSync.handoff(saved: SavedAccounts(current: account.key, accounts: [account]), roster: nil)
        return (try #require(handoff.accounts.first), String(decoding: try handoff.encoded(), as: UTF8.self))
    }

    @Test(arguments: [("", ""), ("__Host-", ""), ("__Secure-", "_studio"), ("", "_studio")])
    func aPasswordSignInGivesItsAccessCookieAndTheMarkerBesideIt(_ prefix: String, _ gateway: String) throws {
        let given = try sent(StoredAccount(url: "https://hermes.example.com", username: "me", cookies: cookies(prefix: prefix, gateway: gateway)))
        #expect(given.account.cookies.map(\.value) == ["short-1", "marker-1"])
        #expect(given.account.cookies.first?.expires == 1_800_040_000)
        for secret in Self.secrets { #expect(!given.text.contains(secret), "\(secret)") }
    }

    @Test func aPasswordSignInWithoutAnAccessCookieGivesNothing() throws {
        let rest = cookies().filter { $0.name != "hermes_session_at" }
        #expect(try sent(StoredAccount(url: "https://hermes.example.com", username: "me", cookies: rest)).account.cookies.isEmpty)
    }

    @Test func aNousSignInGivesItsAccessTokenOnly() throws {
        let given = try sent(StoredAccount(url: "https://hermes.example.com", username: "nous:user-1", cookies: cookies(), nous: tokens))
        #expect(given.account.bearer == "short-token" && given.account.bearerExpiresAt == 1_800_003_600)
        #expect(given.account.cookies.isEmpty)
        for secret in Self.secrets { #expect(!given.text.contains(secret), "\(secret)") }
    }

    @Test func aGatewayBehindCloudflareAccessOrATunnelGivesNoSignInAtAll() throws {
        for nous in [nil, tokens] {
            let name = nous == nil ? "me" : "nous:user-1"
            let access = try sent(StoredAccount(url: "https://hermes.example.com", username: name, cookies: cookies(), nous: nous, access: accessKeys))
            #expect(access.account.behindAccess == true && !access.account.hasSession && access.account.bots.isEmpty)
            let ssh = try sent(StoredAccount(url: "http://127.0.0.1:19119", username: name, cookies: cookies(), nous: nous, access: accessKeys, ssh: tunnel))
            #expect(ssh.account.overSSH && !ssh.account.hasSession)
            for text in [access.text, ssh.text] {
                for secret in Self.secrets + ["short-1", "marker-1", "short-token"] { #expect(!text.contains(secret), "\(secret)") }
            }
        }
    }

    // MARK: What really goes to WatchConnectivity, and renewal

    private final class Rig {
        var saved: SavedAccounts
        var contexts: [[String: Any]] = []
        var renewed: [String] = []
        init(_ accounts: [StoredAccount]) { saved = SavedAccounts(current: accounts.first?.key, accounts: accounts) }
    }

    private func sync(_ rig: Rig, renew: @escaping @MainActor (StoredAccount) async -> Void) -> WatchSync {
        let sync = WatchSync()
        sync.watchPresent = { true }
        sync.deliver = { rig.contexts.append($0) }
        sync.transferFace = { _, _ in }
        sync.savedAccounts = { (rig.saved, false) }
        sync.clock = { Self.now }
        sync.renewSignIn = { rig.renewed.append($0.key); await renew($0) }
        return sync
    }

    @Test func aSignInThatHasRunOutIsRenewedBeforeTheWatchIsAnswered() async throws {
        let over = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: cookies(until: 1_799_999_999))
        let fresh = StoredAccount(url: "https://studio.example.com", username: "me", cookies: cookies(access: "short-other"))
        let hidden = StoredAccount(url: "https://lab.example.com", username: "me", cookies: cookies(until: 1), access: accessKeys)
        let rig = Rig([over, fresh, hidden])
        let after = cookies(access: "short-2")
        let sync = sync(rig) { stored in rig.saved.update(stored.key) { $0.cookies = after } }
        let reply = await sync.renewAndAnswerHandoffRequest()
        #expect(rig.renewed == [over.key])                         // one that still works, or never goes, is left alone
        let answer = try #require(WatchHandoffRequest.handoff(in: reply))
        #expect(WatchHandoff.decode(answer)?.active?.cookies.first?.value == "short-2")
        let context = try #require(rig.contexts.last)
        #expect(Set(context.keys) == [WatchHandoff.contextKey] && WatchHandoff.contextKey != "hermesWatchHandoff")
        for data in [answer, try #require(context[WatchHandoff.contextKey] as? Data)] {
            let text = String(decoding: data, as: UTF8.self)
            for secret in Self.secrets { #expect(!text.contains(secret), "\(secret)") }
        }
    }

    @Test func aSlowRenewalDoesNotHoldTheAnswerAndIsNotStartedTwice() async throws {
        let rig = Rig([StoredAccount(url: "https://hermes.example.com", username: "me", cookies: cookies(until: 1_799_999_999))])
        let sync = sync(rig) { _ in try? await Task.sleep(for: .milliseconds(600)) }
        let began = ContinuousClock.now
        _ = await sync.renewAndAnswerHandoffRequest(limit: .milliseconds(20))
        let reply = await sync.renewAndAnswerHandoffRequest(limit: .milliseconds(20))
        #expect(began.duration(to: .now) < .milliseconds(500))
        #expect(rig.renewed.count == 1 && WatchHandoffRequest.handoff(in: reply) != nil)
    }

    @Test func aNousTokenInItsLastMinuteIsRenewedAndOneWithoutARefreshTokenIsNot() {
        var account = StoredAccount(url: "https://hermes.example.com", username: "nous:user-1", nous: tokens)
        #expect(!WatchSignIn.ranOut(account, now: Self.now))
        #expect(WatchSignIn.ranOut(account, now: Self.now.addingTimeInterval(3_600)))
        account.nous?.refreshToken = ""
        #expect(!WatchSignIn.ranOut(account, now: Self.now.addingTimeInterval(3_600)))
    }

    // MARK: The same sign-in

    @Test func theWatchsHandleForASignInOutlivesItsRenewalButNotANewSignIn() throws {
        let name = "watch-sign-in-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var account = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: cookies())
        account.sessionIncarnation = "sign-in-1"
        let handle = try #require(WatchOwnerResolver.binding(for: account, defaults: defaults))
        account.cookies = cookies(access: "short-2")
        #expect(WatchOwnerResolver.validates(handle, for: account, defaults: defaults))
        #expect(WatchOwnerResolver.binding(for: account, defaults: defaults) == handle)
        account.sessionIncarnation = "sign-in-2"
        #expect(!WatchOwnerResolver.validates(handle, for: account, defaults: defaults))
        #expect(WatchOwnerResolver.binding(for: account, defaults: defaults) != handle)
    }
}
