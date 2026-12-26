import Foundation
import Testing
@testable import HermesHQNative

@Suite("Watch Handoff opens a chat") @MainActor
struct WatchOpenRoutingTests {
    private func account(_ user: String, cookie: String = "sample-session") -> StoredAccount {
        StoredAccount(url: "https://hermes.example.com", username: user,
                      cookies: [.init(name: "hermes_session_at", value: cookie, domain: "hermes.example.com", path: "/")])
    }
    private func bot(_ id: String, session: String?) -> Bot {
        Bot(id: id, name: id.capitalized, role: nil, preview: nil, lastActive: nil, isWorking: false, unread: false, pinned: false,
            pinOrder: nil, sectionName: nil, hidden: false, canonicalSessionId: session, head: nil)
    }
    private func message(_ id: String, row: Int?) -> ChatMessage {
        ChatMessage(id: id, role: .assistant, parts: [], timestamp: nil, rowId: row)
    }

    @Test func keychainRestorationThroughPhoneHandoffPreservesExactReviewReference() throws {
        let name = "watch-owner-restore-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let vault = AccountVault(service: "tests.watch.owner.\(UUID().uuidString)", signedOutKey: name)
        defer { defaults.removePersistentDomain(forName: name); vault.removeAll() }
        let a = account("first"), b = account("second")
        let store = AccountStore(vault: vault)
        try store.save(a)
        try store.save(b)
        let saved = try #require(try vault.load())
        let handoff = WatchSync.handoff(saved: saved, roster: nil, reviewDefaults: defaults)
        let decoded = try #require(WatchHandoff.decode(try handoff.encoded()))
        let owner = try #require(decoded.accounts.first { $0.id == b.key })
        let target = WatchOpenTarget(gateway: owner.id, profile: "otto", session: "same-chat", row: nil,
                                     ownerBinding: owner.reviewBinding, reviewRequest: "exact-request")
        let activity = NSUserActivity(activityType: WatchOpenTarget.activityType)
        activity.addUserInfoEntries(from: target.userInfo)
        let received = try #require(WatchOpenTarget(userInfo: activity.userInfo))
        let cold = try #require(WatchOpenRouting.resolve(received, accounts: saved.accounts, defaults: defaults))
        let restored = try #require(try vault.load())
        let warm = try #require(WatchOpenRouting.resolve(received, accounts: restored.accounts, defaults: defaults))
        #expect(cold == warm && cold.owner.accountID == b.gatewayAccount?.id)
        #expect(cold.reviewRequest == "exact-request" && cold.stored == "same-chat")
    }

    @Test func validationIsReadOnlyAndNeverIssuesOrRotatesAHandle() throws {
        let saved = account("first")
        let name = "watch-owner-validation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let before = defaults.dictionaryRepresentation() as NSDictionary
        #expect(!WatchOwnerResolver.validates(UUID().uuidString, for: saved, defaults: defaults))
        #expect(defaults.dictionaryRepresentation() as NSDictionary == before)
        let issued = try #require(WatchOwnerResolver.binding(for: saved, defaults: defaults))
        let record = defaults.dictionaryRepresentation() as NSDictionary
        #expect(!WatchOwnerResolver.validates(issued, for: account("first", cookie: "changed-session"), defaults: defaults))
        #expect(defaults.dictionaryRepresentation() as NSDictionary == record)
        #expect(WatchOwnerResolver.validates(issued, for: saved, defaults: defaults))
    }

    @Test func newlineKeyIsResolvedThroughSavedOwnerNotSeparatorSubstitution() throws {
        let saved = account("first")
        let owner = try #require(WatchOwnerResolver.resolve(saved.key, accounts: [saved]))
        #expect(owner.storedKey == saved.key)
        #expect(owner.accountID == saved.gatewayAccount?.id)
        #expect(owner.accountID != saved.key)
        #expect(WatchOwnerResolver.resolve(saved.gatewayAccount?.id, accounts: [saved]) == nil)
        #expect(WatchOwnerResolver.resolve(nil, accounts: [saved]) == nil)
    }

    @Test func sameHostDifferentUsersNeverShareAnOwner() throws {
        let a = account("first"), b = account("second")
        let owner = try #require(WatchOwnerResolver.resolve(b.key, accounts: [a, b]))
        #expect(owner.accountID == b.gatewayAccount?.id)
        #expect(owner.accountID != a.gatewayAccount?.id)
        #expect(WatchOwnerResolver.resolve(b.key, accounts: [a]) == nil)
        #expect(WatchOwnerResolver.resolve(a.key, accounts: [a, a]) == nil)
        #expect(WatchOwnerResolver.resolve(a.withoutSession.key, accounts: [a.withoutSession]) == nil)
    }

    @Test func identicalProfileSessionAndRequestIDsOnTwoGatewaysRouteToTappedOwner() throws {
        let a = account("first"), b = account("second")
        let name = "watch-owner-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let binding = try #require(WatchOwnerResolver.binding(for: b, defaults: defaults))
        let target = WatchOpenTarget(gateway: b.key, profile: "otto", session: "same-chat", row: nil,
                                     ownerBinding: binding, reviewRequest: "same-request")
        let route = try #require(WatchOpenRouting.resolve(target, accounts: [a, b], defaults: defaults))
        #expect(route.owner.accountID == b.gatewayAccount?.id)
        #expect(route.stored == "same-chat" && route.profile == "otto" && route.reviewRequest == "same-request")
        var wrong = target
        wrong.gateway = a.key
        #expect(WatchOpenRouting.resolve(wrong, accounts: [a, b], defaults: defaults) == nil)
    }

