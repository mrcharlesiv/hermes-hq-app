import Foundation
import Testing
@testable import HermesWatch

@Suite("Mirrored asks notifications are review-only") @MainActor struct WatchNotificationTargetTests {
    private final class Relay: WatchRelay {
        func send(_ message: WatchRelayMessage) async throws {}
    }
    private func account(_ id: String, owner: String) -> WatchAccount {
        WatchAccount(id: id, label: "Studio", url: "https://studio.example.com", bearer: "fixture",
            bots: [.init(profile: "otto", name: "Otto", session: "local-chat")],
            notificationOwner: owner, notificationAccount: "local-" + id)
    }
    private func info(kind: String = "approval", owner: String = "owner-a", session: String = "local-chat") -> [AnyHashable: Any] {
        ["dispatch": ["kind": kind, "account": owner, "session": session, "profile": "otto", "request": "ask-a"]]
    }
    @Test(arguments: ["approval", "approval.request", "input"]) func routesToExactOwner(kind: String) throws {
        let h = WatchHandoff(current: "b", accounts: [account("a", owner: "owner-a"), account("b", owner: "owner-b")])
        let target = try #require(WatchNotificationTarget(info(kind: kind)))
        let resolved = try #require(target.resolve(in: h))
        #expect(resolved.account.id == "a")
        #expect(resolved.bot.profile == "otto")
    }
    @Test func removedOwnerAndStaleChatCannotBorrowAnotherBot() throws {
        let h = WatchHandoff(current: "b", accounts: [account("b", owner: "owner-b")])
        #expect(try #require(WatchNotificationTarget(info())).resolve(in: h) == nil)
        #expect(try #require(WatchNotificationTarget(info(owner: "owner-b", session: "old-chat"))).resolve(in: h) == nil)
        var signedOut = account("a", owner: "owner-a"); signedOut.bearer = nil
        #expect(try #require(WatchNotificationTarget(info())).resolve(in: .init(current: "a", accounts: [signedOut])) == nil)
    }
    @Test func unscopedCollisionFailsClosedButUniqueLegacyChatCanOpen() throws {
        let target = try #require(WatchNotificationTarget(["kind": "input", "session": "local-chat", "profile": "otto"]))
        #expect(target.resolve(in: .init(current: "a", accounts: [account("a", owner: "a"), account("b", owner: "b")])) == nil)
        #expect(target.resolve(in: .init(current: "a", accounts: [account("a", owner: "a")]))?.account.id == "a")
    }
    @Test func localAccountScopeAndMalformedPayloads() throws {
        let target = try #require(WatchNotificationTarget(["kind": "approval.request", "session": "local-chat", "gatewayAccountId": "local-b"]))
        #expect(target.resolve(in: .init(current: "a", accounts: [account("a", owner: "a"), account("b", owner: "b")]))?.account.id == "b")
        #expect(WatchNotificationTarget(["kind": "read", "session": "local-chat"]) == nil)
        #expect(WatchNotificationTarget(["kind": "tasks.changed", "session": "local-chat"]) == nil)
        #expect(WatchNotificationTarget(["kind": "input", "session": "local-chat", "seal": [:]]) == nil)
        #expect(WatchNotificationTarget(["dispatch": ["kind": "input", "session": "local-chat", "settled": true]]) == nil)
    }
    // A reply alert: `turnDone` from the push plugin (dispatch: kind, session, profile, account), `message.complete`
    // from the alert the iPhone posts itself (`NotificationText.localInfo`).
    @Test(arguments: ["turnDone", "message.complete"]) func aReplyOpensItsBotChat(kind: String) throws {
        let h = WatchHandoff(current: "b", accounts: [account("a", owner: "owner-a"), account("b", owner: "owner-b")])
        // Two gateways, the same bot name and the same chat id: the owner the alert names decides.
        let named = try #require(WatchNotificationTarget(info(kind: kind)))
        let resolved = try #require(named.resolve(in: h))
        #expect(resolved.account.id == "a")
        #expect(resolved.bot.name == "Otto")
        let namedOther = try #require(WatchNotificationTarget(info(kind: kind, owner: "owner-b")))
        let other = try #require(namedOther.resolve(in: h))
        #expect(other.account.id == "b")
        // Without an owner both match: the bots list, never a guess.
        let unscoped = try #require(WatchNotificationTarget(["kind": kind, "session": "local-chat", "profile": "otto"]))
        #expect(unscoped.resolve(in: h) == nil)
        // The iPhone's own alert for a gateway in the background names the account.
        let local = try #require(WatchNotificationTarget(["kind": kind, "session": "runtime-1", "stored": "local-chat",
                                                          "profile": "otto", "gatewayAccountId": "local-b"]))
        #expect(local.resolve(in: h)?.account.id == "b")
    }
    @Test func aReplyFromAChatThatMovedOnOpensTheList() throws {
        var moved = account("a", owner: "owner-a"); moved.bots[0].session = "newer-chat"
        let h = WatchHandoff(current: "a", accounts: [moved])
        #expect(try #require(WatchNotificationTarget(info(kind: "turnDone"))).resolve(in: h) == nil)
    }
    @Test func aReplyCarriesNoChoiceAndKeepsTheSealAndSettledRules() {
        var loaded = info(kind: "turnDone")
        var dispatch = loaded["dispatch"] as! [String: Any]
        dispatch["choice"] = "once"; dispatch["token"] = "t"
        loaded["dispatch"] = dispatch
        #expect(WatchNotificationTarget(loaded) == WatchNotificationTarget(info(kind: "turnDone")))
        #expect(WatchNotificationTarget(["kind": "turnDone", "session": "local-chat", "seal": [:]]) == nil)
        #expect(WatchNotificationTarget(["dispatch": ["kind": "turnDone", "account": "o", "session": "s", "settled": true]]) == nil)
        // A push that names no owner, or an empty one, is not resolved.
        #expect(WatchNotificationTarget(["dispatch": ["kind": "turnDone", "session": "local-chat", "profile": "otto"]]) == nil)
    }

    @Test func aReplyTapPicksTheGatewayTheAlertNames() throws {
        let defaults = try #require(UserDefaults(suiteName: "WatchNotificationTargetTests-\(UUID().uuidString)"))
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: {
            LiveWatchConversationSource(account: $0, relay: Relay(), fetch: { _ in throw URLError(.cancelled) })
        })
        var other = account("b", owner: "owner-b"); other.rosterKnown = true   // as the iPhone says for a saved roster
        store.take(WatchHandoff(current: "a", accounts: [account("a", owner: "owner-a"), other]))
        let target = try #require(WatchNotificationTarget(info(kind: "turnDone", owner: "owner-b")))
        #expect(store.notificationBot(target)?.name == "Otto")
        #expect(store.readingGateway?.id == "b")
        #expect(store.notificationBot(try #require(WatchNotificationTarget(info(kind: "turnDone", session: "older")))) == nil)
    }

    @Test func duplicateContextAndMessageCopiesIncludingReordering() {
        var inbox = WatchAsksHintInbox()
        let a = UUID().uuidString, b = UUID().uuidString
        let first = inbox.take(a), second = inbox.take(b), replay = inbox.take(a)
        let invalid = inbox.take("not-a-nonce"), missing = inbox.take(nil)
        #expect(first); #expect(second); #expect(!replay)
        #expect(!invalid); #expect(!missing)
    }
}
