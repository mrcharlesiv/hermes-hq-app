// [watch] What the iPhone hands the Apple Watch (WatchSync.handoff): only Hermes gateways, only what a request needs,
// never a Nous refresh token, the current gateway's bots alone. Made-up gateways and secrets only.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Watch handoff from the iPhone")
struct WatchSyncTests {
    private let cookie = SavedCookie(name: "hermes_session_at", value: "cookie-1", domain: "hermes.example.com", path: "/",
                                     expires: 1_900_000_000, secure: true)

    private func bot(_ id: String, _ name: String, session: String?, hidden: Bool = false, unread: Bool = false) -> Bot {
        Bot(id: id, name: name, role: nil, preview: nil, lastActive: nil, isWorking: false, unread: unread, pinned: false,
            pinOrder: nil, sectionName: nil, hidden: hidden, canonicalSessionId: session, head: nil)
    }

    @Test func everyHermesGatewayGoesWithOnlyWhatARequestNeeds() throws {
        let password = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [cookie], label: "Studio",
                                     access: CloudflareAccess(clientId: "id.access", clientSecret: "secret-1"))
        let nous = StoredAccount(url: "https://nous.example.com", username: "nous:user-1",
                                 cookies: [cookie],
                                 nous: NousTokens(accessToken: "access-1", refreshToken: "refresh-1", expiresAt: 1_900_000_000,
                                                  userId: "user-1", obtainedAt: nil))
        let openclaw = StoredAccount(url: "https://claw.example.com", username: "openclaw", engine: .openclaw)
        let saved = SavedAccounts(current: password.key, accounts: [password, nous, openclaw])
        let roster = WatchSyncRoster(account: password.key, bots: [
            bot("otto", "Otto", session: "20260101_090000_aa0001", unread: true),
            bot("wren", "Wren", session: nil, hidden: true),
            bot("ivy", "Ivy", session: "20260101_090000_aa0003")
        ])

