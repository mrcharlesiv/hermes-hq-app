import Foundation

/// A read-only invalidation, never an approval payload or permission to answer. Application context and the reachable
/// message carry the same nonce; receiving both causes one immediate reconciliation of the watch's own signed-in bots.
nonisolated enum WatchAsksHint {
    static let key = "hermesWatchAsksAttention"
    static func nonce(in message: [String: Any]) -> String? {
        guard let value = message[key] as? String, UUID(uuidString: value) != nil else { return nil }
        return value
    }
}
nonisolated struct WatchAsksHintInbox: Sendable {
    private var seen: [String] = []
    mutating func take(_ nonce: String?) -> Bool {
        guard let nonce, UUID(uuidString: nonce) != nil, !seen.contains(nonce) else { return false }
        seen.append(nonce)
        if seen.count > 256 { seen.removeFirst(seen.count - 256) }
        return true
    }
}
