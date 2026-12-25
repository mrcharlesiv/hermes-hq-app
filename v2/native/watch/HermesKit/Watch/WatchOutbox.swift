import Foundation

// #1149: what the person typed or dictated on the watch stays until it is sent. Each entry belongs to one gateway and
// person, one bot and the Bot Chat it was written for; its id goes with every try, so a retry is never a second message.
// Pure and Foundation-only.

/// How a message of the person's that has not reached the chat stands.
nonisolated enum WatchDelivery: String, Codable, Hashable, Sendable {
    case sending
    /// Nothing went out.
    case failed
    /// Nothing went out: the bot waits for an answer to its question or approval.
    case waiting
    /// It may have gone out.
    case unknown
    /// It may have gone out, and the chat does not show it.
    case notFound

    var line: String {
        switch self {
        case .sending: "Sending…"
        case .failed: "Not sent · Tap to try again"
        case .waiting: "Waiting. Answer the bot first."
        case .unknown: "May not have been sent · Tap to check"
        case .notFound: "Not in the chat yet, it may still arrive. Check the chat, then tap to send again."
        }
    }
}

/// How a message travels: a send that may have arrived is only ever repeated the same way, where its id is known.
nonisolated enum WatchSendRoad: String, Codable, Sendable { case gateway, phone }

nonisolated struct WatchUnsent: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var gateway: String
    var url: String
    var profile: String
    /// The Bot Chat it was written for; nil when none was named yet.
    var session: String?
    var text: String
    var state: WatchDelivery
    /// The iPhone's own words for why it did not go.
    var reason: String?
    /// The newest stored row when it was written: only a later one can be this message.
    var after: Int?
    /// The way the last try went, and whether any try may have arrived.
    var road: WatchSendRoad? = nil
    var maybeSent: Bool? = nil

    var message: WatchMessage {
        var message = WatchMessage(id: "unsent-" + id, isUser: true, text: text)
        message.delivery = state
        message.deliveryReason = reason
        return message
    }
}

/// How a send ended when it did not end in the chat.
nonisolated enum WatchSendFailure: Equatable, Sendable {
    case notSent(String?)
    case unknown
}

nonisolated struct WatchOutbox: Equatable, Sendable {
    static let key = "watch.unsent"
    static let cap = 200
    private(set) var items: [WatchUnsent] = []

    static func load(_ defaults: UserDefaults) -> WatchOutbox {
        var box = WatchOutbox()
        if let data = defaults.data(forKey: key), let items = try? JSONDecoder().decode([Readable].self, from: data) {
            box.items = items.compactMap {
                guard var item = $0.item else { return nil }
                // A send the app was closed in the middle of: nobody knows how it ended.
                if item.state == .sending { item.state = .unknown; item.maybeSent = true }
                return item
            }
        }
        return box
    }

    /// Entry by entry: one this build can't read costs that one, not the rest.
    private struct Readable: Decodable {
        var item: WatchUnsent?
        init(from decoder: any Decoder) { item = try? WatchUnsent(from: decoder) }
    }

    func save(_ defaults: UserDefaults) {
        if items.isEmpty { defaults.removeObject(forKey: Self.key) }
        else if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: Self.key) }
    }

    subscript(id: String) -> WatchUnsent? { items.first { $0.id == id } }

    mutating func add(_ item: WatchUnsent) {
        items.append(item)
        // Past the cap the oldest goes, never one that is being sent.
        while items.count > Self.cap, let oldest = items.firstIndex(where: { $0.state != .sending }) { items.remove(at: oldest) }
    }

    mutating func update(_ id: String, _ change: (inout WatchUnsent) -> Void) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        change(&items[index])
    }

    mutating func remove(_ id: String) { items.removeAll { $0.id == id } }
    mutating func keep(where belongs: (WatchUnsent) -> Bool) { items.removeAll { !belongs($0) } }
}

/// The id Hermes keeps a watch's message under (`Submission.request_id`, stored on the row as
/// `display_metadata.submission_id`), on either road. Hermes admits one id once, for as long as the chat exists, so a
/// repeat with the same id is never a second message.
nonisolated enum WatchSubmission {
    /// The plugin's send (`watch_api.send_message`).
    static func gateway(_ id: String) -> String { "hq-watch:" + id }
    /// The iPhone's `prompt.submit` for a relayed message.
    static func phone(_ id: String) -> String { "hq-share-watch-" + id }

    /// Whether a page of a chat's stored rows (the gateway's JSON) holds the message with this id.
    static func stored(_ id: String, in data: Data) -> Bool {
        let ids = [gateway(id), phone(id)]
        return rows(data).contains { row in submissions(of: row).contains(where: ids.contains) }
    }

    /// The page's rows that carry a submission id, as `WatchMessage.id` names them.
    static func named(in data: Data) -> Set<String> {
        Set(rows(data).compactMap { row in
            submissions(of: row).isEmpty ? nil : (row["id"] as? Int).map { "row-\($0)" }
        })
    }

    private static func rows(_ data: Data) -> [[String: Any]] {
        let page = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return page?["messages"] as? [[String: Any]] ?? []
    }

    private static func submissions(of row: [String: Any]) -> [String] {
        var metadata = row["display_metadata"] as? [String: Any]
        if let text = row["display_metadata"] as? String {
            metadata = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        }
        return (metadata?["submission_ids"] as? [String] ?? []) + [metadata?["submission_id"] as? String].compactMap { $0 }
    }
}
