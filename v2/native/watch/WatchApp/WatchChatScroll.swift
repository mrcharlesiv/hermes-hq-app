import SwiftUI

// The chat's scrolling, finger first (#1149 scroll). Two things used to take the main thread away from the finger or
// move the content under it; each has its own small rule here, and its test (`WatchChatScrollTests`).
//
// 1. The bottom bar's parts reported their frame to the root view on every frame of their slide (0.3 s, every time the
//    controls hid or came back while the person read): each report changed the root's state, which built the root and
//    the whole transcript again, about eighteen times per slide, with all the text laid out again each time. On a watch
//    one such pass is longer than a frame, so the content stopped under the finger. Now a report made while the chat is in
//    its place waits for the frames to stop changing (`WatchLandingReports`) and goes once.
// 2. A long message's parsed text replaced its placeholder (8 lines) while the finger was down, so the content grew by
//    tens of thousands of points under it (the scroll bar flew to the top and the chat was left in the middle).
//    Now a swap waits until nothing touches the scroll view (`WatchScrollGate`), and when it comes while the person
//    is away from the end, `WatchReadingPosition` holds the same point in the same row across layouts.

/// Reports of where the bar's parts rest (`WatchChatStage.landing`), once the frames have stopped changing.
@MainActor final class WatchLandingReports {
    /// How long the frames have to stay the same before a report goes.
    let quiet: Duration
    private var sent: [WatchBarPart: CGRect] = [:]
    private var tasks: [WatchBarPart: Task<Void, Never>] = [:]
    /// Reports that went out (tests, `-WatchPerfLog`).
    private(set) var sends = 0

    init(quiet: Duration = .milliseconds(120)) { self.quiet = quiet }

    /// The frame is wanted at once (the chat is flying in or out: the root reads it for the flight).
    func direct(_ part: WatchBarPart, _ rect: CGRect, send: @escaping (WatchBarPart, CGRect) -> Void) {
        tasks[part]?.cancel(); tasks[part] = nil
        sent[part] = rect
        sends += 1
        send(part, rect)
    }

    /// The frame changed while the chat is in its place (a slide of the bar): the last one goes when it has stopped.
    func later(_ part: WatchBarPart, _ rect: CGRect, send: @escaping (WatchBarPart, CGRect) -> Void) {
        tasks[part]?.cancel(); tasks[part] = nil
        guard !Self.same(sent[part], rect) else { return }
        tasks[part] = Task { [quiet] in
            try? await Task.sleep(for: quiet)
            guard !Task.isCancelled else { return }
            self.tasks[part] = nil
            guard !Self.same(self.sent[part], rect) else { return }
            self.sent[part] = rect
            self.sends += 1
            send(part, rect)
        }
    }

    /// Within half a point is the same place.
    nonisolated static func same(_ old: CGRect?, _ new: CGRect) -> Bool {
        guard let old else { return false }
        return abs(old.minX - new.minX) < 0.5 && abs(old.minY - new.minY) < 0.5
            && abs(old.width - new.width) < 0.5 && abs(old.height - new.height) < 0.5
    }
}

/// While something touches the chat's scroll view (a finger down, a drag, the coasting after it) the parsed text of a
/// long message waits to replace its placeholder: the rows' heights change under the finger otherwise.
@MainActor final class WatchScrollGate {
    static let shared = WatchScrollGate()
    private(set) var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    weak var tracker: ScrollTracker?
    private var released: ContinuousClock.Instant?
    private var motion: ContinuousClock.Instant?

    /// Some watch pans skip .tracking, and offsets can still change after .idle. This is
    /// deliberately just a clock sample, not a task or an observable write per frame.
    func moved() { motion = .now }

    func beforePrepend() async {
        await afterScrolling()
        guard !Task.isCancelled else { return }
        tracker?.reading.capture()
    }

    func setBusy(_ value: Bool) {
        guard busy != value else { return }
        busy = value
        guard !value else { return }
        released = .now
        let waiting = waiters
        waiters = []
        for waiter in waiting { waiter.resume() }
    }

    /// Returns at once when nothing touches the scroll view, else when it is released.
    func untilIdle() async {
        while busy { await withCheckedContinuation { waiters.append($0) } }
    }

    /// A prepend or a Crown recovery can move the indicator. Wait out coasting and the thumb's
    /// fade. A new swipe during the fade starts the wait over. No extra delay if already at rest.
    func afterScrolling(quiet: Duration = .milliseconds(350)) async {
        while !Task.isCancelled {
            await untilIdle()
            // A new pan can still look idle while the thumb fades. Give its geometry
            // and phase callbacks a recognition interval, restarting on either signal.
            guard let last = [released, motion].compactMap({ $0 }).max() else { return }
            let deadline = last + quiet + .milliseconds(220)
            if deadline <= .now { return }
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
        }
    }

    var waitingForIdle: Bool { !waiters.isEmpty }

    func noteSwap() {
        guard let tracker, !busy, !tracker.atBottom, !tracker.followEnd else { return }
        tracker.reading.capture()
    }
}
