import Foundation
#if DEBUG
import Synchronization
#endif

// DEBUG counters for the watch chat's work (#1149 v5): how often Markdown is parsed and how often message views are
// drawn. `-WatchPerfLog` prints them with the main thread's busy time (`WatchPerfMonitor`); the tests read them.
// Release builds count nothing.

nonisolated enum WatchPerf {
    enum Counter: String, CaseIterable, Sendable {
        /// `WatchRichText.blocks`: a message split into blocks.
        case blocks
        /// `WatchInline.attributed`: one block's words through `AttributedString(markdown:)`.
        case inline
        /// A message's rich content view computed its body.
        case richBody
        /// The chat view computed its body.
        case chatBody
        /// The root view (carousel, list, notices) computed its body: it must not move while an open chat ticks.
        case rootBody
        case carouselInputBody
    }

    #if DEBUG
    private static let counts = Mutex<[Counter: Int]>([:])

    static func count(_ counter: Counter) { counts.withLock { $0[counter, default: 0] += 1 } }
    static func value(_ counter: Counter) -> Int { counts.withLock { $0[counter, default: 0] } }
    static func snapshot() -> [Counter: Int] { counts.withLock { $0 } }
    #else
    @inline(__always) static func count(_ counter: Counter) {}
    static func value(_ counter: Counter) -> Int { 0 }
    static func snapshot() -> [Counter: Int] { [:] }
    #endif
}
