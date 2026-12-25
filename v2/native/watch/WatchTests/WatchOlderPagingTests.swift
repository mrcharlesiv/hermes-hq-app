import Foundation
import Testing
@testable import HermesWatch

// When the watch chat reads the next older page: one per reach of the top. Made-up data only.

@Suite("Watch older pages") struct WatchOlderPagingTests {
    @MainActor @Test func anAllHiddenPageEndsTheHoldWithoutAGeometryChange() {
        let hold = OlderPageHold()
        hold.firstID = "oldest"
        hold.waiting = true
        hold.paging.requested()
        hold.finishIfUnchanged(first: "older")
        #expect(hold.waiting) // The incoming rows still need their offset correction.
        hold.finishIfUnchanged(first: "oldest")
        #expect(!hold.waiting)
        #expect(hold.paging.armed)
    }

    @Test func reachingTheTopAsksOnce() {
        var paging = WatchOlderPaging()
        let ask1 = paging.topChanged(true, settled: true, more: true, waiting: false)
        #expect(ask1)
        // The page is on its way: the status is not `.more`, nothing more is asked.
        let ask2 = paging.topChanged(true, settled: true, more: false, waiting: true)
        #expect(!ask2)
    }

    @Test func aPageArrivingOverTheTopAsksForNoOtherPage() {
        var paging = WatchOlderPaging()
        let ask3 = paging.topChanged(true, settled: true, more: true, waiting: false)
        #expect(ask3)
        paging.requested()
        // The page's rows are in, the status is `.more` again and the view still shows the top (the cascade).
        let ask4 = paging.statusChanged(more: true, settled: true, waiting: false)
        #expect(!ask4)
        paging.pageEnded()
        let ask5 = paging.statusChanged(more: true, settled: true, waiting: false)
        #expect(!ask5)
        // A second look at the same top (the scroll view says it again) asks for nothing either.
        let ask6 = paging.topChanged(true, settled: true, more: true, waiting: false)
        #expect(!ask6)
    }

    @Test func leavingTheTopAndReachingItAgainAsksForTheNextPage() {
        var paging = WatchOlderPaging()
        let ask7 = paging.topChanged(true, settled: true, more: true, waiting: false)
        #expect(ask7)
        paging.requested()
        // The page is held in place: the top is out of view while the read still counts as under way …
        let ask8 = paging.topChanged(false, settled: true, more: false, waiting: true)
        #expect(!ask8)
        paging.pageEnded()
        // … and the person scrolls back up.
        let ask9 = paging.topChanged(true, settled: true, more: true, waiting: false)
        #expect(ask9)
    }

    @Test func aTopThatStayedInViewIsRearmedByLeavingIt() {
        var paging = WatchOlderPaging()
        let ask10 = paging.topChanged(true, settled: true, more: true, waiting: false)
        #expect(ask10)
        paging.requested()
        paging.pageEnded()                                  // still at the top: not armed
        let ask11 = paging.statusChanged(more: true, settled: true, waiting: false)
        #expect(!ask11)
        let ask12 = paging.topChanged(false, settled: true, more: true, waiting: false)   // scrolled down a little
        #expect(!ask12)
        let ask13 = paging.topChanged(true, settled: true, more: true, waiting: false)     // and up again
        #expect(ask13)
    }

    @Test func theTopReachedBeforeTheChatSettledIsReadWhenThePageComes() {
        var paging = WatchOlderPaging()
        // The top is in view while the first page is still loading (the status is not `.more`, the chat not settled).
        let ask14 = paging.topChanged(true, settled: false, more: false, waiting: false)
        #expect(!ask14)
        let ask15 = paging.statusChanged(more: true, settled: false, waiting: false)
        #expect(!ask15)
        let ask16 = paging.statusChanged(more: true, settled: true, waiting: false)
        #expect(ask16)
        let ask17 = paging.statusChanged(more: true, settled: true, waiting: false)      // once
        #expect(!ask17)
    }

    @Test func contentShorterThanTheScreenReadsPagesUntilItFillsIt() {
        var paging = WatchOlderPaging()
        let ask18 = paging.layoutChanged(fits: true, settled: true, more: true, waiting: false)
        #expect(ask18)
        paging.requested()
        let ask19 = paging.layoutChanged(fits: true, settled: true, more: true, waiting: true)     // under way
        #expect(!ask19)
        let ask20 = paging.layoutChanged(fits: true, settled: true, more: true, waiting: false)     // still short: the next
        #expect(ask20)
        paging.requested()
        let ask21 = paging.layoutChanged(fits: false, settled: true, more: true, waiting: false)   // it fills the screen
        #expect(!ask21)
        let ask22 = paging.layoutChanged(fits: true, settled: false, more: true, waiting: false)   // not placed yet
        #expect(!ask22)
        let ask23 = paging.layoutChanged(fits: true, settled: true, more: false, waiting: false)   // nothing older
        #expect(!ask23)
    }

    @Test func theLoadEarlierButtonCountsAsARead() {
        var paging = WatchOlderPaging()
        paging.requested()                                  // the button
        paging.pageEnded()                                  // the page is in, the top is out of view
        let ask24 = paging.topChanged(true, settled: true, more: true, waiting: false)
        #expect(ask24)
    }
    /// One reach of the top over content longer than the screen, every signal the chat view sends on the way: the
    /// page is asked for exactly once.
    @Test func aReachOfTheTopOverLongContentReadsExactlyOnePage() {
        var paging = WatchOlderPaging()
        var asked = 0
        // The chat opens: empty (a short spinner), then the first page, then the end is reached and the chat settles.
        asked += paging.layoutChanged(fits: true, settled: false, more: false, waiting: false) ? 1 : 0
        asked += paging.statusChanged(more: true, settled: false, waiting: false) ? 1 : 0
        asked += paging.layoutChanged(fits: false, settled: false, more: true, waiting: false) ? 1 : 0
        asked += paging.layoutChanged(fits: false, settled: true, more: true, waiting: false) ? 1 : 0   // `settle()`
        #expect(asked == 0)
        // The person scrolls away from the top and back to it: the page is read.
        asked += paging.topChanged(false, settled: true, more: true, waiting: false) ? 1 : 0
        asked += paging.topChanged(true, settled: true, more: true, waiting: false) ? 1 : 0
        #expect(asked == 1)
        paging.requested()
        // The page is under way (the spinner row and the status change), arrives, is held in place, and the read ends.
        asked += paging.layoutChanged(fits: false, settled: true, more: false, waiting: true) ? 1 : 0
        asked += paging.topChanged(true, settled: true, more: false, waiting: true) ? 1 : 0       // the scroll view repeats it
        asked += paging.statusChanged(more: true, settled: true, waiting: true) ? 1 : 0
        paging.pageEnded()
        asked += paging.statusChanged(more: true, settled: true, waiting: false) ? 1 : 0
        asked += paging.layoutChanged(fits: false, settled: true, more: true, waiting: false) ? 1 : 0   // the parsed text grows the rows
        asked += paging.layoutChanged(fits: false, settled: true, more: true, waiting: false) ? 1 : 0
        asked += paging.topChanged(true, settled: true, more: true, waiting: false) ? 1 : 0           // the top is still in view
        #expect(asked == 1)
    }
}