    @Test func coldAndWarmActivityDecodingPreserveTheExactCompressedTip() throws {
        let saved = account("first")
        let target = WatchOpenTarget(gateway: saved.key, profile: "otto", session: "compressed-tip", row: 14)
        let cold = try #require(WatchOpenTarget(userInfo: target.userInfo))
        let warm = try #require(WatchOpenTarget(userInfo: cold.userInfo))
        let first = try #require(WatchOpenRouting.resolve(cold, accounts: [saved]))
        let second = try #require(WatchOpenRouting.resolve(warm, accounts: [saved]))
        #expect(first == second && first.stored == "compressed-tip" && first.row == 14)
        #expect(WatchOpenRouting.resolve(cold, accounts: []) == nil)
    }

    @Test func signOutReloginAndChangedCredentialsRefuseOldReviewBinding() throws {
        let saved = account("first")
        let name = "watch-owner-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let binding = try #require(WatchOwnerResolver.binding(for: saved, defaults: defaults))
        let target = WatchOpenTarget(gateway: saved.key, profile: "otto", session: "chat", row: nil,
                                     ownerBinding: binding, reviewRequest: "request")
        #expect(WatchOpenRouting.resolve(target, accounts: [saved], defaults: defaults) != nil)
        #expect(WatchOpenRouting.resolve(target, accounts: [], defaults: defaults) == nil)
        WatchOwnerResolver.revoke(saved.key, defaults: defaults)
        #expect(WatchOwnerResolver.binding(for: saved, defaults: defaults) != binding)
        #expect(WatchOpenRouting.resolve(target, accounts: [saved], defaults: defaults) == nil)
        #expect(WatchOpenRouting.resolve(target, accounts: [account("first", cookie: "replacement-session")], defaults: defaults) == nil)
    }

    @Test func missingOrMalformedSessionNeverBorrowsFocusedBotsChat() {
        let bots = [bot("otto", session: "20260101_090000_aa0001")]
        #expect(WatchOpenRouting.stored(for: .init(gateway: nil, profile: "otto", session: "thread-9", row: nil), bots: bots) == "thread-9")
        #expect(WatchOpenRouting.stored(for: .init(gateway: nil, profile: "otto", session: nil, row: nil), bots: bots) == nil)
        #expect(WatchOpenRouting.stored(for: .init(gateway: nil, profile: "otto", session: "../x y", row: nil), bots: bots) == nil)
        #expect(WatchOpenRouting.resolve(.init(gateway: nil, profile: "otto", session: "thread-9", row: nil), accounts: [account("first")]) == nil)
    }

    @Test func reviewWireCarriesNoAnswerAndRejectsMissingBindings() throws {
        let handle = UUID().uuidString
        let target = WatchOpenTarget(gateway: "owner-key", profile: "otto", session: "chat", row: nil,
                                     ownerBinding: handle, reviewRequest: "request-a")
        #expect(WatchOpenTarget(userInfo: target.userInfo) == target)
        #expect(target.userInfo["answer"] == nil && target.userInfo["choice"] == nil && target.userInfo["command"] == nil)
        var info = target.userInfo
        info.removeValue(forKey: "ownerBinding")
        #expect(WatchOpenTarget(userInfo: info) == nil)
        info = target.userInfo
        info["v"] = 1
        #expect(WatchOpenTarget(userInfo: info) == nil)
        info = target.userInfo
        info["ownerBinding"] = "not-a-uuid"
        #expect(WatchOpenTarget(userInfo: info) == nil)
    }

    @Test func theActivityTypeIsListedInTheAppsInfoPlist() throws {
        let plist = try #require(Bundle.main.object(forInfoDictionaryKey: "NSUserActivityTypes") as? [String])
        #expect(plist.contains(WatchOpenTarget.activityType))
    }

    @Test func v3CardRoutesExactOwnerAndRefusesRevocation() throws {
        let saved = account("first"), other = account("second")
        let name = "watch-card-route-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let binding = try #require(WatchOwnerResolver.binding(for: saved, defaults: defaults))
        var target = WatchOpenTarget(gateway: saved.key, profile: "otto", session: "chat", row: nil, ownerBinding: binding)
        target.card = try #require(WatchCardLocator(row: 8, call: "call-a", revision: String(repeating: "a", count: 64)))
        let decoded = try #require(WatchOpenTarget(userInfo: target.userInfo))
        let route = try #require(WatchOpenRouting.resolve(decoded, accounts: [other, saved], defaults: defaults))
        #expect(route.card == target.card && route.owner.accountID == saved.gatewayAccount?.id && route.row == nil)
        var wrong = decoded; wrong.gateway = other.key
        #expect(WatchOpenRouting.resolve(wrong, accounts: [saved, other], defaults: defaults) == nil)
        WatchOwnerResolver.revoke(saved.key, defaults: defaults)
        #expect(WatchOpenRouting.resolve(decoded, accounts: [saved], defaults: defaults) == nil)
    }
}
