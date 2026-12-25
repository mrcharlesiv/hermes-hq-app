import Foundation
import Testing
@testable import HermesWatch

// What counts as the person scrolling the chat (the controls slide out on a scroll back). Made-up numbers.

@Suite("Watch scroll sample") struct WatchScrollSampleTests {
    private func sample(y: CGFloat, content: CGFloat = 1000, viewport: CGFloat = 200) -> WatchScrollSample {
        WatchScrollSample(y: y, remaining: content - y - viewport, contentHeight: content, viewport: viewport)
    }

    @Test func aMovedOffsetWithTheSameSizesIsTheDragOfAFinger() {
        #expect(sample(y: 600).isPersonScroll(since: sample(y: 620)))
    }

    @Test func aViewResizedUnderTheEndIsNotAScroll() {
        // The bars slide in as the chat lands: the view grows, `y` moves up and the end stays where it was.
        let before = sample(y: 700, viewport: 100)
        let after = sample(y: 650, viewport: 150)
        #expect(!after.isPersonScroll(since: before))
        #expect(after.remaining == before.remaining)
    }

    @Test func growingContentIsNotAScroll() {
        #expect(!sample(y: 600, content: 1100).isPersonScroll(since: sample(y: 600)))
    }
}
