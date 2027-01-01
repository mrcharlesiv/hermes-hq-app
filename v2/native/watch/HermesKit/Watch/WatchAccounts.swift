import Foundation

// What the iPhone hands the watch over WatchConnectivity (application context, key `WatchHandoff.contextKey`): every
// saved Hermes gateway with only what an HTTP request needs, the current one's id, and the current gateway's bots.
// The watch never signs in and never renews anything itself: only a sign-in that runs out by itself comes over (the
// session's access cookie, or a Nous access token), never what renews it, and the iPhone sends a fresh one after it
// renews (`WatchSignIn` on the iPhone). Compiled into the iPhone app and the watch app.

nonisolated struct WatchHandoff: Codable, Hashable, Sendable {
    /// Not the first preview's key ("hermesWatchHandoff"): its handoffs carried refresh cookies and Cloudflare Access
    /// keys, and the system keeps the last one on both devices. Nothing reads that key, and the next handoff replaces it.
    static let contextKey = "hermesWatchHandoff2"
    static let version = 1

    var version = WatchHandoff.version
    /// `WatchAccount.id` of the gateway the iPhone is using now; the watch starts on it and follows it when it changes
    /// (`WatchGatewayChoice`).
    var current: String?
    var accounts: [WatchAccount]
    /// The iPhone's dictation setting (`WatchDictationSource.phone`); nil from a build that didn't send it.
    var dictation: WatchDictationSource? = nil
    /// The iPhone's Settings › Gateways › Show All Gateways Together (`AllGatewaysMode.isOn`); nil from a build that
    /// didn't send it. The watch's default for its own switch (`WatchAllGatewaysChoice`).
    var allGateways: Bool? = nil
    /// The order of the iPhone's gateway groups in All Gateways Together (`GatewayGroupPrefs.order`, `StoredAccount.key`s);
    /// gateways it doesn't name follow in `accounts` order. nil or empty: `accounts` order.
    var gatewayOrder: [String]? = nil
    /// The iPhone's Bots › Filter › Group By (`BotGroupBy.rawValue`: `sections` or `none`); nil from a build that didn't
    /// send it, which the watch reads as None. The default of the watch's own Group By (`WatchGroupBy`).
    var groupBy: String? = nil
    /// The app icon the iPhone wears (`AppIcons.handoffName`: "AppIcon", "AppIcon-Matrix", "AppIcon-Matrix-Dark"); the
    /// complication draws it (`WatchIcon`). nil from a build that didn't send it: the watch keeps what it had.
    var icon: String? = nil
    /// The iPhone could not read its sign-ins (locked since a restart, a Keychain fault): the empty `accounts` says
    /// nothing about who is signed in, so the watch drops no unsent words for it. nil otherwise.
    var accountsUnread: Bool? = nil

    var active: WatchAccount? { accounts.first { $0.id == current } ?? accounts.first }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }

    /// nil for anything that isn't a handoff this build understands (another version, a damaged payload).
    static func decode(_ data: Data) -> WatchHandoff? {
        guard let handoff = try? JSONDecoder().decode(WatchHandoff.self, from: data), handoff.version == version else { return nil }
        return handoff
    }

    /// The first screen's input: how each saved gateway is reached.
    var routes: [WatchGatewayRoute] {
        accounts.map { $0.overSSH ? .sshOnPhone : $0.behindAccess == true ? .cloudflareAccess : .direct }
    }
}

