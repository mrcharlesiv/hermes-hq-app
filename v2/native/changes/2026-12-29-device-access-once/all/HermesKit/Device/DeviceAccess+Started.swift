// [device-access] A request that changes something is carried out once. The add-on hands a request out again until its
// answer arrives (10 minutes at most), so an answer that got lost would add the same event, reminder or alarm again.
// This is the list of the ones this device started, as HQ 2 for Mac keeps one: saved before the work begins, with the
// request's id, the gateway's owner tag and the time. Never what was asked or answered.

import Foundation

nonisolated extension DeviceAccess {
    enum StartedStore {
        static let key = "hq.deviceAccess.started"
        /// Well past the add-on's 10 minutes, and as long as HQ 2 for Mac keeps its own.
        static let keep: TimeInterval = 24 * 3600

        /// A request by its gateway too: another gateway may use the same id.
        static func entry(_ request: Request, owner: String) -> String { owner + "/" + request.id }

        private static func load(_ defaults: UserDefaults) -> [String: Date] {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
        }

        static func contains(_ entry: String, _ defaults: UserDefaults = .standard) -> Bool { load(defaults)[entry] != nil }

        static func add(_ entry: String, _ defaults: UserDefaults = .standard) {
            var all = load(defaults).filter { -$0.value.timeIntervalSinceNow < keep }
            all[entry] = .now
            defaults.set(try? JSONEncoder().encode(all), forKey: key)
        }
    }

    /// What the bot hears about a started request whose own answer is gone (the app was closed before it got out).
    static var lostWords: String {
        "The \(DeviceWord.name) already started this, but its answer was lost. It may have done it: check before asking again."
    }
}
