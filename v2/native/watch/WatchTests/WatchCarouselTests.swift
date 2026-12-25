import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch bots carousel") struct WatchCarouselTests {
    @Test func restsOnItsFirstBotWithTheButtonsIn() {
        var carousel = WatchCarousel()
        #expect(carousel.phase == .settled && !carousel.showsSideButtons)   // nothing centred yet
        carousel.settle(on: "atlas")
        #expect(carousel.showsSideButtons && carousel.centered == "atlas")
    }

    @Test func scrollingTakesTheButtonsOutAndRestingBringsThemBack() {
        var carousel = WatchCarousel()
        carousel.settle(on: "atlas")
        carousel.scrollingBegan()
        #expect(carousel.phase == .scrolling && !carousel.showsSideButtons)
        let first = carousel.center(on: "nova"), again = carousel.center(on: "nova"), next = carousel.center(on: "scout")
        #expect(first)          // one click
        #expect(!again)         // the same bot: no second click
        #expect(next)
        #expect(!carousel.showsSideButtons)
        carousel.settle(on: "scout")
        #expect(carousel.showsSideButtons && carousel.centered == "scout")
    }

    @Test func openingNeedsARestAndIgnoresScrolling() {
        var carousel = WatchCarousel()
        carousel.settle(on: "nova")
        carousel.scrollingBegan()
        let whileMoving = carousel.open()
        #expect(whileMoving == nil && carousel.phase == .scrolling)
        carousel.settle(on: "scout")
        let opened = carousel.open()
        #expect(opened == "scout" && carousel.phase == .opening && !carousel.showsSideButtons)
        carousel.scrollingBegan()                       // a late scroll event does not undo the opening
        #expect(carousel.phase == .opening)
        let second = carousel.open()
        #expect(second == nil)
        carousel.settle(on: "scout")                    // Back: the carousel rests on the same bot
        #expect(carousel.phase == .settled && carousel.centered == "scout" && carousel.showsSideButtons)
    }

    @Test func interruptedSnapUsesTheActualCentre() {
        var carousel = WatchCarousel()
        carousel.settle(on: "atlas")
        carousel.scrollingBegan()
        carousel.center(on: "nova")
        carousel.scrollingBegan()   // reverse before reaching idle
        carousel.center(on: "atlas")
        #expect(!carousel.canTap("atlas"))
        carousel.finishScroll(nearest: "atlas")
        #expect(carousel.canTap("atlas") && !carousel.canTap("nova"))
        carousel.open()
        carousel.center(on: "nova")
        carousel.finishScroll(nearest: "nova")
        #expect(carousel.phase == .opening && carousel.centered == "atlas")
    }

    @Test func centredBotIsTheNearestToTheMiddle() {
        let rows: [(id: String, midY: Double)] = [("a", 20), ("b", 130), ("c", 250)]
        #expect(WatchCarousel.centeredID(rows, viewportMid: 125) == "b")
        #expect(WatchCarousel.centeredID(rows, viewportMid: 0) == "a")
        #expect(WatchCarousel.centeredID(rows, viewportMid: 400) == "c")
        #expect(WatchCarousel.centeredID(rows, viewportMid: 75) == "a")   // a tie goes to the earlier bot
        #expect(WatchCarousel.centeredID([], viewportMid: 125) == nil)
    }

    @Test func falloffIsZeroAtTheCentreAndOneAtARowAway() {
        #expect(WatchCarousel.falloff(distance: 0, pitch: 120) == 0)
        #expect(WatchCarousel.falloff(distance: -60, pitch: 120) == 0.5)
        #expect(WatchCarousel.falloff(distance: 120, pitch: 120) == 1)
        #expect(WatchCarousel.falloff(distance: 500, pitch: 120) == 1)
        #expect(WatchCarousel.falloff(distance: 10, pitch: 0) == 0)
    }

    @Test func portraitLeavesRoomForTheSideButtons() {
        #expect(WatchCarousel.portraitSize(screenWidth: 205, button: 34) == 104)    // 49 mm: the full size
        #expect(WatchCarousel.portraitSize(screenWidth: 162, button: 30) == 162 - 2 * 40)  // 40 mm: smaller
    }

    @Test func settledPortraitIsBigAndClearsTheButtonRow() {
        // 49 mm: 205 x 251, the bar's buttons (34 pt) start at 251 - 4 - 34 = 213; a header ending at 35 pt.
        let big = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 35, buttonRowTop: 213, nameHeight: 18)
        #expect(big.diameter > 130 && big.diameter <= 205 - 16)
        #expect(big.centerY + big.diameter / 2 + 4 + 18 + 4 <= 213)        // portrait and name end above the buttons
        #expect(big.centerY - big.diameter / 2 >= 35 + 4)                  // and start 4 pt under the header
        // 40 mm: 162 x 197, buttons of 30 pt start at 163.
        let small = WatchCarousel.settledPortrait(screenWidth: 162, screenHeight: 197, headerBottom: 29, buttonRowTop: 163, nameHeight: 18)
        #expect(small.diameter > 90)
        #expect(small.centerY + small.diameter / 2 + 4 + 18 + 4 <= 163)
        #expect(small.centerY - small.diameter / 2 >= 29 + 4)
        // Bigger than the moving portrait (82 pt on 40 mm), so the neighbours are pushed off the screen.
        #expect(small.diameter > WatchCarousel.portraitSize(screenWidth: 162, button: 30) + 8)
        // Two lines under the name (All Gateways Together) leave less room; a tiny screen never goes negative.
        let two = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 35, buttonRowTop: 213, nameHeight: 30)
        #expect(two.diameter == big.diameter - 12)
        #expect(WatchCarousel.settledPortrait(screenWidth: 100, screenHeight: 50, headerBottom: 10, buttonRowTop: 10, nameHeight: 30).diameter == 0)
    }

    @Test func settledPortraitNeverReachesUnderTheHeader() {
        // A taller bar (a real watch) pushes the portrait down and makes it smaller, never over the header.
        let simulator = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 35, buttonRowTop: 213, nameHeight: 18)
        for bottom in stride(from: 20.0, through: 80.0, by: 2.5) {
            let p = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: bottom, buttonRowTop: 213, nameHeight: 18)
            #expect(p.centerY - p.diameter / 2 >= bottom + WatchCarousel.settledGap)
            #expect(p.centerY + p.diameter / 2 + WatchCarousel.settledGap + 18 + WatchCarousel.settledGap <= 213)
            #expect(p.diameter <= simulator.diameter || bottom < 35)
        }
        let lower = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 60, buttonRowTop: 213, nameHeight: 18)
        #expect(lower.diameter < simulator.diameter)
        // Unmeasured (0): 14 % of the height stands in, still with the gap.
        let unmeasured = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 0, buttonRowTop: 213, nameHeight: 18)
        #expect(unmeasured.centerY - unmeasured.diameter / 2 >= 251 * 0.14 + 4)
    }

    @Test func settledPortraitShrinksWithLargeText() {
        // The name line grows with Dynamic Type (about 18 pt at the default, 30 pt at the largest sizes), All
        // Gateways Together adds the gateway's line: the portrait gives way, the gaps stay.
        var last = Double.infinity
        for name in [18.0, 20.0, 24.0, 30.0, 42.0] {
            for (width, height, top, row) in [(205.0, 251.0, 38.0, 213.0), (162.0, 197.0, 31.0, 163.0)] {
                let p = WatchCarousel.settledPortrait(screenWidth: width, screenHeight: height, headerBottom: top, buttonRowTop: row, nameHeight: name)
                #expect(p.centerY - p.diameter / 2 >= top + 4)
                #expect(p.centerY + p.diameter / 2 + 4 + name + 4 <= row)
                if width == 205 { #expect(p.diameter <= last); last = p.diameter }
            }
        }
        // 40 mm at the largest text and two lines: still positive and clear on both sides.
        let tight = WatchCarousel.settledPortrait(screenWidth: 162, screenHeight: 197, headerBottom: 31, buttonRowTop: 163, nameHeight: 54)
        #expect(tight.diameter >= 0 && tight.diameter < 80)
    }

    @Test func settingsIsCentredBetweenTheHeaderAndTheBottom() {
        for (w, h, top, name) in [(205.0, 251.0, 38.0, 18.0), (162.0, 197.0, 31.0, 18.0), (162.0, 197.0, 31.0, 54.0), (205.0, 251.0, 60.0, 30.0)] {
            let p = WatchCarousel.settledSettings(screenWidth: w, screenHeight: h, headerBottom: top, bottomInset: 4, nameHeight: name)
            let above = (p.centerY - p.diameter / 2) - top
            let below = (h - 4) - (p.centerY + p.diameter / 2 + 4 + name)
            #expect(above >= 4)                                  // clear of the header
            #expect(abs((above - 4) - below) < 0.5)              // the block sits in the middle of the room (4 pt kept clear of the header)
            #expect(p.diameter <= w - 16)
        }
        // Calmer than a bot's portrait: a share of it, still centred in the free room and never under the header.
        let bot = WatchCarousel.settledPortrait(screenWidth: 205, screenHeight: 251, headerBottom: 38, buttonRowTop: 213, nameHeight: 18)
        let settings = WatchCarousel.settledSettings(screenWidth: 205, screenHeight: 251, headerBottom: 38, bottomInset: 4, nameHeight: 18,
                                                     limit: bot.diameter * WatchCarousel.settingsShare)
        #expect(settings.diameter <= bot.diameter * WatchCarousel.settingsShare)
        #expect(settings.diameter > bot.diameter * 0.7)
        let above = (settings.centerY - settings.diameter / 2) - 38
        let below = (251.0 - 4) - (settings.centerY + settings.diameter / 2 + 4 + 18)
        #expect(abs((above - 4) - below) < 0.5)
    }

    @Test func theCarouselOwnsTheCrownOnlyWhileItIsTheTopScreen() {
        #expect(WatchCarousel.ownsCrown(entry: .list, pathIsEmpty: true))
        #expect(!WatchCarousel.ownsCrown(entry: .list, pathIsEmpty: false))      // Settings is pushed over it
        for entry in [WatchChatEntry.mounting, .entering, .open, .leaving] {     // a chat on it, or flying back to it
            #expect(!WatchCarousel.ownsCrown(entry: entry, pathIsEmpty: true))
        }
    }
}
