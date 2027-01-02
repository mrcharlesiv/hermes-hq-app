// [watch] How the iPhone sends a message the Apple Watch relays (#1149): on the Share extension's road (`ShareSender`),
// into the bot's own Bot Chat from the roster the Ask Bot shortcut reads (`AskRoster`). A relayed message names the
// gateway, the chat and the sign-in it was written for; all three are checked here and again right before
// `prompt.submit`, so a switch of gateway or a new sign-in in between sends nothing. The send itself may renew the
// sign-in on its way (new cookies or a new token for the same sign-in): that is not a new one, and the message goes.

import Foundation

enum WatchRelaySend {
    /// Who the iPhone is signed in as, and the bot's Bot Chat there: the same before and after a renewal.
    nonisolated struct Target: Equatable, Sendable {
        let gateway: String
        let signIn: String
        let session: String
    }

    /// `stillCurrent` is asked twice: before anything is sent, and by the sender right before `prompt.submit`. There, a
    /// sign-in renewed by this very send still counts when `target` is what it was at the start.
    @discardableResult
    static func send(_ relay: WatchRelayMessage, sender: ShareSender = ShareSender(), known: ShareRoster? = nil,
                     stillCurrent: @escaping @Sendable (WatchRelayMessage) -> Bool = { WatchRelaySend.validates($0) },
                     target current: @escaping @Sendable (WatchRelayMessage) -> Target? = { WatchRelaySend.target(of: $0) }) async throws -> ShareResult {
        let admitted = current(relay)
        let roster = known ?? AskRoster.read()
        guard let target = roster?.bots.first(where: { $0.profile == relay.profile }) else { throw ShareFailure.noRoster }
        guard stillCurrent(relay), target.session == relay.session else { throw ShareFailure.otherAccount }
        var request = ShareRequest(bot: target, message: relay.text, limit: roster?.limitBytes ?? ShareRules.defaultLimitBytes)
        request.origin = relay.origin
        request.authorizeDispatch = { stillCurrent(relay) || (admitted != nil && current(relay) == admitted) }
        // The watch's own id: Hermes then keeps a repeat of this message as the same one (`WatchSubmission`).
        request.submissionID = relay.id.map(WatchSubmission.phone)
        do {
            let result = try await sender.send(request, roster: roster)
            AppLog.note("watch", "relay sent (\(result.status))")
            return result
        } catch let failure as ShareFailure {
            AppLog.note("watch", "relay: \(failure.name)")
            throw failure
        }
    }

    /// Read again at the moment of sending: the gateway the watch wrote for is the current one, its sign-in is the one
    /// the watch was told about, and the bot's Bot Chat is still the same chat.
    nonisolated static func validates(_ owner: WatchRelayMessage, vault: AccountVault = .app,
                                      roster: ShareRoster? = AskRoster.read(), defaults: UserDefaults = .standard) -> Bool {
        guard let binding = owner.ownerBinding, target(of: owner, vault: vault, roster: roster) != nil,
              let stored = vault.peek(owner.gateway ?? "") else { return false }
        return WatchOwnerResolver.validates(binding, for: stored, defaults: defaults)
    }

    /// nil when the watch's gateway isn't the current one, nobody is signed in there, or the Bot Chat is another one now.
    nonisolated static func target(of owner: WatchRelayMessage, vault: AccountVault = .app,
                                   roster: ShareRoster? = AskRoster.read()) -> Target? {
        guard let gateway = owner.gateway, let session = owner.session, !session.isEmpty,
              let saved = try? vault.load(), saved.current == gateway,
              let stored = saved.account(gateway), stored.hasSession,
              let bot = roster?.bots.first(where: { $0.profile == owner.profile }), bot.session == session else { return nil }
        return Target(gateway: gateway, signIn: stored.sessionIncarnation ?? "legacy", session: session)
    }
}
