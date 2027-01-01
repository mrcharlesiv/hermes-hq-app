import Foundation

/// Coalesces invalidations, not decisions. Identities stay on the phone; only a random nonce crosses WC.
@MainActor final class WatchAsksHintSender {
    static let interval: TimeInterval = 1
    private var seen: [String: Date] = [:]
    private var last: Date?
    private var pending = false
    private var task: Task<Void, Never>?
    var now: () -> Date = { Date() }
    var emit: (String) -> Void

    init(emit: @escaping (String) -> Void) { self.emit = emit }

    func attention(identity: String? = nil) {
        let date = now()
        seen = seen.filter { date.timeIntervalSince($0.value) < 60 }
        if let identity {
            guard seen[identity] == nil else { return }
            if seen.count >= 256, let oldest = seen.min(by: { $0.value < $1.value })?.key { seen[oldest] = nil }
            seen[identity] = date
        }
        pending = true
        flush()
    }

    /// System transport is injected here so reachable, deferred and update-failure branches exercise the same code.
    static func deliver(nonce: String, reachable: Bool, context: [String: Any],
                        update: ([String: Any]) throws -> Void, transfer: ([String: Any]) -> Void,
                        message: ([String: Any]) -> Void) {
        let hint = [WatchAsksHint.key: nonce]
        // Only what this version sent: the first preview's handoff (another key) is never sent a second time.
        var next = context.filter { $0.key == WatchHandoff.contextKey }
        next[WatchAsksHint.key] = nonce
        do { try update(next) } catch { transfer(hint) }
        if reachable { message(hint) }
    }

    func flush() {
        guard pending else { return }
        let date = now()
        let remaining = last.map { Self.interval - date.timeIntervalSince($0) } ?? 0
        guard remaining <= 0 else {
            guard task == nil else { return }
            task = Task { [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled, let self else { return }
                self.task = nil
                self.flush()
            }
            return
        }
        task?.cancel(); task = nil
        pending = false; last = date
        emit(UUID().uuidString)
    }
}
