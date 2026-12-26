import Foundation

/// Issued only from an exact, fresh HTTP /watch/asks snapshot. Never reconstructed from a summary.
struct WatchNativeAskGrant {
    let source: ObjectIdentifier
    let owner: WatchAccount
    let bot: String
    let session: String
    let epoch: Int
    let sourceGeneration: Int
    let incarnation: String
    let ask: WatchAsk
}

enum WatchNativeAskState: Equatable {
    case pending, settled, changed, unavailable
}

enum WatchNativeAskResult: Equatable {
    /// `notSent`: nothing left the watch (no reading of the gateway arrived), so the person may try again.
    /// `refused`: the gateway answered with a clear no, so nothing was done; the same answer is never sent again.
    case answered, settledElsewhere, unavailable, notSent, refused
}

extension WatchStore {
    func nativeAskGrant(for message: WatchMessage, in conversation: String) -> WatchNativeAskGrant? {
        guard !ownerChanged(in: conversation), let live = source as? LiveWatchConversationSource else { return nil }
        return live.nativeAskGrant(for: message, in: conversation)
    }

    /// The answer to this question left the watch and nothing clear came back (its card says so too).
    func nativeAnswerUnknown(_ grant: WatchNativeAskGrant) -> Bool {
        _ = revision
        guard let live = source as? LiveWatchConversationSource, ObjectIdentifier(live) == grant.source else { return false }
        return live.nativeAnswerUnknown(grant)
    }

    func nativeAskWasConsumed(_ grant: WatchNativeAskGrant) -> Bool {
        guard let live = source as? LiveWatchConversationSource, ObjectIdentifier(live) == grant.source else { return false }
        return live.nativeAskWasConsumed(grant)
    }

    func nativeAskState(_ grant: WatchNativeAskGrant) -> WatchNativeAskState {
        _ = revision
        guard appState == .bots, !ownerChanged(in: grant.bot), let live = source as? LiveWatchConversationSource,
              ObjectIdentifier(live) == grant.source else { return .changed }
        return live.nativeAskState(grant)
    }

    func authorizeNativeAsk(_ grant: WatchNativeAskGrant) async -> Bool {
        guard let live = source as? LiveWatchConversationSource, ObjectIdentifier(live) == grant.source,
              !ownerChanged(in: grant.bot) else { return false }
        let allowed = await live.authorizeNativeAsk(grant)
        return allowed && source === live && appState == .bots && !ownerChanged(in: grant.bot)
    }

    func answerNativeAsk(_ grant: WatchNativeAskGrant, answer: String) async -> WatchNativeAskResult {
        guard let live = source as? LiveWatchConversationSource, ObjectIdentifier(live) == grant.source,
              !ownerChanged(in: grant.bot) else { return .unavailable }
        let result = await live.answerNativeAsk(grant, answer: answer)
        guard source === live, appState == .bots, !ownerChanged(in: grant.bot) else { return .unavailable }
        return result
    }
}
