import Foundation
import Network

/// Whether the watch's network is cheap enough to read a chat nobody asked for yet (prefetch). `NWPathMonitor` says so:
/// a cellular link or a hotspot is `isExpensive`, Low Data Mode is `isConstrained`. Until the first answer of the monitor
/// nothing is assumed to be cheap. Low Power Mode also says no.
@MainActor final class WatchNetworkCost {
    static let shared = WatchNetworkCost()

    private let monitor = NWPathMonitor()
    private var known = false
    private var metered = true
    private var started = false

    /// Starts watching (once); the answer comes within a moment.
    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let metered = path.isExpensive || path.isConstrained || path.status != .satisfied
            Task { @MainActor in
                self?.metered = metered
                self?.known = true
            }
        }
        monitor.start(queue: DispatchQueue(label: "ai.hermes.hqnative.watch.network"))
    }

    /// DEBUG `-WatchPrefetch off`: measurements of a chat that was not read ahead.
    var forcedOff = false

    var allowsPrefetch: Bool {
        start()
        return !forcedOff && known && !metered && !ProcessInfo.processInfo.isLowPowerModeEnabled
    }
}
