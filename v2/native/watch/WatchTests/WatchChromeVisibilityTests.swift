import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch chat controls while scrolling") struct WatchChromeVisibilityTests {
    @Test func opensShownAtTheEnd() {
        let chrome = WatchChromeVisibility()
        #expect(chrome.phase == .shown && chrome.barsVisible && !chrome.arrowVisible)
    }

    @Test func scrollingUpHidesTheBarsAndTheArrowWaitsForThem() {
        var chrome = WatchChromeVisibility()
        chrome.scrolledUp()
        #expect(chrome.phase == .hiding && !chrome.barsVisible && !chrome.arrowVisible)
        // Scrolling back down while the bar is still leaving must not bring the arrow in on top of it.
        chrome.scrolledDown()
        #expect(chrome.phase == .hiding)
        chrome.settled(atBottom: false)
        #expect(chrome.phase == .hidden)
    }

    @Test func scrollingDownBringsTheArrowAndScrollingUpTakesItAway() {
        var chrome = WatchChromeVisibility()
        chrome.scrolledUp(); chrome.settled(atBottom: false)
        chrome.scrolledDown()
        #expect(chrome.phase == .arrow && chrome.arrowVisible && !chrome.barsVisible)
        chrome.scrolledUp()
        #expect(chrome.phase == .hidden)
    }

    @Test func theArrowLeavesBeforeTheBarReturns() {
        var chrome = WatchChromeVisibility()
        chrome.scrolledUp(); chrome.settled(atBottom: false); chrome.scrolledDown()
        chrome.reachedBottom()
        #expect(chrome.phase == .arrowLeaving)
        #expect(!chrome.arrowVisible && !chrome.barsVisible)   // neither on screen in this phase
        chrome.settled(atBottom: true)
        #expect(chrome.phase == .shown && chrome.barsVisible && !chrome.arrowVisible)
    }

    @Test func reachingTheEndWithoutTheArrowBringsTheBarsBack() {
        var chrome = WatchChromeVisibility()
        chrome.scrolledUp(); chrome.settled(atBottom: false)
        chrome.reachedBottom()
        #expect(chrome.phase == .shown)
    }

    @Test func endReachedWhileHidingSettlesIntoShown() {
        var chrome = WatchChromeVisibility()
        chrome.scrolledUp()
        chrome.reachedBottom()
        #expect(chrome.phase == .hiding)
        chrome.settled(atBottom: true)
        #expect(chrome.phase == .shown)
    }

    @Test func barAndArrowAreNeverVisibleTogether() {
        var chrome = WatchChromeVisibility()
        let events: [(inout WatchChromeVisibility) -> Void] = [
            { $0.scrolledUp() }, { $0.scrolledDown() }, { $0.reachedBottom() },
            { $0.settled(atBottom: false) }, { $0.settled(atBottom: true) },
            { $0.setLocked(true) }, { $0.setLocked(false) },
        ]
        var seed: UInt64 = 7
        for _ in 0..<5000 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            events[Int(seed >> 33) % events.count](&chrome)
            #expect(!(chrome.barsVisible && chrome.arrowVisible))
        }
    }

    @Test func dictationAndSheetsKeepTheControlsInPlace() {
        var chrome = WatchChromeVisibility()
        chrome.setLocked(true)
        chrome.scrolledUp(); chrome.scrolledDown()
        #expect(chrome.phase == .shown)
        chrome.setLocked(false)
        chrome.scrolledUp()
        #expect(chrome.phase == .hiding)
    }

    @Test func startingDictationBringsHiddenControlsBack() {
        var chrome = WatchChromeVisibility()
        chrome.scrolledUp(); chrome.settled(atBottom: false)
        chrome.setLocked(true)
        #expect(chrome.phase == .shown)
        var withArrow = WatchChromeVisibility()
        withArrow.scrolledUp(); withArrow.settled(atBottom: false); withArrow.scrolledDown()
        withArrow.setLocked(true)
        #expect(withArrow.phase == .arrowLeaving)
        withArrow.settled(atBottom: false)
        #expect(withArrow.phase == .shown)
    }
}

@Suite("Watch scroll direction") struct WatchScrollDirectionTests {
    @Test func reportsADirectionOncePerRunAfterTheThreshold() {
        var detector = WatchScrollDirectionDetector(threshold: 8)
        #expect(detector.feed(100) == nil)
        #expect(detector.feed(97) == nil)
        #expect(detector.feed(93) == nil)
        #expect(detector.feed(91) == .up)       // 9 pt up in total
        #expect(detector.feed(80) == nil)       // the same run: not again
    }

    @Test func smallDriftIsIgnored() {
        var detector = WatchScrollDirectionDetector(threshold: 8)
        _ = detector.feed(100)
        for offset in [102.0, 99, 103, 98, 104, 100] { #expect(detector.feed(offset) == nil) }
    }

    @Test func turningAroundStartsANewRun() {
        var detector = WatchScrollDirectionDetector(threshold: 8)
        _ = detector.feed(100)
        #expect(detector.feed(90) == .up)
        #expect(detector.feed(94) == nil)       // 4 pt back down: below the threshold
        #expect(detector.feed(99) == .down)     // 9 pt down in the new run
    }

    @Test func resetForgetsTheRun() {
        var detector = WatchScrollDirectionDetector(threshold: 8)
        _ = detector.feed(100); _ = detector.feed(95)
        detector.reset()
        #expect(detector.feed(40) == nil)       // the jump after a reset is not a scroll
        #expect(detector.feed(30) == .up)
    }
}

@Suite("Watch chat Back button") struct WatchChatBackTests {
    /// v8: Back from a chat read upward (bar slid out, maybe the arrow up) brings the controls back before the flight.
    @Test func backBringsTheControlsBackFromAnyPhase() {
        var hidden = WatchChromeVisibility(); hidden.scrolledUp(); hidden.settled(atBottom: false)
        var arrow = hidden; arrow.scrolledDown()
        var hiding = WatchChromeVisibility(); hiding.scrolledUp()
        var leavingArrow = arrow; leavingArrow.reachedBottom()
        for var chrome in [hidden, arrow, hiding, leavingArrow, WatchChromeVisibility()] {
            chrome.leaving()
            #expect(chrome.phase == .shown && chrome.barsVisible && !chrome.arrowVisible)
        }
    }

    /// v8: the bar slid out reports its face 90 pt lower; the carousel measures from where it rests, so its portrait
    /// after Back is the size it has with the bar in place (not grown into the buttons' room).
    @Test func theCarouselMeasuresFromTheBarAtRest() {
        let restingTop = 207.0, lift = 90.0
        #expect(WatchChromeVisibility.restingY(restingTop + lift, lift: lift) == restingTop)
        let shown = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 30, buttonRowTop: restingTop, nameHeight: 17)
        let measured = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 30,
                                                     buttonRowTop: WatchChromeVisibility.restingY(restingTop + lift, lift: lift), nameHeight: 17)
        let slidOut = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 30, buttonRowTop: restingTop + lift, nameHeight: 17)
        #expect(measured == shown)
        #expect(slidOut.diameter > shown.diameter)   // the v7 bug: the portrait grew into the room of the slid-out bar
    }
}