nonisolated struct WatchAccount: Codable, Hashable, Sendable {
    /// `StoredAccount.key` on the iPhone.
    var id: String
    /// The gateway's name as Settings shows it; beside the clock on the watch.
    var label: String
    /// Scheme, host and port only (`StoredAccount.url`).
    var url: String
    var cookies: [WatchCookie] = []
    /// Sign in with Nous: the access token alone (`Authorization: Bearer`), and when it stops working.
    var bearer: String? = nil
    var bearerExpiresAt: Double? = nil
    /// Reached through the iPhone's own SSH tunnel: nothing the watch can call.
    var overSSH = false
    /// Behind Cloudflare Access: not supported on the watch yet. Its keys and its sign-in stay on the iPhone.
    var behindAccess: Bool? = nil
    /// This gateway's bots, in the iPhone's Bots list order: its live Bots list for the current gateway, its last saved
    /// roster for the others (the iPhone doesn't connect to a gateway just for the watch).
    var bots: [WatchRosterBot] = []
    /// The models starred on the iPhone for this gateway (`ModelPrefs.favorites`), with the levels each takes: the
    /// bot menu offers only these. nil from an iPhone build that didn't send them.
    var models: [WatchModelChoice]? = nil
    /// Whether `bots` is a roster the iPhone really has. false: it has none for this gateway yet (it was never opened
    /// there), so the watch says to open it once on the iPhone. nil: an iPhone build that sent only the current
    /// gateway's bots (`knowsRoster(phoneCurrent:)`).
    var rosterKnown: Bool? = nil
    /// The iPhone's Filter › Sort By for this gateway (`WatchSortMode.rawValue`: `recent` or `manual`); `bots` is in that
    /// order. nil from an iPhone build that didn't send it: the order is left as it is.
    var sort: String? = nil
    /// Opaque phone-issued review incarnation; never a decision grant.
    var reviewBinding: String? = nil
    var cardHandoffVersion: Int? = nil
    /// Opaque routing tags for mirrored notifications. Neither authorizes a decision.
    var notificationOwner: String? = nil
    var notificationAccount: String? = nil

    /// An older iPhone sent bots for the current gateway only; a newer one says for each gateway.
    func knowsRoster(phoneCurrent: Bool) -> Bool { rosterKnown ?? phoneCurrent }

    var host: String? { URL(string: url)?.host }
    var hasSession: Bool { !cookies.isEmpty || !(bearer ?? "").isEmpty }
    /// Whether the watch can call this gateway at all.
    var reachesWatch: Bool { !overSSH && behindAccess != true }

    /// Same scheme, host and port as the account, no user or password: anything else is refused (ShareSender.endpoint).
    func endpoint(_ path: String, query: [URLQueryItem] = []) -> URL? {
        guard let base = URL(string: url), let scheme = base.scheme?.lowercased(), ["http", "https"].contains(scheme),
              base.host != nil, var parts = URLComponents(string: url + path) else { return nil }
        if !query.isEmpty { parts.queryItems = query }
        guard let made = parts.url, made.scheme == base.scheme, made.host == base.host, made.port == base.port,
              made.user == nil, made.password == nil else { return nil }
        return made
    }

    /// A request with this account's credentials: the bearer token (and no cookies) for Nous, else the saved cookies.
    func request(_ path: String, query: [URLQueryItem] = [], method: String = "GET", body: Data? = nil,
                 now: Date = Date()) -> URLRequest? {
        guard let url = endpoint(path, query: query) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 10
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer, !bearer.isEmpty {
            request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization")
        } else if let cookie = WatchCookie.header(cookies, for: url, now: now) {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        return request
    }

    /// A Nous access token past its expiry can't be renewed here: the iPhone has to do it.
    func bearerExpired(now: Date = Date()) -> Bool {
        guard let bearer, !bearer.isEmpty, let bearerExpiresAt else { return false }
        return bearerExpiresAt <= now.timeIntervalSince1970
    }

    /// The sign-in the iPhone sent has run out (a Nous token, or every cookie's own expiry): only the iPhone can renew it.
    func signInRanOut(now: Date = Date()) -> Bool {
        if !(bearer ?? "").isEmpty { return bearerExpired(now: now) }
        return cookies.contains { $0.isAccess && $0.expired(now: now) } && !cookies.contains { $0.isAccess && !$0.expired(now: now) }
    }
}

nonisolated struct WatchCookie: Codable, Hashable, Sendable {
    var name: String
    var value: String
    var domain: String
    var path: String
    var expires: Double? = nil
    var secure = false

    /// The gateway's access cookie ("hermes_session_at", with the gateway's name behind it and a `__Host-` or `__Secure-`
    /// prefix on HTTPS).
    var isAccess: Bool { Self.isAccess(name) }
    static func isAccess(_ name: String) -> Bool { named("hermes_session_at", name) }
    /// What may leave the iPhone: the access cookie, and the marker Hermes's web app address asks for beside it, which
    /// opens and renews nothing without one. Everything else stays, the refresh cookie ("hermes_session_rt") above all.
    static func mayLeaveIPhone(_ name: String) -> Bool { isAccess(name) || named("hermes_webapp_signin", name) }

    private static func named(_ base: String, _ name: String) -> Bool {
        let bare = ["__Host-", "__Secure-"].first { name.hasPrefix($0) }.map { String(name.dropFirst($0.count)) } ?? name
        return bare == base || bare.hasPrefix(base + "_")
    }

    func expired(now: Date) -> Bool { expires.map { $0 <= now.timeIntervalSince1970 } ?? false }

    /// The `Cookie` header for `url`: unexpired cookies whose domain and path match, in saved order.
    static func header(_ cookies: [WatchCookie], for url: URL, now: Date = Date()) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let path = url.path.isEmpty ? "/" : url.path
        let secure = url.scheme?.lowercased() == "https"
        let matching = cookies.filter { cookie in
            if cookie.expired(now: now) { return false }
            if cookie.secure && !secure { return false }
            var domain = cookie.domain.lowercased()
            if domain.hasPrefix(".") { domain.removeFirst() }
            guard host == domain || host.hasSuffix("." + domain) || domain.isEmpty else { return false }
            return cookie.path.isEmpty || path.hasPrefix(cookie.path)
        }
        guard !matching.isEmpty else { return nil }
        return matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }
}

