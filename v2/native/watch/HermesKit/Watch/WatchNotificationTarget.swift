import Foundation

/// A notification opens a chat (a question, an approval, a reply), never a choice. Resolve only against the phone's
/// admitted signed-in roster.
nonisolated struct WatchNotificationTarget: Equatable, Sendable {
    /// `turnDone` is the push plugin's reply alert; `message.complete` the one the iPhone posts itself.
    static let kinds: Set<String> = ["approval", "approval.request", "input", "turnDone", "message.complete"]
    var owner: String?
    var account: String?
    var session: String
    var profile: String?

    init?(_ info: [AnyHashable: Any]) {
        let remote = info["dispatch"] as? [String: Any]
        if info["dispatch"] != nil && remote == nil { return nil }
        let fields: [AnyHashable: Any] = remote.map { $0 as [AnyHashable: Any] } ?? info
        let kind = fields["kind"] as? String ?? ""
        guard Self.kinds.contains(kind), info["seal"] == nil,
              fields["settled"] as? Bool != true else { return nil }
        guard let session = fields["stored"] as? String ?? fields["session"] as? String,
              !session.isEmpty, session.count <= 160 else { return nil }
        self.session = session
        profile = fields["profile"] as? String
        owner = remote?["account"] as? String
        account = remote == nil ? info["gatewayAccountId"] as? String : nil
        if remote != nil && owner?.isEmpty != false { return nil }
        if fields["profile"] != nil && profile?.isEmpty != false { return nil }
        if remote == nil && info["gatewayAccountId"] != nil && account?.isEmpty != false { return nil }
    }

    func resolve(in handoff: WatchHandoff) -> (account: WatchAccount, bot: WatchRosterBot)? {
        let matches = handoff.accounts.filter { account in
            account.hasSession && account.reachesWatch &&
            (owner == nil || (!owner!.isEmpty && account.notificationOwner == owner)) &&
            (self.account == nil || (!self.account!.isEmpty && account.notificationAccount == self.account))
        }.flatMap { account in
            account.bots.filter { bot in
                bot.session == session && (profile == nil || bot.profile == profile)
            }.map { (account: account, bot: $0) }
        }
        // Missing scope on legacy alerts is safe only when the stored chat is unique. Never pick the first bot.
        guard matches.count == 1 else { return nil }
        return matches[0]
    }
}
