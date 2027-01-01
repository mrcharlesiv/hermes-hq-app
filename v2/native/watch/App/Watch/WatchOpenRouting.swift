// [watch] "Open on iPhone" on the Apple Watch (#1149): the watch advertises a Handoff activity (`WatchOpenTarget`); the
// iPhone shows its icon on the Lock Screen and in the app switcher, and opening it lands here. The chat opens the way a
// tapped alert's does (`NotificationHub`, on the right gateway), at its newest end. The activity also names the message
// or the card the watch showed; this version does not scroll to it.

import UIKit
import CryptoKit
import Synchronization

/// Distinct identity domains: the watch stores StoredAccount.key; NotificationHub accepts GatewayAccount.id.
nonisolated enum WatchOwnerResolver {
    struct Owner: Equatable {
        let storedKey: String
        let accountID: String
    }

    private static let bindings = Mutex<Void>(())

    /// What a handle stands for: this sign-in and how its gateway is reached. A sign-in that carries its own id
    /// (`sessionIncarnation`, new with every verified sign-in) stays the same one when its cookies or tokens are renewed;
    /// one saved before that id existed is known only by its credentials.
    private static func signInHash(_ stored: StoredAccount) -> String? {
        guard stored.hasSession else { return nil }
        var signIn = stored
        if signIn.sessionIncarnation != nil { signIn.cookies = nil; signIn.nous = nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(signIn) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Phone-private sign-in/config revision → opaque review handle. Neither the fingerprint nor credentials
    /// enter Handoff. A replaced sign-in invalidates old review activities; a renewed one is still the same.
    static func binding(for stored: StoredAccount, defaults: UserDefaults = .standard) -> String? {
        guard let fingerprint = signInHash(stored) else { return nil }
        let keyHash = SHA256.hash(data: Data(stored.key.utf8)).map { String(format: "%02x", $0) }.joined()
        return bindings.withLock { _ in
            let key = "watch.review.owner." + keyHash
            if let record = defaults.stringArray(forKey: key), record.count == 2, record[0] == fingerprint { return record[1] }
            let handle = UUID().uuidString
            defaults.set([fingerprint, handle], forKey: key)
            return handle
        }
    }

    /// Validation never issues or rotates a handle. Only WatchSync may issue one.
    static func validates(_ handle: String, for stored: StoredAccount, defaults: UserDefaults = .standard) -> Bool {
        guard let fingerprint = signInHash(stored) else { return false }
        let keyHash = SHA256.hash(data: Data(stored.key.utf8)).map { String(format: "%02x", $0) }.joined()
        return bindings.withLock { _ in
            guard let record = defaults.stringArray(forKey: "watch.review.owner." + keyHash), record.count == 2 else { return false }
            return record[0] == fingerprint && record[1] == handle
        }
    }

    static func revoke(_ storedKey: String, defaults: UserDefaults = .standard) {
        let keyHash = SHA256.hash(data: Data(storedKey.utf8)).map { String(format: "%02x", $0) }.joined()
        bindings.withLock { _ in defaults.removeObject(forKey: "watch.review.owner." + keyHash) }
    }

    static func resolve(_ key: String?, accounts: [StoredAccount]) -> Owner? {
        guard let key, !key.isEmpty else { return nil }
        let matches = accounts.filter { $0.key == key }
        guard matches.count == 1, let stored = matches.first, stored.hasSession,
              let gateway = stored.gatewayAccount else { return nil }
        return Owner(storedKey: stored.key, accountID: gateway.id)
    }
}

@MainActor enum WatchOpenRouting {
    /// True when the activity is the watch's (handled here, whether or not it could open anything).
    @discardableResult
    static func handle(_ activity: NSUserActivity, model: AppModel?) -> Bool {
        guard activity.activityType == WatchOpenTarget.activityType else { return false }
        guard let target = WatchOpenTarget(userInfo: activity.userInfo) else {
            AppLog.note("watch", "handoff refused: unreadable")
            return true
        }
        open(target, model: model)
        return true
    }

    /// The exact stored id only. A missing or malformed session never falls back to the focused gateway's bot.
    static func stored(for target: WatchOpenTarget, bots: [Bot]) -> String? {
        guard let session = target.session, NotificationRules.valid(session) else { return nil }
        return session
    }

    struct Route: Equatable {
        let owner: WatchOwnerResolver.Owner
        let stored: String
        let profile: String
        let row: Int?
        let reviewRequest: String?
        var card: WatchCardLocator? = nil
        var binding: String? = nil
    }

    static func resolve(_ target: WatchOpenTarget, accounts: [StoredAccount], defaults: UserDefaults = .standard) -> Route? {
        guard let owner = WatchOwnerResolver.resolve(target.gateway, accounts: accounts),
              let stored = stored(for: target, bots: []) else { return nil }
        if target.reviewRequest != nil || target.card != nil || target.ownerBinding != nil {
            guard let account = accounts.first(where: { $0.key == owner.storedKey }),
                  let binding = target.ownerBinding, WatchOwnerResolver.validates(binding, for: account, defaults: defaults) else { return nil }
        }
        return Route(owner: owner, stored: stored, profile: target.profile, row: target.card == nil ? target.row : nil,
                     reviewRequest: target.reviewRequest, card: target.card, binding: target.ownerBinding)
    }

    private static var pendingOpen: Task<Void, Never>?

    static func open(_ target: WatchOpenTarget, model: AppModel?) {
        pendingOpen?.cancel()
        pendingOpen = Task { @MainActor [weak model] in
            // A cold Handoff arrives before the off-main Keychain restore. Wait for discovery, never substitute
            // the focused account's roster. A newer activity cancels this callback before it can route.
            for attempt in 0..<100 {
                guard !Task.isCancelled, let model else { return }
                let accounts = model.signIn.store.accounts.compactMap { model.signIn.store.stored($0) }
                if let route = resolve(target, accounts: accounts) {
                    guard !Task.isCancelled else { return }
                    AppLog.note("watch", "handoff opens owner-qualified chat")
                    NotificationHub.shared.openScoped(accountId: route.owner.accountID, stored: route.stored, profile: route.profile)
                    return
                }
                if !accounts.isEmpty || attempt == 99 {
                    AppLog.note("watch", "handoff refused: owner, binding or chat unavailable")
                    showUnavailable()
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    private static func showUnavailable() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
              var controller = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
        while let presented = controller.presentedViewController { controller = presented }
        let alert = UIAlertController(title: "Already answered or closed", message: "Nothing was sent.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        controller.present(alert, animated: true)
    }
}
