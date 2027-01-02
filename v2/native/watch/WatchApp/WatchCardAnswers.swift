import Foundation

/// The request screen's typed answers (`WatchAskReply`): own words, several picks, every offered decision.
/// Beside `WatchNativeAnswers.swift`, with the same owner checks before and after the wait.
extension WatchStore {
    func answerNativeAsk(_ grant: WatchNativeAskGrant, reply: WatchAskReply) async -> WatchNativeAskResult {
        guard let live = source as? LiveWatchConversationSource, ObjectIdentifier(live) == grant.source,
              !ownerChanged(in: grant.bot) else { return .unavailable }
        let result = await live.answerNativeAsk(grant, reply: reply)
        guard source === live, appState == .bots, !ownerChanged(in: grant.bot) else { return .unavailable }
        return result
    }

    /// The next question of the same card, once the gateway lists it and the watch may answer it.
    func nextNativeAsk(after grant: WatchNativeAskGrant) -> (WatchMessage, WatchNativeAskGrant)? {
        guard appState == .bots, let live = source as? LiveWatchConversationSource, ObjectIdentifier(live) == grant.source,
              !ownerChanged(in: grant.bot) else { return nil }
        return live.nextNativeAsk(after: grant)
    }
}
