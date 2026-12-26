import Testing
@testable import HermesWatch

@Suite("Carousel interrupted scrolling") struct WatchFingerTouchTests {
    private func appearance(_ distance: Double, reduceMotion: Bool = false) -> WatchCarousel.Appearance {
        WatchCarousel.Appearance(distance: distance, pitch: 130, size: 104, diameter: 140,
                                 settledOffset: -13, nameHeight: 18, reduceMotion: reduceMotion)
    }

    @Test func centredPortraitAndNameMatchTheFlightOrigin() {
        let centre = appearance(0)
        #expect(centre.scale == 1 && centre.offset == -13 && centre.opacity == 1)
        #expect(centre.labelScale == 1 && centre.labelOffset == -13 + 70 + 4 + 9)
        #expect(appearance(130).opacity == 0 && appearance(-130).opacity == 0)
    }

    @Test func scaleFallsAwaySymmetricallyAndNeverOvershoots() {
        var previous = 1.0
        for i in 0...260 {
            let distance = Double(i)
            let row = appearance(distance)
            #expect(row == appearance(-distance))
            #expect(row.scale > 0 && row.scale <= previous)
            #expect((0...1).contains(row.opacity))
            previous = row.scale
        }
    }

    @Test func reverseMidGrowthWithoutALiftOrAnIdleEvent() {
        // Sample the row again as the scroll reverses: no touch-end or predicted-target reset.
        let approach = [65.0, 40, 20, 10].map { appearance($0).scale }
        let reversal = [10.0, 20, 40, 65].map { appearance($0).scale }
        #expect(approach == Array(reversal.reversed()))
        #expect(approach[3] > 0.9 && reversal[3] < 0.5)
    }

    @Test func cancelledSnapCannotLeaveTwoLargePortraits() {
        for offset in [0.0, 45, 93, 120, 110, 63, 24, 0] {
            let a = appearance(WatchCarousel.rowOffset(0, scrolled: offset, pitch: 130))
            let b = appearance(WatchCarousel.rowOffset(1, scrolled: offset, pitch: 130))
            #expect(min(a.scale, b.scale) < 0.5)
        }
    }

    @Test func reduceMotionKeepsScaleFixedAndFadesTheNeighbours() {
        #expect(appearance(0, reduceMotion: true).scale == appearance(52, reduceMotion: true).scale)
        #expect(appearance(0, reduceMotion: true).opacity == 1)
        #expect(appearance(130, reduceMotion: true).opacity == 0)
    }
}
