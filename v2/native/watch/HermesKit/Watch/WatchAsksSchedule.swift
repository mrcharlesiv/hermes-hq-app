import Foundation

/// Per-bot read scheduling. A phone hint bypasses idle cadence, never a failure deadline or a refusal's wait.
nonisolated struct WatchAsksSchedule: Sendable {
    /// How long a refusal is believed (no such route, 501, 401/403). The gateway may be updated or the person given
    /// access meanwhile, so the watch asks again after this by itself, and once whenever the app comes to the front.
    static let refusalRetry: TimeInterval = 180

    private(set) var refused = false
    private(set) var failures = 0
    private(set) var next: TimeInterval = 0
    private(set) var retry: TimeInterval = 0

    func due(at now: TimeInterval, hint: Bool = false) -> Bool {
        if refused { return now >= retry }
        return now >= retry && (hint || now >= next)
    }
    mutating func succeeded(at now: TimeInterval, interval: TimeInterval) {
        refused = false
        failures = 0; retry = 0; next = now + interval
    }
    mutating func failed(at now: TimeInterval) {
        failures = min(failures + 1, 6)
        // A refused bot that cannot be reached now keeps its slow pace.
        retry = now + (refused ? Self.refusalRetry : min(60, pow(2, Double(failures))))
        next = retry
    }
    /// The gateway said no for this bot: nothing is shown for it, and it is asked again slowly.
    mutating func refuse(at now: TimeInterval, retryAfter: TimeInterval = WatchAsksSchedule.refusalRetry) {
        refused = true
        retry = now + retryAfter
        next = retry
    }
    /// The app came to the front: a refused bot is asked once more now.
    mutating func foreground() {
        if refused { retry = 0; next = 0 }
    }
}
