import Foundation

// [watch] #1149 v7: faces the watch is missing. The iPhone used to mark a face "sent" when it queued the file and
// never looked again (in memory only), so a transfer that failed, was cancelled by a watch app update, or was pruned
// left that bot with an initial for good. Now the watch asks for the faces its roster names and its disk lacks, and the
// iPhone marks a face sent only when the transfer finished without an error.

/// One face the watch lacks: whose (`WatchAccount.id`), which bot, and the key the roster names for it.
nonisolated struct WatchFaceRequest: Codable, Hashable, Sendable {
    var gateway: String
    var profile: String
    var faceKey: String

    /// The message's key; an iPhone that doesn't know it ignores the message.
    static let messageKey = "watchFaceRequest"
    /// At most this many per message.
    static let maxItems = 30
    /// The watch asks at most this often.
    static let minimumGap: TimeInterval = 60

    /// The bots of every gateway the iPhone can send faces for (not the ones over its SSH tunnel) whose roster names a
    /// face and whose file `exists` isn't on the watch. Capped.
    static func missing(in handoff: WatchHandoff, exists: (_ gateway: String, _ profile: String) -> Bool) -> [WatchFaceRequest] {
        missing(in: handoff, matches: { gateway, profile, _ in exists(gateway, profile) })
    }

    /// Existing but older files need a new transfer too, independently for each gateway.
    static func missing(in handoff: WatchHandoff, matches: (_ gateway: String, _ profile: String, _ faceKey: String) -> Bool) -> [WatchFaceRequest] {
        var found: [WatchFaceRequest] = []
        for account in handoff.accounts where account.reachesWatch {
            for bot in account.bots {
                guard let key = bot.faceKey, !key.isEmpty, !matches(account.id, bot.profile, key) else { continue }
                found.append(WatchFaceRequest(gateway: account.id, profile: bot.profile, faceKey: key))
                if found.count == maxItems { return found }
            }
        }
        return found
    }

    static func message(_ items: [WatchFaceRequest]) -> [String: Any]? {
        guard !items.isEmpty, let data = try? JSONEncoder().encode(Array(items.prefix(maxItems))) else { return nil }
        return [messageKey: data]
    }

    init(gateway: String, profile: String, faceKey: String) {
        self.gateway = gateway; self.profile = profile; self.faceKey = faceKey
    }

    /// The items of a message from the watch, nil for any other message.
    static func items(in message: [String: Any]) -> [WatchFaceRequest]? {
        guard let data = message[messageKey] as? Data, let items = try? JSONDecoder().decode([WatchFaceRequest].self, from: data) else { return nil }
        return Array(items.prefix(maxItems))
    }
}

/// The watch's side of the rate limit: one ask a minute.
nonisolated struct WatchFaceAsk: Sendable {
    private(set) var last: Date?
    mutating func allows(now: Date) -> Bool {
        if let last, now.timeIntervalSince(last) < WatchFaceRequest.minimumGap { return false }
        last = now
        return true
    }
}

/// The iPhone's record of faces handed to the watch, by `gateway|profile`. A face is sent once its transfer finished
/// without an error; while it is on its way it isn't queued again; an error or a request from the watch forgets it.
nonisolated struct WatchFaceLedger: Sendable {
    private(set) var sent: [String: String] = [:]
    private(set) var inFlight: [String: String] = [:]

    static func key(gateway: String, profile: String) -> String { gateway + "|" + profile }

    func isDue(_ key: String, faceKey: String) -> Bool { sent[key] != faceKey && inFlight[key] != faceKey }
    mutating func queued(_ key: String, faceKey: String) { inFlight[key] = faceKey }
    mutating func finished(_ key: String, faceKey: String, error: Bool) {
        if inFlight[key] == faceKey { inFlight[key] = nil }
        if !error { sent[key] = faceKey }
    }
    /// The watch lacks it: ask for it again whatever was recorded.
    mutating func forget(_ key: String) { sent[key] = nil; inFlight[key] = nil }
    mutating func forgetAll() { sent = [:]; inFlight = [:] }
}