        let handoff = WatchSync.handoff(saved: saved, roster: roster)
        #expect(handoff.accounts.count == 2)                       // OpenClaw speaks another protocol
        #expect(handoff.current == password.key)
        let first = try #require(handoff.active)
        #expect(first.label == "Studio")
        #expect(first.url == "https://hermes.example.com")
        #expect(first.cookies == [WatchCookie(name: "hermes_session_at", value: "cookie-1", domain: "hermes.example.com",
                                              path: "/", expires: 1_900_000_000, secure: true)])
        #expect(first.bearer == nil)
        #expect(first.access?.clientId == "id.access")
        #expect(first.bots.map(\.profile) == ["otto", "ivy"])       // hidden bots stay off the watch
        #expect(first.bots.first?.unread == true)
        #expect(first.bots.first?.session == "20260101_090000_aa0001")

        let second = handoff.accounts[1]
        #expect(second.bearer == "access-1")
        #expect(second.bearerExpiresAt == 1_900_000_000)
        #expect(second.cookies.isEmpty)                             // a Nous account's requests carry only its token
        #expect(second.bots.isEmpty)                                // bots only for the current gateway
        let encoded = String(decoding: try handoff.encoded(), as: UTF8.self)
        #expect(!encoded.contains("refresh-1"))                     // the single-use refresh token never leaves
    }

    @Test func anSSHGatewayIsMarkedAndNothingSavedSendsAnEmptyHandoff() {
        let tunnel = SSHTunnel(host: "ssh.example.com", port: 22, user: "me", remotePort: 9119, localPort: 19119,
                               privateKey: Data(repeating: 1, count: 32), hostKey: "ssh-ed25519 AAAAexample")
        let ssh = StoredAccount(url: "http://127.0.0.1:19119", username: "me", cookies: [cookie], ssh: tunnel)
        let handoff = WatchSync.handoff(saved: SavedAccounts(current: ssh.key, accounts: [ssh]), roster: nil)
        #expect(handoff.accounts.first?.overSSH == true)
        #expect(handoff.routes == [.sshOnPhone])
        #expect(!String(decoding: (try? handoff.encoded()) ?? Data(), as: UTF8.self).contains("AQEB"))   // no key bytes
        #expect(WatchSync.handoff(saved: nil, roster: nil).accounts.isEmpty)
        #expect(WatchSync.handoff(saved: SavedAccounts(), roster: nil).current == nil)
    }

    @Test func signInsThatCannotBeReadAreNotHandedOverAsNobody() {
        let locked = WatchSync.read { () throws(GatewayFailure) in throw .keychainLocked }
        #expect(locked.saved == nil && locked.unread)
        let nobody = WatchSync.read { () throws(GatewayFailure) in nil }
        #expect(nobody.saved == nil && !nobody.unread)
        #expect(WatchSync.handoff(saved: nil, roster: nil, accountsUnread: true).accountsUnread == true)
        #expect(WatchSync.handoff(saved: nil, roster: nil).accountsUnread == nil)
    }

    @Test func theDictationSettingIsPickedAsTheIPhonePicksItsWords() throws {
        // Words from this device only with Live Words on and Words From this device; otherwise Hermes transcribes.
        #expect(WatchDictationSource.phone(liveWordsOn: true, wordsFromDevice: true) == .device)
        #expect(WatchDictationSource.phone(liveWordsOn: true, wordsFromDevice: false) == .hermes)
        #expect(WatchDictationSource.phone(liveWordsOn: false, wordsFromDevice: true) == .hermes)
        #expect(WatchDictationSource.phone(liveWordsOn: false, wordsFromDevice: false) == .hermes)
        let handoff = WatchSync.handoff(saved: SavedAccounts(), roster: nil, dictation: .hermes)
        #expect(handoff.dictation == .hermes)
        #expect(String(decoding: try handoff.encoded(), as: UTF8.self).contains("\"dictation\":\"hermes\""))
        #expect(WatchHandoff.decode(try handoff.encoded())?.dictation == .hermes)
    }

    @Test func allGatewaysTogetherGoesWithTheIPhonesOrderOfGroups() throws {
        // The iPhone orders its groups by `GatewayAccount.id`; the watch knows gateways by `StoredAccount.key`.
        let first = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [cookie])
        let second = StoredAccount(url: "https://other.example.com", username: "me", cookies: [cookie])
        let secondId = try #require(second.gatewayAccount?.id)
        let saved = SavedAccounts(current: first.key, accounts: [first, second])
        let handoff = WatchSync.handoff(saved: saved, roster: nil, allGateways: true, gatewayOrder: [secondId, "not-saved|x"])
        #expect(handoff.allGateways == true)
        #expect(handoff.gatewayOrder == [second.key])               // renamed to the watch's ids, unknown ones dropped
        #expect(WatchAllGateways.ordered(handoff).map(\.id) == [second.key, first.key])
        #expect(WatchSync.handoff(saved: saved, roster: nil).allGateways == nil)   // not said: the watch keeps its default
    }

    @Test func theStarredModelsGoWithEachGatewayAndTheirLevels() throws {
        let password = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [cookie])
        let other = StoredAccount(url: "https://other.example.com", username: "me", cookies: [cookie])
        let saved = SavedAccounts(current: password.key, accounts: [password, other])
        let roster = WatchSyncRoster(account: password.key, bots: [bot("otto", "Otto", session: "20260101_090000_aa0001")])
        let models = [
            WatchSync.watchChoice(ModelChoice(id: "claude-opus-5-5", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic"),
                                  caps: nil),
            WatchSync.watchChoice(ModelChoice(id: "gpt-5.4", name: "GPT 5.4", provider: "openai"),
                                  caps: ModelCapabilities(reasoning: true, canDisableReasoning: false,
                                                          reasoningEfforts: ["low", " medium ", "high"])),
            WatchSync.watchChoice(ModelChoice(id: "flash-1", name: "Flash", provider: "openrouter"),
                                  caps: ModelCapabilities(reasoning: false, canDisableReasoning: nil))
        ]
        #expect(models[0].efforts == nil)                     // no catalog: the whole scale, as the chat's menu assumes
        #expect(models[0].canTurnOff)
        #expect(models[1].efforts == ["low", "medium", "high"])
        #expect(!models[1].canTurnOff)
        #expect(models[2].efforts == [])                      // doesn't think
        let handoff = WatchSync.handoff(saved: saved, roster: roster, models: [password.key: models])
        #expect(handoff.active?.models == models)
        #expect(handoff.accounts[1].models == nil)            // the other gateway had none sent (each has its own stars)
        let both = WatchSync.handoff(saved: saved, roster: roster, models: [password.key: models, other.key: [models[2]]])
        #expect(both.accounts[1].models == [models[2]])       // stars are per gateway: the watch's pick has its own
        let decoded = try #require(WatchHandoff.decode(try handoff.encoded()))
        #expect(decoded.active?.models?.map(\.key) == ["anthropic::claude-opus-5-5", "openai::gpt-5.4", "openrouter::flash-1"])
        #expect(WatchSync.handoff(saved: saved, roster: roster).active?.models == nil)
    }

    @Test func aRefusalIsSaidOnTheWatchInPlainWords() {
        #expect(WatchSync.words(.refused("Your gateway said: unknown reasoning value: x")) == "Your gateway said: unknown reasoning value: x")
        #expect(WatchSync.words(.noChat) == "Open this bot in HQ on your iPhone once, then try again.")
        #expect(WatchSync.words(.signedOut) == "Not changed. Open HQ on your iPhone and try again.")
        #expect(ShareChatSettings(info: ["model": "gpt-5.4", "provider": "openai", "reasoning_effort": "none"])
                == ShareChatSettings(model: "gpt-5.4", provider: "openai", reasoning: "none"))
    }

    @Test func theHandoffReadsBackOnTheWatchSide() throws {
        let saved = SavedAccounts(current: nil, accounts: [StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [cookie])])
        let handoff = WatchSync.handoff(saved: saved, roster: nil)
        #expect(WatchHandoff.decode(try handoff.encoded()) == handoff)
    }

    // MARK: Several gateways

    private func rosterFile(_ rows: [JSONValue]) -> RosterCacheFile { RosterCacheFile(at: 1_900_000_000_000, profiles: rows) }

    private func row(_ name: String, session: String?, hidden: Bool = false) -> JSONValue {
        var object: [String: JSONValue] = ["name": .string(name), "display_name": .string(name.capitalized)]
        if let session { object["canonical_session"] = ["id": .string(session), "message_count": 4] }
        if hidden { object["ui_meta"] = ["hermes-bots": ["hidden": true]] }
        return .object(object)
    }

    @Test func aGatewayThatIsNotInUseSendsItsLastSavedRoster() throws {
        let rows = WatchParkedRoster.rows(bots: try #require(WatchParkedRoster.bots(roster: rosterFile([
            row("juno", session: "20260101_090000_bb0001"), row("wren", session: nil, hidden: true),
            row("ivy", session: "20260101_090000_bb0003")
        ]), state: nil)))
        #expect(Set(rows.map(\.profile)) == ["juno", "ivy"])                    // hidden bots stay off the watch
        #expect(rows.first { $0.profile == "juno" }?.session == "20260101_090000_bb0001")
        #expect(rows.first { $0.profile == "juno" }?.name == "Juno")
        #expect(WatchParkedRoster.bots(roster: nil, state: nil) == nil)           // never opened here
        #expect(WatchParkedRoster.bots(roster: rosterFile([]), state: nil) == nil)
    }

    @Test func theHandoffCarriesEachGatewaysBotsAndSaysWhichHaveNone() throws {
        let one = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [cookie], label: "Demo")
        let two = StoredAccount(url: "https://studio.example.com", username: "me", cookies: [cookie], label: "Studio")
        let never = StoredAccount(url: "https://lab.example.com", username: "me", cookies: [cookie], label: "Lab")
        let tunnel = SSHTunnel(host: "ssh.example.com", port: 22, user: "me", remotePort: 9119, localPort: 19119,
                               privateKey: Data(repeating: 1, count: 32), hostKey: "ssh-ed25519 AAAAexample")
        let ssh = StoredAccount(url: "http://127.0.0.1:19119", username: "me", cookies: [cookie], label: "Tunnel", ssh: tunnel)
        let saved = SavedAccounts(current: one.key, accounts: [one, two, never, ssh])
        let live = WatchSyncRoster(account: one.key, bots: [bot("otto", "Otto", session: "20260101_090000_aa0001")])
        let parked = [two.key: [WatchRosterBot(profile: "juno", name: "Juno", session: "20260101_090000_bb0001")]]
        let handoff = WatchSync.handoff(saved: saved, roster: live, parked: parked)

        #expect(handoff.accounts.map(\.label) == ["Demo", "Studio", "Lab", "Tunnel"])
        #expect(handoff.accounts.map { $0.bots.map(\.profile) } == [["otto"], ["juno"], [], []])
        #expect(handoff.accounts.map(\.rosterKnown) == [true, true, false, false])
        #expect(handoff.accounts[3].overSSH)
        #expect(WatchHandoff.decode(try handoff.encoded()) == handoff)
    }

    @Test func theCurrentGatewayFallsBackToItsSavedRosterUntilTheBotsListIsLoaded() {
        let one = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [cookie])
        let saved = SavedAccounts(current: one.key, accounts: [one])
        let handoff = WatchSync.handoff(saved: saved, roster: nil,
                                        parked: [one.key: [WatchRosterBot(profile: "otto", name: "Otto")]])
        #expect(handoff.active?.bots.map(\.profile) == ["otto"])
        #expect(handoff.active?.rosterKnown == true)
    }

    @Test func aHandoffOverTheBudgetDropsTheOtherGatewaysBiggestRosterFirst() {
        let one = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [cookie])
        let two = StoredAccount(url: "https://studio.example.com", username: "me", cookies: [cookie])
        let three = StoredAccount(url: "https://lab.example.com", username: "me", cookies: [cookie])
        func bots(_ count: Int) -> [WatchRosterBot] {
            (0..<count).map { WatchRosterBot(profile: "bot\($0)", name: "Bot \($0)", session: "20260101_090000_\(String(format: "%06d", $0))") }
        }
        let saved = SavedAccounts(current: one.key, accounts: [one, two, three])
        let parked = [one.key: bots(40), two.key: bots(40), three.key: bots(5)]
        let full = WatchSync.handoff(saved: saved, roster: nil, parked: parked)
        #expect(full.accounts.allSatisfy { $0.rosterKnown == true })
        let size = (try? full.encoded().count) ?? 0
        let fitted = WatchSync.fit(full, budget: size - 1)
        #expect(fitted.accounts[1].bots.isEmpty && fitted.accounts[1].rosterKnown == false)   // the biggest other one
        #expect(fitted.accounts[0].bots.count == 40)                                          // the current one stays
        #expect(fitted.accounts[2].bots.count == 5)
        #expect(WatchSync.fit(full, budget: 1).accounts[0].bots.count == 40)                  // never the current one's
    }
}
