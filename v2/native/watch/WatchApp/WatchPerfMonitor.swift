import Foundation
import os

/// Signposts for Instruments (`xctrace record --template 'Time Profiler'` or "Points of Interest"; subsystem
/// `ai.hermes.hqnative.watch`, category `perf`). Events are free when nothing records them and are in every
/// configuration; the intervals below are begun and ended by `WatchPerfMonitor` (DEBUG, `-WatchPerfLog`).
nonisolated enum WatchTrace {
    static let signposter = OSSignposter(subsystem: "ai.hermes.hqnative.watch", category: "perf")

    /// A moment worth seeing on the timeline: `carousel.appear`, `chat.open`, `chat.back`, `carousel.settled`.
    static func event(_ name: StaticString) {
        signposter.emitEvent(name)
    }
}

#if DEBUG
/// DEBUG `-WatchPerfLog` (#1149 v5, v8 baseline): how long the main thread works without a break while the chat opens and
/// scrolls, and how often it parses Markdown and draws messages. Prints `PERF` lines to stdout
/// (`simctl launch --console-pty`); every line carries `t` (seconds since launch) and `u` (Unix time, to line the log up
/// with what a script did):
/// - `window`, every half second with activity: `busy` ms the main thread worked, `max` its longest stretch without
///   sleeping (above about 17 ms a frame was missed), `over17` / `slow` stretches above 16.7 / 33 ms, `hitch` the
///   milliseconds by which those stretches overshot 16.7, then the counters since launch (`WatchPerf`) and `extra`;
/// - `counters`, when a counter moved in a half second that had no `window` line;
/// - `stall`, each stretch above 50 ms as it ends;
/// - `mark`, an event (a chat opened or closed) with the counters at that moment;
/// - `mark chat.content.appear ms=…`: the chat's first message view was added, `ms` after `begin chat.open` (once per
///   open); `mark chat.content ms=…`: the frame that holds it was committed (the end of that main-thread stretch), so the
///   time the layout of the messages took is in it. A chat whose messages come from the network says so late;
/// - `done name=… first_ms=… settle_ms=…`: an interval begun with `begin` (`launch` from the process's start, `chat.open`,
///   `chat.back`, `carousel`): `first_ms` is when the first frame after it (after `firstFrame` for `launch`) was
///   committed, `settle_ms` when the last busy (>= 2 ms) stretch ended before the main thread stayed quiet for 0.5 s,
///   with the stretches above 16.7 ms and their overshoot in between. Also a signpost interval for Instruments.
@MainActor final class WatchPerfMonitor {
    static let shared = WatchPerfMonitor()
    /// More to say on each line (the parse cache's size).
    static var extra: () -> String = { "" }
    /// Quiet time that counts as settled, and the least stretch that counts as work.
    private static let quiet = 0.5, busyFloor = 2.0

    private struct Tracked {
        var name: String
        var start: CFAbsoluteTime
        var state: OSSignpostIntervalState
        var waitsForFirstFrame: Bool
        var first: Double?
        var lastBusyEnd: CFAbsoluteTime
        var over17 = 0, spans = 0
        var hitch = 0.0, longest = 0.0
    }

    private var observer: CFRunLoopObserver?
    private var timer: Timer?, settleTimer: Timer?
    private var spanStart: CFAbsoluteTime?
    private var busy = 0.0, longest = 0.0, slow = 0, spans = 0, over17 = 0, hitch = 0.0
    private var tracked: [Tracked] = []
    private let launched = CFAbsoluteTimeGetCurrent()
    /// When the last `chat.open` began and whether its first message is still awaited (`contentShown`).
    private var openBegan: CFAbsoluteTime?
    /// The first message was added at this time (the frame holding it is not committed yet).
    private var contentAdded: CFAbsoluteTime?
    private var contentBegan: CFAbsoluteTime?
    private var lastCounts: [WatchPerf.Counter: Int] = [:]

    static func startIfAsked(_ arguments: [String] = ProcessInfo.processInfo.arguments) {
        guard arguments.contains("-WatchPerfLog"), shared.observer == nil else { return }
        shared.start()
        // The time since the process began (not since this line): the launch interval starts there.
        shared.begin("launch", since: processStart(), awaitingFirst: true)
    }

    static func mark(_ name: String) {
        guard shared.observer != nil else { return }
        shared.emit("mark \(name)")
    }

    /// `-WatchScrollLog` (with `-WatchPerfLog`): one `mark scroll …` line per scroll sample, finger event and scroll
    /// request of the chat, each with the counters (so body passes per frame can be read off), for lining the content's
    /// movement up with the finger's (#1149 scroll).
    static let scrollLogOn = ProcessInfo.processInfo.arguments.contains("-WatchScrollLog")
    static func scroll(_ text: @autoclosure () -> String) {
        guard scrollLogOn, shared.observer != nil else { return }
        shared.emit("mark scroll " + text())
    }

    /// Begins an interval (see the type's note). `since` can be in the past (the launch).
    static func begin(_ name: String, since: CFAbsoluteTime? = nil) {
        guard shared.observer != nil else { return }
        shared.tracked.removeAll { $0.name == name }
        if name == "chat.open" { shared.openBegan = since ?? CFAbsoluteTimeGetCurrent() }
        shared.begin(name, since: since ?? CFAbsoluteTimeGetCurrent(), awaitingFirst: false)
    }

