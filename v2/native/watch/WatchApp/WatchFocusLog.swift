#if DEBUG
import Foundation

/// DEBUG `-WatchFocusLog` (#1149 v8): which scroll view holds the Digital Crown. Every screen's crown owner reports its
/// `@FocusState` here when it changes, and each change prints one `FOCUS` line to stdout (`simctl launch
/// --console-pty`) with the time since launch, the event and every owner's state, so the line after a Back, a tap
/// on a message or a sheet closing says who has the crown now. `-WatchBackDemo` uses it to report the state one second
/// after it went back from a chat by itself.
@MainActor enum WatchFocusLog {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-WatchFocusLog")
    private static var owners: [String: Bool] = [:]
    private static let launched = Date()

    /// `owner`'s focus changed (true: it holds the crown).
    static func set(_ owner: String, _ focused: Bool) {
        guard enabled, owners[owner] != focused else { return }
        owners[owner] = focused
        note("\(owner) \(focused ? "focused" : "unfocused")")
    }

    /// Something happened (an event, a check): one line with everyone's state.
    static func note(_ event: String) {
        WatchPerfMonitor.scroll("focus " + event)
        guard enabled else { return }
        let ms = Int(Date().timeIntervalSince(launched) * 1000)
        let state = owners.keys.sorted().map { "\($0)=\(owners[$0] == true ? 1 : 0)" }.joined(separator: " ")
        print("FOCUS +\(ms)ms \(event) | \(state) | holder=\(holder)")
        fflush(stdout)
    }

    /// The owner that holds the crown, or none.
    static var holder: String { owners.filter(\.value).keys.sorted().joined(separator: ",").nilIfEmpty ?? "none" }

    /// `-WatchCrownKeeperOff`: no new scroll views for the crown (`WatchCrownKeeper`), to see it stay lost.
    static let keeperOff = ProcessInfo.processInfo.arguments.contains("-WatchCrownKeeperOff")
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
#endif
