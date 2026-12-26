// [watch] How the iPhone sends a message the Apple Watch relays (#1149): on the Share extension's road (`ShareSender`),
// into the bot's own Bot Chat from the roster the Ask Bot shortcut reads (`AskRoster`). A relayed message names the
// gateway, the chat and the sign-in it was written for; all three are checked here and again right before
// `prompt.submit`, so a switch of gateway or a new sign-in in between sends nothing.

import Foundation

enum WatchRelaySend {
    /// `stillCurrent` is asked twice: before anything is sent, and by the sender right before `prompt.submit`.
    @discardableResult
    static func send(_ relay: WatchRelayMessage, sender: ShareSender = ShareSender(), known: ShareRoster? = nil,
                     stillCurrent: @escaping @Sendable (WatchRelayMessage) -> Bool = { WatchRelaySend.validates($0) }) async throws -> ShareResult {
        let roster = known ?? AskRoster.read()
        guard let target = roster?.bots.first(where: { $0.profile == relay.profile }) else { throw ShareFailure.noRoster }
        guard stillCurrent(relay), target.session == relay.session else { throw ShareFailure.otherAccount }
        var request = ShareRequest(bot: target, message: relay.text, limit: roster?.limitBytes ?? ShareRules.defaultLimitBytes)
        request.origin = relay.origin
        request.authorizeDispatch = { stillCurrent(relay) }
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
    nonisolated static func validates(_ owner: WatchRelayMessage) -> Bool {
        guard let gateway = owner.gateway, let binding = owner.ownerBinding,
              let session = owner.session, !session.isEmpty,
              let saved = try? AccountVault.app.load(), saved.current == gateway,
              let stored = saved.accounts.first(where: { $0.key == gateway }),
              WatchOwnerResolver.validates(binding, for: stored),
              let bot = AskRoster.read()?.bots.first(where: { $0.profile == owner.profile }),
              bot.session == session else { return false }
        return true
    }
}
