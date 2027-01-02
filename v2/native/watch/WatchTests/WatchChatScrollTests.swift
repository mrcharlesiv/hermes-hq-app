import Foundation
import SwiftUI
import Testing
@testable import HermesWatch

// The chat's scrolling, finger first (#1149 scroll). Made-up numbers.

@Suite("Watch chat scroll: the finger wins") struct WatchChatScrollTests {
    private func sample(y: CGFloat, content: CGFloat, viewport: CGFloat = 251) -> WatchScrollSample {
        WatchScrollSample(y: y, remaining: content - y - viewport, contentHeight: content, viewport: viewport)
    }

    // MARK: the ask for the end

    @Test func aTouchDropsTheAskForTheEndAtOnce() {
        var follow = WatchEndFollow()
        follow.ask()
        #expect(follow.asked)
        follow.touch(true)
        #expect(!follow.asked)
        #expect(follow.touching)
    }

    @Test func noAskIsTakenWhileAFingerIsDownOrTheContentCoasts() {
        var follow = WatchEndFollow()
        follow.touch(true)
        follow.ask()   // a reply growing, a card turning into a receipt: not now
        #expect(!follow.asked)
        follow.touch(false)
        follow.ask()
        #expect(follow.asked)
    }

    @Test func aChangedLayoutDoesNotAskForAnotherScrollWhileTouched() {
        var follow = WatchEndFollow()
        follow.ask()
        let old = sample(y: 4_000, content: 4_300)
        let grew = sample(y: 4_000, content: 25_800)   // rows took their real heights
        let again = follow.step(old: old, new: grew, hasMessages: true, olderPageWaiting: false, animating: false)
        #expect(again == .scrollAgain)
        follow.touch(true)
        follow.ask()
        let touched = follow.step(old: old, new: grew, hasMessages: true, olderPageWaiting: false, animating: false)
        #expect(touched == .wait)
    }

    @MainActor @Test func aRefusedReplyUpdateCannotArmTheNextLayoutAfterCoasting() {
        let tracker = ScrollTracker()
        tracker.followEnd = true
        tracker.follow.touch(true)
        tracker.away = true
        tracker.follow.touch(false)
        // A paragraph was committed after idle. The next line wraps in the plain tail.
        tracker.followEnd = true
        #expect(!tracker.followEnd)   // holdOlderPage also reads this flag
        let step = tracker.follow.step(old: sample(y: 1533, content: 3013.5), new: sample(y: 1533, content: 3030),
                                       hasMessages: true, olderPageWaiting: false, animating: false)
        #expect(step == .wait)
        // Reaching the bottom or explicitly sending a message allows following again.
        tracker.away = false
        tracker.followEnd = true
        #expect(tracker.followEnd)
    }

    @Test func draggingDoesNotAssembleTheTranscriptOnEveryGeometrySample() {
        var follow = WatchEndFollow()
        var reads = 0
        func hasRows() -> Bool { reads += 1; return true }
        follow.touch(true)
        let end = sample(y: 2000, content: 2251)
        _ = follow.step(old: end, new: sample(y: 1990, content: 2251), hasMessages: hasRows(),
                        olderPageWaiting: false, animating: false)
        #expect(reads == 0)
        follow.touch(false)
        follow.ask()
        let step = follow.step(old: end, new: end, hasMessages: hasRows(), olderPageWaiting: false, animating: false)
        #expect(step == .done)
        #expect(reads == 1)
    }

    // A check scheduled before a touch must not replace the scroll view or write an offset
    // when it wakes. Use the same gate as the view, including the phase before the first move.
    @MainActor @Test func onlyIdleCanRenewTheTranscriptOrWriteItsPosition() {
        let tracker = ScrollTracker()
        var keeper = WatchCrownKeeper()
        keeper.focusChanged(true)
        keeper.focusChanged(false)
        var writes: [CGFloat] = []
        func recover() {
            if tracker.recoverCrown(&keeper, owns: true), let y = tracker.offset {
                tracker.ifIdle { writes.append(y) }
            }
        }
        tracker.followEnd = true
        for phase in [ScrollPhase.tracking, .interacting, .decelerating, .interacting, .decelerating, .animating] {
            tracker.phaseChanged(phase)
            tracker.offset = 100
            recover()
            tracker.ifIdle { writes.append(0) }
            #expect(keeper.identity == 0)
            #expect(!keeper.renewed)
            #expect(writes.isEmpty)
            #expect(!tracker.followEnd)
        }
        tracker.offset = 240
        tracker.phaseChanged(.idle)
        recover()
        recover()
        #expect(keeper.identity == 1)
        #expect(writes == [240])
    }

