import Foundation

// Asking the iPhone for a fresh handoff (#1149 v8). The iPhone sends the handoff (`updateApplicationContext`) about a
// second after each change of its Bots list, a sign-in or a setting, but only while its app runs; the system delivers the
// context to the watch app when it likes. So when the watch app comes to the front or shows the bots, and the iPhone can be
// reached now, the watch asks (`sendMessage` with `watchWantsHandoff`) and the iPhone answers with the handoff built from its
// state at that moment, even if nothing changed. At most one ask every 30 s, and none while the last handoff is younger than
// that. An iPhone build that doesn't know the key replies with an error or not at all: nothing is lost.
// Pure and Foundation-only; compiled into the iPhone app, the watch app and the tests.

nonisolated enum WatchHandoffRequest {
    static let key = "watchWantsHandoff"

    /// What the watch sends.
    static var message: [String: Any] { [key: true] }

    static func isRequest(_ message: [String: Any]) -> Bool { message[key] as? Bool == true }

    /// The iPhone's answer: the encoded handoff under the same key as in the application context.
    static func reply(_ handoff: Data?) -> [String: Any] {
        handoff.map { [WatchHandoff.contextKey: $0] } ?? [:]
    }

    /// The handoff in an answer; nil for any other reply (an older iPhone's `ok`, an empty one).
    static func handoff(in reply: [String: Any]) -> Data? { reply[WatchHandoff.contextKey] as? Data }
}

/// When the watch asks: only with a stale handoff and a reachable iPhone, and not more than once in `interval`.
nonisolated struct WatchHandoffRefresh: Equatable, Sendable {
    static let interval: TimeInterval = 30

    private(set) var lastHandoff: Date?
    private(set) var lastAsk: Date?

    /// A handoff came in, whether or not it differed from the last one.
    mutating func received(at now: Date) { lastHandoff = now }

    /// True (and the ask is counted) when the last handoff is older than `interval` or unknown, the iPhone is reachable
    /// and the last ask is at least `interval` ago.
    mutating func shouldAsk(now: Date, reachable: Bool) -> Bool {
        guard reachable else { return false }
        if let lastHandoff, now.timeIntervalSince(lastHandoff) < Self.interval { return false }
        if let lastAsk, now.timeIntervalSince(lastAsk) < Self.interval { return false }
        lastAsk = now
        return true
    }
}
