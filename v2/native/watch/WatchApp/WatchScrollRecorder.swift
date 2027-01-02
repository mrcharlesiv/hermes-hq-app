import SwiftUI
import WatchKit

/// Measures the chat's scrolling on the watch itself and keeps the last scrolls' numbers (`WatchScrollLog`): in memory
/// and in one small file in the app's own folder. Nothing but numbers, the mode and the input the person named; nothing
/// is sent anywhere.
///
/// It cannot see the finger land. Its clock starts when the scroll view reports the pan (`interacting`), which is after
/// the touch-down and after the system has recognised a pan. The nearest it gets to the time before that is how long the
/// main thread had been busy without a pause when the pan was reported.
@MainActor final class WatchScrollRecorder {
    static let shared = WatchScrollRecorder()

    private(set) var log: WatchScrollLog
    private let file: URL
    private var tally: WatchScrollTally?
    private var closing: Task<Void, Never>?
    private var spot: (offset: Double, progress: Double, height: Double)?
    private var focusLostAt: Double?
    private var chats = 0
    private var observer: CFRunLoopObserver?
    private var stretchBegan: Double?
    private var pinger: DispatchSourceTimer?
    private var pingsUntil = 0.0
    /// How often the main thread is asked to answer during the first 300 ms, seconds.
    private static let ping = 0.008

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    init(file: URL? = nil) {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.file = file ?? folder.appendingPathComponent("watch-scroll-recorder.json")
        log = WatchScrollLog.load(from: self.file)
    }

    /// What the person says the next scrolls are made with.
    func setInput(_ input: WatchScrollInput) {
        log.input = input
        Self.write(log, to: file)
    }

    /// Start of the guided test (`WatchScrollLog.startTest`).
    func startTest() {
        tally = nil
        log.startTest()
        Self.write(log, to: file)
    }

    /// Stop: the scroll under way counts, and what there is so far is the result.
    func stopTest() {
        finish()
        log.stopTest()
        Self.write(log, to: file)
    }

    func clear() {
        tally = nil
        log.clear()
        Self.write(log, to: file)
    }

    /// A chat is on screen: the run loop is watched while one is.
    func chatOpened() {
        chats += 1
        guard observer == nil else { return }
        let activities = CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, CFIndex.max) { [weak self] _, activity in
            MainActor.assumeIsolated { self?.loop(activity) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = observer
    }

    func chatClosed() {
        chats = max(0, chats - 1)
        finish()
        spot = nil
        focusLostAt = nil
        guard chats == 0, let observer else { return }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        self.observer = nil
        stretchBegan = nil
    }

    private func loop(_ activity: CFRunLoopActivity) {
        stretchBegan = activity == .afterWaiting ? Self.now : nil
    }

    /// The chat's view was built again.
    func bodyEvaluated() {
        guard tally != nil else { return }
        tally?.bodyEvaluated(at: Self.now)
    }

    /// The transcript's scroll phase changed.
    func phaseChanged(_ phase: ScrollPhase, mode: WatchChatScrolling, rows: Int) {
        let now = Self.now
        switch phase {
        case .interacting:
            // A pan while the last one still coasts is a scroll of its own.
            finish()
            let lead = focusLostAt.flatMap { now - $0 <= 0.5 ? (now - $0) * 1000 : nil }
            let lost = lead != nil
            focusLostAt = nil
            tally = WatchScrollTally(mode: mode, input: log.input, rows: rows, at: now,
                                     busyBefore: stretchBegan.map { (now - $0) * 1000 } ?? 0, focusLostBefore: lost, touchLead: lead,
                                     offset: spot?.offset, progress: spot?.progress ?? 0, height: spot?.height ?? 0)
            startPings()
        case .idle:
            guard tally != nil else { return }
            tally?.rest(at: now)
            closing?.cancel()
            closing = Task { [weak self] in
                try? await Task.sleep(for: .seconds(WatchScrollTally.after))
                guard !Task.isCancelled else { return }
                self?.finish()
            }
        default: break
        }
    }

    /// The scroll view reported where it is.
    func sample(offset: Double, progress: Double, height: Double) {
        spot = (offset, progress, height)
        guard tally != nil else { return }
        tally?.sample(offset: offset, progress: progress, height: height, at: Self.now)
    }

    /// The transcript's crown focus changed. `owns`: the chat is in front with nothing over it.
    func focusChanged(_ focused: Bool, owns: Bool) {
        guard !focused, owns else { return }
        if let tally, tally.isOpen(at: Self.now), tally.rested == nil { self.tally?.focusLost() } else { focusLostAt = Self.now }
    }

    /// A new scroll view was made for the crown.
    func renewed() {
        tally?.renewed()
    }

    private func finish() {
        closing?.cancel()
        closing = nil
        stopPings()
        guard let tally else { return }
        self.tally = nil
        // The tap on the wrist: now the crown; then: done.
        switch log.add(tally.record) {
        case .crown: WKInterfaceDevice.current().play(.notification)
        case .done: WKInterfaceDevice.current().play(.success)
        default: break
        }
        Self.write(log, to: file)
    }

    /// Off the main thread (a scroll may be starting), one write after the other.
    nonisolated private static let disk = DispatchQueue(label: "watch.scroll.recorder", qos: .utility)

    nonisolated private static func write(_ log: WatchScrollLog, to url: URL) {
        disk.async { log.save(to: url) }
    }

    /// For the first 300 ms the main thread is asked every few milliseconds to answer; how long each answer took is how
    /// long it was held up.
    private func startPings() {
        stopPings()
        let timer = Self.pinger(every: Self.ping, to: self)
        pingsUntil = Self.now + WatchScrollTally.window
        pinger = timer
        timer.resume()
    }

    nonisolated private static func pinger(every interval: Double, to recorder: WatchScrollRecorder) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(1))
        timer.setEventHandler { [weak recorder] in
            let posted = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async {
                let waited = (ProcessInfo.processInfo.systemUptime - posted) * 1000
                MainActor.assumeIsolated { recorder?.answered(waited, postedAt: posted) }
            }
        }
        return timer
    }

    private func stopPings() {
        pinger?.cancel()
        pinger = nil
    }

    private func answered(_ ms: Double, postedAt time: Double) {
        if time > pingsUntil { stopPings() }
        tally?.blocked(ms, postedAt: time, every: Self.ping)
    }
}