    /// The chat's first message was drawn: `mark chat.content ms=…` since the last `begin chat.open`, once.
    static func contentShown() {
        guard shared.observer != nil, let began = shared.openBegan else { return }
        shared.openBegan = nil
        shared.contentBegan = began
        shared.contentAdded = CFAbsoluteTimeGetCurrent()
        shared.emit(String(format: "mark chat.content.appear ms=%.1f", (CFAbsoluteTimeGetCurrent() - began) * 1000))
    }

    /// `begin`, unless an interval of that name is still running (a scroll's many phase changes are one interval).
    static func beginIfNone(_ name: String) {
        guard shared.observer != nil, !shared.tracked.contains(where: { $0.name == name }) else { return }
        begin(name)
    }

    /// The first screen of `launch` is on: the frame committed at the end of this stretch is the first one.
    static func firstFrame(_ name: String) {
        guard shared.observer != nil, let i = shared.tracked.firstIndex(where: { $0.name == name }) else { return }
        shared.tracked[i].waitsForFirstFrame = false
        shared.emit("mark \(name).firstFrame")
    }

    private static func processStart() -> CFAbsoluteTime {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return CFAbsoluteTimeGetCurrent() }
        let t = info.kp_proc.p_un.__p_starttime
        return Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000 - kCFAbsoluteTimeIntervalSince1970
    }

    private func begin(_ name: String, since: CFAbsoluteTime, awaitingFirst: Bool) {
        let state = WatchTrace.signposter.beginInterval("interval", "\(name, privacy: .public)")
        // `launch` waits for `firstFrame`; the others take the next committed frame as their first.
        tracked.append(Tracked(name: name, start: since, state: state, waitsForFirstFrame: awaitingFirst, lastBusyEnd: since))
        emit("mark begin \(name)")
        if settleTimer == nil {
            settleTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                MainActor.assumeIsolated { WatchPerfMonitor.shared.checkSettled() }
            }
        }
    }

    private func start() {
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        // Last of the run loop's observers: a stretch ends after SwiftUI's update and Core Animation's commit.
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { _, activity in
            MainActor.assumeIsolated { WatchPerfMonitor.shared.observe(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { WatchPerfMonitor.shared.report() }
        }
        spanStart = CFAbsoluteTimeGetCurrent()
        emit("start")
    }

    private func observe(_ activity: CFRunLoopActivity) {
        let now = CFAbsoluteTimeGetCurrent()
        if activity == .afterWaiting { spanStart = now; return }
        guard let start = spanStart else { return }
        spanStart = nil
        let ms = (now - start) * 1000
        if let began = contentBegan, contentAdded != nil {
            contentAdded = nil
            contentBegan = nil
            emit(String(format: "mark chat.content ms=%.1f", (now - began) * 1000))
        }
        busy += ms
        spans += 1
        longest = max(longest, ms)
        if ms > 16.7 { over17 += 1; hitch += ms - 16.7 }
        if ms > 33 { slow += 1 }
        if ms > 50 { emit(String(format: "stall ms=%.1f", ms)) }
        for i in tracked.indices {
            if tracked[i].first == nil, !tracked[i].waitsForFirstFrame { tracked[i].first = (now - tracked[i].start) * 1000 }
            tracked[i].spans += 1
            tracked[i].longest = max(tracked[i].longest, ms)
            if ms > 16.7 { tracked[i].over17 += 1; tracked[i].hitch += ms - 16.7 }
            if ms >= Self.busyFloor { tracked[i].lastBusyEnd = now }
        }
    }

    private func checkSettled() {
        let now = CFAbsoluteTimeGetCurrent()
        for t in tracked where now - t.lastBusyEnd >= Self.quiet && t.first != nil {
            WatchTrace.signposter.endInterval("interval", t.state, "\(t.name, privacy: .public)")
            emit(String(format: "done name=%@ first_ms=%.1f settle_ms=%.1f max=%.1f over17=%d hitch=%.1f spans=%d", t.name,
                        t.first ?? 0, (t.lastBusyEnd - t.start) * 1000, t.longest, t.over17, t.hitch, t.spans))
        }
        tracked.removeAll { now - $0.lastBusyEnd >= Self.quiet && $0.first != nil }
        if tracked.isEmpty { settleTimer?.invalidate(); settleTimer = nil }
    }

    private func report() {
        // A counter that moved while no stretch was long enough for a `window` line (a view body that cost under 2 ms):
        // said on its own, so a script can tell that nothing was recomputed during a quiet time.
        let counts = WatchPerf.snapshot()
        let moved = counts != lastCounts
        lastCounts = counts
        // The timer's own wake-up is a tiny stretch: only real work is worth a line.
        guard busy > 2 else {
            busy = 0; longest = 0; slow = 0; spans = 0; over17 = 0; hitch = 0
            if moved { emit("counters") }
            return
        }
        emit(String(format: "window busy=%.1f max=%.1f over17=%d hitch=%.1f slow=%d spans=%d", busy, longest, over17, hitch, slow, spans))
        busy = 0; longest = 0; slow = 0; spans = 0; over17 = 0; hitch = 0
    }

    private func emit(_ what: String) {
        let counts = WatchPerf.snapshot()
        let counters = WatchPerf.Counter.allCases.map { "\($0.rawValue)=\(counts[$0, default: 0])" }.joined(separator: " ")
        let now = CFAbsoluteTimeGetCurrent()
        let line = String(format: "PERF t=%.3f u=%.3f ", now - launched, now + kCFAbsoluteTimeIntervalSince1970) + what + " | " + counters + " " + Self.extra()
        print(line)
        fflush(stdout)
    }
}
#endif
