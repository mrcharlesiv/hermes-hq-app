import Foundation
import Testing
@testable import HermesWatch

// A chat opens at its end, also when its messages are there on the first frame (restored from the cache) and the
// view is still growing while the end is asked for (#1149). Made-up numbers.

@Suite("Watch end follow") struct WatchEndFollowTests {
    private func sample(y: CGFloat, content: CGFloat, viewport: CGFloat, inset: CGFloat = 48) -> WatchScrollSample {
        WatchScrollSample(y: y, remaining: content + inset - y - viewport, contentHeight: content, viewport: viewport)
    }

    /// The Ultra 3's heavy chat from the cache, as the scroll view reported it (rounded): the rows' real heights land at
    /// once (2 150 → 8 519 pt), the first ask glides inside the chat's flight while the view grows (151 → 257 pt),
    /// and the glide stops 304 pt short of the end.
    private let recorded: [WatchScrollSample] = [
        WatchScrollSample(y: 0, remaining: 2047, contentHeight: 2150, viewport: 151),
        WatchScrollSample(y: 0, remaining: 8416, contentHeight: 8519, viewport: 151),     // the rows got their heights
        WatchScrollSample(y: 6284, remaining: 2132, contentHeight: 8519, viewport: 151),  // the glide
        WatchScrollSample(y: 7944, remaining: 387, contentHeight: 8519, viewport: 234),   // the view grows under it
        WatchScrollSample(y: 8017, remaining: 310, contentHeight: 8519, viewport: 239),   // the glide ends here
        WatchScrollSample(y: 8012, remaining: 309, contentHeight: 8519, viewport: 244),
        WatchScrollSample(y: 8005, remaining: 305, contentHeight: 8519, viewport: 255),
        WatchScrollSample(y: 8005, remaining: 304, contentHeight: 8519, viewport: 257),   // the view's last size
    ]

    private func step(_ follow: inout WatchEndFollow, _ old: WatchScrollSample, _ new: WatchScrollSample, messages: Bool = true,
                      older: Bool = false, animating: Bool = false) -> WatchEndFollow.Step {
        follow.step(old: old, new: new, hasMessages: messages, olderPageWaiting: older, animating: animating)
    }

    private func asked() -> WatchEndFollow { var f = WatchEndFollow(); f.ask(); return f }

    @Test func aViewGrowingUnderTheFirstAskIsAskedForTheEndAgain() {
        // Without this, the last samples (the view resizing, nothing else moving) ask for nothing and the chat
        // stays 304 pt short of its end.
        var follow = asked()
        var steps: [WatchEndFollow.Step] = []
        for (old, new) in zip(recorded, recorded.dropFirst()) { steps.append(step(&follow, old, new)) }
        #expect(steps == [.scrollAgain, .wait, .scrollAgain, .scrollAgain, .scrollAgain, .scrollAgain, .scrollAgain])
        #expect(follow.asked)
    }

    @Test func theAskIsOverOnlyAtTheEndItself() {
        // Short by 3 pt with the view still growing: the ask is made again (it used to end here, 9 px above where the
        // same chat rests when it comes from the network).
        var follow = asked()
        let near = WatchScrollSample(y: 8307, remaining: 3, contentHeight: 8519, viewport: 256)
        let before = WatchScrollSample(y: 8306, remaining: 4, contentHeight: 8519, viewport: 255)
        #expect(step(&follow, before, near) == .scrollAgain)
        #expect(follow.asked)
        let end = WatchScrollSample(y: 8310, remaining: 0, contentHeight: 8519, viewport: 257)
        #expect(step(&follow, near, end) == .done)
        #expect(!follow.asked)
        #expect(step(&follow, end, end) == .wait)
    }

    @Test func aRestShortOfTheEndByAFewPointsIsAskedTwiceThenAccepted() {
        var follow = asked()
        let a = WatchScrollSample(y: 8305, remaining: 3, contentHeight: 8519, viewport: 257)
        let b = WatchScrollSample(y: 8306, remaining: 3, contentHeight: 8519, viewport: 257)
        #expect(step(&follow, a, b) == .scrollAgain)
        #expect(step(&follow, b, a) == .scrollAgain)
        #expect(step(&follow, a, b) == .done)
        #expect(!follow.asked)
    }

    @Test func nothingChangingFarFromTheEndAsksNoMore() {
        // The same layout and size, far from the end (an animation may be on its way): no ask on every frame.
        var follow = asked()
        let a = recorded[7]
        let b = WatchScrollSample(y: 8100, remaining: 204, contentHeight: 8519, viewport: 257)
        #expect(step(&follow, a, b) == .wait)
        #expect(step(&follow, b, a, animating: true) == .wait)
    }

    @Test func noEndIsDoneWithoutMessages() {
        var follow = asked()
        let end = WatchScrollSample(y: 8310, remaining: 0, contentHeight: 8519, viewport: 257)
        #expect(step(&follow, end, end, messages: false) == .wait)
        #expect(follow.asked)
        let empty = WatchScrollSample(y: 0, remaining: -85, contentHeight: 0, viewport: 151)
        #expect(step(&follow, empty, empty) == .wait)
    }

    @Test func aPersonWhoScrolledUpIsNotBroughtBack() {
        // The first touch drops the ask (`onScrollPhaseChange` → `.interacting`); the view resizing or a fresh page
        // growing the content after that must not move them.
        var follow = asked()
        follow.drop()
        let old = sample(y: 3000, content: 8519, viewport: 151)
        let new = sample(y: 3000, content: 8900, viewport: 257)
        #expect(step(&follow, old, new) == .wait)
        #expect(step(&follow, old, WatchScrollSample(y: 8310, remaining: 0, contentHeight: 8519, viewport: 257)) == .wait)
    }

    @Test func anOlderPageArrivingIsHeldInPlaceNotFollowedToTheEnd() {
        var follow = asked()
        let old = sample(y: 100, content: 8519, viewport: 257)
        let new = sample(y: 100, content: 9100, viewport: 257)
        #expect(step(&follow, old, new, older: true) == .wait)
    }

    @Test func theChromesEndIsWithinFourPoints() {
        #expect(WatchEndFollow.isAtEnd(sample(y: 8307, content: 8519, viewport: 257)))
        #expect(!WatchEndFollow.isAtEnd(sample(y: 8300, content: 8519, viewport: 257)))
    }
}