    @MainActor @Test func aTransientLossDuringTheSameContactDoesNotNeedRecovery() {
        var keeper = WatchCrownKeeper()
        let tracker = ScrollTracker()
        keeper.focusChanged(true)
        tracker.phaseChanged(.interacting)
        keeper.focusChanged(false)
        _ = tracker.recoverCrown(&keeper, owns: true)
        keeper.focusChanged(true)
        tracker.phaseChanged(.idle)
        _ = tracker.recoverCrown(&keeper, owns: true)
        #expect(keeper.identity == 0)
    }

    // MARK: stable complete bubbles

    @MainActor @Test func bubbleEqualityIncludesAllVisibleMessageFieldsAndRouting() {
        let host = WatchRichHost()
        let message = WatchMessage(id: "row-1", isUser: false, text: "A reply")
        let chat = WatchOpenTarget(gateway: "account-a", profile: "otto", session: nil, row: nil)
        func bubble(_ value: WatchMessage, speaker: String = "Otto", target: WatchOpenTarget? = nil,
                    presenter: WatchRichHost? = nil) -> WatchStableBubble<EmptyView> {
            WatchStableBubble(message: value, speaker: speaker, chat: target ?? chat, host: presenter ?? host) { EmptyView() }
        }
        let original = bubble(message)
        #expect(original == bubble(message))
        var edited = message; edited.text = "Changed"
        #expect(original != bubble(edited))
        edited = message; edited.liveTail = "Still arriving"
        #expect(original != bubble(edited))
        edited = message; edited.attachments = [.file("notes.txt")]
        #expect(original != bubble(edited))
        edited = message; edited.threadID = "thread-1"; edited.replies = 2
        #expect(original != bubble(edited))
        #expect(original != bubble(message, speaker: "Wren"))
        #expect(original != bubble(message, target: WatchOpenTarget(gateway: "account-b", profile: "otto", session: nil, row: nil)))
        #expect(original != bubble(message, presenter: WatchRichHost()))
    }

    // MARK: rows' heights

    @MainActor private func swap(atEnd: Bool = false, following: Bool = false, touching: Bool = false,
                                 alreadyHeld: Bool = false, parsed: Bool = true) -> CGFloat? {
        let tracker = ScrollTracker(), gate = WatchScrollGate()
        gate.tracker = tracker
        tracker.atBottom = atEnd
        tracker.followEnd = following
        gate.setBusy(touching)
        let rect = CGRect(x: 0, y: 4000, width: 180, height: 300)
        tracker.reading.observe(.init(height: 4365, offset: 4022))
        tracker.reading.record("row", rect)
        if parsed { gate.noteSwap() }
        tracker.reading.observe(.init(height: 25827, offset: alreadyHeld ? 25484 : 4022))
        return tracker.reading.record("row", rect.offsetBy(dx: 0, dy: 21462))?.offset
    }

    @MainActor @Test func aSwapMovesTheOffsetByWhatTheContentGrewBy() {
        #expect(swap() == CGFloat(4_022 + 21_462))
    }

    @MainActor @Test func aSwapLeavesTheOffsetWhenThePersonIsAtTheEndOrAFingerIsDownOrTheEndIsAskedFor() {
        #expect(swap(atEnd: true) == nil)
        #expect(swap(following: true) == nil)
        #expect(swap(touching: true) == nil)
        #expect(swap(parsed: false) == nil)
    }

    @MainActor @Test func aSwapAlreadyKeptInPlaceByTheScrollViewIsNotMovedAgain() {
        #expect(swap(alreadyHeld: true) == nil)
    }
}

