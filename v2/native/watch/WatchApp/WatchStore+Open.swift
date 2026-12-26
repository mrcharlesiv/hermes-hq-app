import Foundation

extension WatchStore {
    /// Where "Open on iPhone" leads for a chat on screen: the gateway the watch is on, the bot, and the chat's stored id
    /// (a bot's Bot Chat from the iPhone's roster, or a thread's own id). The demo has no gateway, so only the bot.
    func openTarget(bot: String, conversation: String, isThread: Bool) -> WatchOpenTarget {
        let account = readingGateway
        let session = isThread ? conversation : account?.bots.first { $0.profile == bot }?.session
        var target = WatchOpenTarget(gateway: account?.id, profile: bot, session: session, row: nil, ownerBinding: account?.reviewBinding)
        target.receiverVersion = account?.cardHandoffVersion ?? 2
        return target
    }
}
