import Foundation

/// [battery] When reconnecting slows down to save power.
nonisolated extension ReconnectBackoff {
    /// In Low Power Mode or on a hot phone, this many retries keep the normal delays. A gateway that restarts or a
    /// short drop is usually over by then. A longer outage gets the slow delays.
    static let quickRetries = 5

    /// `retry` counts the failed attempts since the last stable connection, from 1.
    static func savesPower(retry: Int) -> Bool { retry > quickRetries }

    /// At least a minute and at most five.
    static func stretched(_ delay: Double) -> Double { min(300, max(delay * 4, 60)) }
}
