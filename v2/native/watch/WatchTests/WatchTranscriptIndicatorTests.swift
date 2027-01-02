import SwiftUI
import Testing
@testable import HermesWatch

@Suite("Transcript scroll indicator") struct WatchTranscriptIndicatorTests {
    private let ultra = WatchIndicatorTrack(screenHeight: 257)
    private let se = WatchIndicatorTrack(screenHeight: 197)

    // 240 pt screen, 40 pt top inset; the resting offset at the top is -40.
    private func sample(_ y: CGFloat, height: CGFloat = 1000) -> WatchScrollSample {
        WatchScrollSample(y: y, remaining: height - y - 240, contentHeight: height, viewport: 240, topInset: 40)
    }

    @Test func measuredTracksAndInwardClamping() {
        #expect(ultra.top == 61.5 && ultra.length == 48)
        #expect(se.top == 33.5 && se.length == 32)
        for track in [ultra, se] {
            let top = track.thumb(sample(-40, height: 9000))
            #expect(top == .init(start: 0, length: 6))
            #expect(track.thumb(sample(-80, height: 9000)) == top)
            let end = track.thumb(sample(8760, height: 9000))
            #expect(end == .init(start: track.length - 6, length: 6))
            #expect(track.thumb(sample(8800, height: 9000)) == end)
        }
    }

    @Test func aRubberBandOnlyShortensTheExposedEnd() {
        #expect(se.thumb(sample(-90, height: 400)) == .init(start: 0, length: 12))
        #expect(se.thumb(sample(210, height: 400)) == .init(start: 20, length: 12))
    }

    @Test func shortTranscriptUsesItsVisibleShareAndOneThatFitsHasNoThumb() {
        #expect(se.thumb(sample(60, height: 400)) == .init(start: 8, length: 16))
        #expect(se.thumb(sample(-40, height: 200)) == nil)
        #expect(se.thumb(sample(-70, height: 100)) == nil)
        #expect(se.thumb(sample(0, height: 0)) == nil)
    }

    @Test func growthDissolvesToTheNewShareWithoutChangingTheOffset() {
        let state = WatchIndicatorState(screenHeight: 197, scale: 2)
        state.show(sample(60, height: 400))
        state.show(sample(60, height: 800), resized: true)
        #expect(state.thumb == .init(start: 4, length: 8))
        #expect(state.revision == 1)
        state.show(sample(160, height: 800))
        #expect(state.revision == 1)
        #expect(state.thumb == .init(start: 8, length: 8))
    }

    @Test func afterAPrependAtRestTheNextDragUsesTheRestoredOffset() {
        let tracker = ScrollTracker()
        tracker.sample = sample(-40, height: 400)
        tracker.phaseChanged(.interacting)
        #expect(tracker.indicator.thumb?.start == 0)
        tracker.phaseChanged(.idle)
        tracker.sample = sample(360, height: 800)
        #expect(tracker.indicator.thumb?.start == 0)
        tracker.phaseChanged(.interacting)
        #expect(tracker.indicator.thumb == tracker.indicator.track.thumb(sample(360, height: 800)))
    }

    @Test func halfAPixelAccumulatesAgainstTheLastPublishedEdges() {
        let state = WatchIndicatorState(screenHeight: 197, scale: 2)
        state.show(sample(-40, height: 512))
        state.show(sample(-38, height: 512))
        state.show(sample(-37, height: 512))
        #expect(state.thumb?.start == 0)
        state.show(sample(-36, height: 512))
        #expect(state.thumb?.start == 0.25)
        state.show(sample(-36, height: 640), resized: true)
        #expect(state.thumb?.length == 10)
    }

    @Test func aNewScrollCancelsRestAndFittingContentHidesImmediately() {
        let state = WatchIndicatorState(screenHeight: 197, scale: 2)
        state.rest()
        #expect(state.phase == .hidden)
        state.show(sample(60))
        state.rest()
        #expect(state.phase == .resting)
        state.show(sample(60))
        state.finishRest()
        #expect(state.phase == .scrolling)
        state.rest()
        state.finishRest()
        #expect(state.phase == .hidden)
        state.show(sample(60))
        state.show(sample(-40, height: 200))
        #expect(state.phase == .hidden && state.thumb == nil)
    }
}