@MainActor @Suite("Watch chat scroll: what waits for the finger") struct WatchChatScrollGateTests {
    @Test func aSwapWaitsWhileTheScrollViewIsTouchedAndGoesWhenItIsReleased() async {
        let gate = WatchScrollGate()
        gate.setBusy(true)
        var swapped = false
        let task = Task { await gate.untilIdle(); swapped = true }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(!swapped)
        gate.setBusy(false)
        await task.value
        #expect(swapped)
    }

    @Test func aNewDragDuringTheQuietPeriodKeepsThePageWaiting() async {
        let gate = WatchScrollGate()
        gate.setBusy(true)
        var inserted = false
        let task = Task { await gate.afterScrolling(quiet: .milliseconds(50)); inserted = true }
        await Task.yield()
        gate.setBusy(false)
        await Task.yield()
        gate.setBusy(true)
        try? await Task.sleep(for: .milliseconds(75))
        #expect(!inserted)
        gate.setBusy(false)
        await task.value
        #expect(inserted)
    }

    @Test func oneSwapIsBlamedForOneHeightChange() {
        let gate = WatchScrollGate(), tracker = ScrollTracker()
        gate.tracker = tracker
        tracker.atBottom = false
        tracker.reading.observe(.init(height: 1000, offset: 100))
        let frame = CGRect(x: 0, y: 80, width: 180, height: 80)
        tracker.reading.record("row", frame)
        gate.noteSwap()
        #expect(tracker.reading.record("row", frame.offsetBy(dx: 0, dy: 20))?.offset == 120)
        tracker.reading.observe(.init(height: 1020, offset: 120))
        #expect(tracker.reading.record("row", frame.offsetBy(dx: 0, dy: 40)) == nil)
    }

    @Test func aSwapGoesAtOnceWhenNothingTouchesTheScrollView() async {
        let gate = WatchScrollGate()
        await gate.untilIdle()
        #expect(!gate.busy)
    }

    @Test func everySwapWaitingIsReleasedTogether() async {
        let gate = WatchScrollGate()
        gate.setBusy(true)
        let tasks = (0..<5).map { _ in Task { await gate.untilIdle() } }
        gate.setBusy(false)
        for task in tasks { await task.value }
        #expect(!gate.busy)
    }

    @Test func theBarsSlideReportsOnceNotOncePerFrame() async {
        let reports = WatchLandingReports(quiet: .milliseconds(30))
        var told: [CGRect] = []
        // The slide of the bottom bar: 18 frames of a face moving down 90 pt.
        for frame in 0..<18 {
            reports.later(.face, CGRect(x: 85, y: 200 + CGFloat(frame) * 5, width: 34, height: 34)) { _, rect in told.append(rect) }
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(told.isEmpty)   // still moving
        try? await Task.sleep(for: .milliseconds(120))
        #expect(told.count == 1)
        #expect(told.first?.minY == CGFloat(200 + 17 * 5))
    }

    @Test func aReportWhileTheChatFliesGoesAtOnceAndEndsAWaitingOne() async {
        let reports = WatchLandingReports(quiet: .milliseconds(30))
        var told: [CGRect] = []
        reports.later(.face, CGRect(x: 1, y: 1, width: 34, height: 34)) { _, rect in told.append(rect) }
        reports.direct(.face, CGRect(x: 2, y: 2, width: 34, height: 34)) { _, rect in told.append(rect) }
        #expect(told.count == 1)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(told.count == 1)
        #expect(told.first?.minX == CGFloat(2))
    }

    @Test func aFrameThatDidNotMoveIsNotToldAgain() async {
        let reports = WatchLandingReports(quiet: .milliseconds(10))
        var told = 0
        let rect = CGRect(x: 10, y: 20, width: 34, height: 34)
        reports.direct(.keyboard, rect) { _, _ in told += 1 }
        reports.later(.keyboard, rect.offsetBy(dx: 0.2, dy: 0)) { _, _ in told += 1 }
        try? await Task.sleep(for: .milliseconds(60))
        #expect(told == 1)
    }
}