nonisolated struct WatchRosterBot: Codable, Hashable, Sendable {
    /// The profile name.
    var profile: String
    var name: String
    /// The stored id of its Bot Chat (spec 02 §1 item 3); nil while it has none.
    var session: String?
    var unread = false
    /// Changes exactly when its face would (`ShareRosterRows.imageKey`): the watch asks for a new picture then.
    var faceKey: String?
    /// Pinned on the iPhone (`Bot.pinned`) and when its last message was (`Bot.lastActive`, seconds since 1970); nil from
    /// an iPhone build that didn't send them (`WatchBotOrder`).
    var pinned: Bool? = nil
    var lastActive: Double? = nil
    /// The start of its last visible message (`WatchPreview.line`, at most `WatchPreview.maxLength` characters), for the
    /// bots list's grey lines; nil from an iPhone build that didn't send it (the row then has no line) or for a bot
    /// with no messages.
    var preview: String? = nil
    /// The name of the section the bot is filed in on the iPhone (`Bot.sectionName`); nil when it is unassigned or pinned
    /// (a pinned bot is in Pinned) and from a build that didn't send it. The sections' order is the roster's.
    var section: String? = nil
    /// A redacted phone hint, never a request, answer grant or refreshed cache age.
    var attention: Bool? = nil
    var attentionSession: String? = nil
    var attentionObservedAt: Double? = nil
}

/// A message the watch asks the iPhone to send to a bot's Bot Chat. The iPhone sends it the way the Ask Bot shortcut
/// does (its own WebSocket to the gateway): the watch can't open one (TN3135), and the gateway takes prompts no other way.
nonisolated struct WatchRelayMessage: Equatable, Sendable {
    static let kindKey = "watchRelay", sendKind = "send"
    var profile: String
    var name: String
    var text: String
    /// The name the watch's owner gave it (`WKInterfaceDevice.name`), for the "Sent from HQ on Apple Watch" note.
    /// Optional both ways: an older iPhone ignores the key, an older watch leaves it out. The iPhone sanitizes it
    /// (`MessageOrigin`) and drops a generic one.
    var deviceName: String?
    /// The gateway the bot is on (`WatchAccount.id`). The iPhone sends only to its own current gateway and says so
    /// when the watch is on another one. nil from a watch that didn't say.
    var gateway: String? = nil
    /// One send's identity, made when the watch sends. The iPhone sends a message with an id it already has only once
    /// (`WatchRelayLedger`), so a message that arrives twice (the watch asked again after a slow answer) is not sent twice.
    /// nil from a watch that didn't say: such a message is always sent.
    var id: String? = nil
    /// Immutable admission: opaque phone-issued login handle and exact stored Bot Chat.
    var ownerBinding: String? = nil
    var session: String? = nil

    var dictionary: [String: Any] {
        var value: [String: Any] = [Self.kindKey: Self.sendKind, "profile": profile, "name": name, "text": text]
        if let deviceName { value["deviceName"] = deviceName }
        if let gateway { value["gateway"] = gateway }
        if let id { value["id"] = id }
        if let ownerBinding { value["ownerBinding"] = ownerBinding }
        if let session { value["session"] = session }
        return value
    }

    init(profile: String, name: String, text: String, deviceName: String? = nil, gateway: String? = nil, id: String? = nil,
         ownerBinding: String? = nil, session: String? = nil) {
        self.profile = profile; self.name = name; self.text = text; self.gateway = gateway; self.id = id
        self.ownerBinding = ownerBinding; self.session = session
        let trimmed = deviceName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.deviceName = trimmed.isEmpty ? nil : String(trimmed.prefix(80))
    }

    init?(_ dictionary: [String: Any]) {
        guard dictionary[Self.kindKey] as? String == Self.sendKind, let profile = dictionary["profile"] as? String,
              let text = dictionary["text"] as? String, !profile.isEmpty,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        self.init(profile: profile, name: dictionary["name"] as? String ?? profile, text: text,
                  deviceName: dictionary["deviceName"] as? String, gateway: dictionary["gateway"] as? String,
                  id: (dictionary["id"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(80)) },
                  ownerBinding: dictionary["ownerBinding"] as? String, session: dictionary["session"] as? String)
    }

    /// The iPhone's answer: nothing on success, else `error` in words the watch shows as they are.
    static func reply(error: String?) -> [String: Any] { error.map { ["error": $0] } ?? ["ok": true] }
    static let otherGateway = "Not sent. Switch to this gateway on your iPhone first."
    /// The iPhone sent it and couldn't tell whether it arrived. Not a failure to retry: the chat shows what happened.
    static let unconfirmed = "HQ couldn’t confirm it arrived. Check the chat."
    /// The same line with the gateway's name, as the watch shows it (the iPhone's words name no gateway).
    static func notSent(toGateway name: String) -> String {
        name.isEmpty ? otherGateway : "Not sent. Switch to \(name) on your iPhone first."
    }
    /// The same for a model or thinking change (`WatchRelaySettings`).
    static let otherGatewaySettings = "Not changed. Switch to this gateway on your iPhone first."
    static func error(in reply: [String: Any]) -> String? { reply["error"] as? String }
}
