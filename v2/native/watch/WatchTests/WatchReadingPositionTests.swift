import Foundation
import Testing
@testable import HermesWatch

@MainActor @Suite("Watch chat reading position") struct WatchReadingPositionTests {
    private func atTop() -> WatchReadingPosition {
        let reading = WatchReadingPosition()
        reading.observe(.init(height: 1295, offset: 0))
        reading.record("151", CGRect(x: 0, y: 37, width: 180, height: 33))
        reading.record("152", CGRect(x: 0, y: 77, width: 180, height: 33))
        reading.capture()
        return reading
    }

    @Test func aSecondLayoutBeforeAcknowledgementRestoresBothIncrements() {
        let reading = atTop()
        reading.observe(.init(height: 5876, offset: 0))
        let first = reading.record("151", CGRect(x: 0, y: 4618, width: 180, height: 33))
        #expect(first?.offset == 4581)
        reading.capture()
        reading.observe(.init(height: 8451.5, offset: 0))
        let second = reading.record("151", CGRect(x: 0, y: 7193.5, width: 180, height: 33))
        #expect(second?.offset == 7156.5)
        #expect(second?.generation == first?.generation)
        #expect(reading.pending == second)
        reading.observe(.init(height: 8451.5, offset: 4581))
        #expect(reading.pending == second)
        reading.observe(.init(height: 8451.5, offset: 7156.5))
        #expect(reading.pending == nil)
    }

    @Test func anUnrecognizedPanCancelsEvenBeforeThePhaseChanges() {
        let reading = atTop()
        let request = reading.record("151", CGRect(x: 0, y: 4618, width: 180, height: 33))
        #expect(request != nil)
        reading.observe(.init(height: 5876, offset: -2))
        #expect(reading.pending == nil)
        #expect(reading.record("151", CGRect(x: 0, y: 7193.5, width: 180, height: 33)) == nil)
    }

    @Test func navigationAndLateCallbacksCannotReviveAnOldTarget() throws {
        let reading = atTop()
        let first = try #require(reading.record("151", CGRect(x: 0, y: 100, width: 180, height: 33)))
        reading.cancel()
        #expect(reading.record("151", CGRect(x: 0, y: 37, width: 180, height: 33)) == nil)
        reading.capture()
        let next = try #require(reading.record("151", CGRect(x: 0, y: 100, width: 180, height: 33)))
        #expect(next.offset == first.offset)
        #expect(next.generation != first.generation)
        #expect(reading.pending != first)
    }

    @Test func onlyGrowthAboveThePartlyReadRowCounts() {
        let reading = WatchReadingPosition()
        reading.observe(.init(height: 1000, offset: 105))
        reading.record("a", CGRect(x: 0, y: 0, width: 180, height: 90))
        reading.record("b", CGRect(x: 0, y: 97, width: 180, height: 300))
        reading.capture()
        reading.observe(.init(height: 2000, offset: 105))
        #expect(reading.record("b", CGRect(x: 0, y: 97, width: 180, height: 650)) == nil)
        let request = reading.record("b", CGRect(x: 0, y: 117, width: 180, height: 650))
        #expect(request?.offset == 125)
        #expect(reading.record("b", CGRect(x: 0, y: 117, width: 180, height: 650)) == nil)
    }

    @Test func aPhaseChangeDiscardsTheTarget() {
        let tracker = ScrollTracker()
        tracker.reading.observe(.init(height: 1000, offset: 90))
        tracker.reading.record("row", CGRect(x: 0, y: 10, width: 180, height: 100))
        tracker.reading.capture()
        tracker.phaseChanged(.interacting)
        tracker.phaseChanged(.idle)
        #expect(tracker.reading.record("row", CGRect(x: 0, y: 150, width: 180, height: 100)) == nil)
    }

    // A new scroll view (the crown's renewal)

    /// Reading 100 pt into row "a", 14 000 pt before the end.
    private func farFromTheEnd() -> WatchReadingPosition {
        let reading = WatchReadingPosition()
        reading.observe(.init(height: 54498, offset: 40000, viewport: 257))
        reading.record("above", CGRect(x: 0, y: 39000, width: 180, height: 893))
        reading.record("a", CGRect(x: 0, y: 39900, width: 180, height: 300))
        reading.record("b", CGRect(x: 0, y: 40207, width: 180, height: 500))
        return reading
    }

    @Test func aNewScrollViewComesBackToTheRowBeingRead() {
        let reading = farFromTheEnd()
        #expect(reading.renewed(epoch: 1, hold: true))
        #expect(reading.renewing)
        // The old scroll view's rows leave late, and may still report: neither says anything about the new one.
        reading.remove("a")
        #expect(reading.record("a", CGRect(x: 0, y: 39900, width: 180, height: 300)) == nil)
        #expect(reading.renewing)
        // The new one starts at its end, shorter: its long messages are not laid out in full yet.
        #expect(reading.observe(.init(height: 49347, offset: 49090, viewport: 257)) == nil)
        let first = reading.record("a", CGRect(x: 0, y: 36000, width: 180, height: 300), epoch: 1)
        #expect(first?.offset == 36100)
        // The rows above take their final heights: the same row, the same place in it.
        reading.observe(.init(height: 52000, offset: 36100, viewport: 257))
        let second = reading.record("a", CGRect(x: 0, y: 39900, width: 180, height: 300), epoch: 1)
        #expect(second?.offset == 40000)
        #expect(reading.observe(.init(height: 54498, offset: 40000, viewport: 257)) == nil)
        // In place: nothing more to write, and the hold stays for late layouts.
        #expect(reading.record("a", CGRect(x: 0, y: 39900, width: 180, height: 300), epoch: 1) == nil)
        #expect(reading.renewing)
    }

    @Test func aWriteCutShortByShortContentIsMadeAgainAsTheContentGrows() throws {
        let reading = WatchReadingPosition()
        reading.observe(.init(height: 1400, offset: 900, viewport: 257))
        reading.record("a", CGRect(x: 0, y: 850, width: 180, height: 400))
        #expect(reading.renewed(epoch: 4, hold: true))
        reading.observe(.init(height: 1000, offset: 743, viewport: 257))
        let request = try #require(reading.record("a", CGRect(x: 0, y: 850, width: 180, height: 100), epoch: 4))
        #expect(request.offset == 900)
        // Only 743 can be reached: the write lands short, and the row does not move when the rows below it grow.
        #expect(reading.observe(.init(height: 1000, offset: 743, viewport: 257)) == nil)
        #expect(reading.observe(.init(height: 1400, offset: 743, viewport: 257)) == request)
        #expect(reading.observe(.init(height: 1400, offset: 900, viewport: 257)) == nil)
    }

    @Test func nothingIsHeldAtTheEndOrWithoutARowOnScreen() {
        let atEnd = farFromTheEnd()
        #expect(!atEnd.renewed(epoch: 1, hold: false))
        #expect(!atEnd.renewing)
        // The old scroll view's frames are gone with it: nothing to capture until the new one reports.
        atEnd.capture()
        #expect(atEnd.record("a", CGRect(x: 0, y: 500, width: 180, height: 300), epoch: 1) == nil)
        let empty = WatchReadingPosition()
        #expect(!empty.renewed(epoch: 1, hold: true))
        let short = WatchReadingPosition()
        short.observe(.init(height: 120, offset: 0, viewport: 257, fits: true))
        short.record("a", CGRect(x: 0, y: 0, width: 180, height: 100))
        #expect(!short.renewed(epoch: 1, hold: true))
    }

    @Test func theHeldRowLeavingOrAPanEndsTheHold() {
        let gone = farFromTheEnd()
        gone.renewed(epoch: 1, hold: true)
        gone.record("a", CGRect(x: 0, y: 36000, width: 180, height: 300), epoch: 1)
        gone.remove("a", epoch: 1)
        #expect(!gone.renewing && gone.pending == nil)

        let tracker = ScrollTracker()
        tracker.reading.observe(.init(height: 54498, offset: 40000, viewport: 257))
        tracker.reading.record("a", CGRect(x: 0, y: 39900, width: 180, height: 300))
        tracker.reading.renewed(epoch: 1, hold: true)
        #expect(tracker.reading.renewing)
        tracker.phaseChanged(.interacting)
        #expect(!tracker.reading.renewing)
        #expect(tracker.reading.record("a", CGRect(x: 0, y: 36000, width: 180, height: 300), epoch: 1) == nil)
    }

    @Test func anOrdinaryRestorationWorksInTheNewScrollView() {
        let reading = farFromTheEnd()
        reading.renewed(epoch: 2, hold: false)
        reading.observe(.init(height: 54498, offset: 40000, viewport: 257))
        reading.record("a", CGRect(x: 0, y: 39900, width: 180, height: 300), epoch: 2)
        reading.capture()
        // An older page comes in above.
        reading.observe(.init(height: 60498, offset: 40000, viewport: 257))
        #expect(reading.record("a", CGRect(x: 0, y: 45900, width: 180, height: 300), epoch: 2)?.offset == 46000)
        #expect(reading.observe(.init(height: 60498, offset: 46000, viewport: 257)) == nil)
        #expect(reading.pending == nil)
    }

    @Test func geometryCanRestartTheSettleWithoutAnyPhase() async {
        let gate = WatchScrollGate()
        gate.moved()
        let task = Task {
            await gate.afterScrolling()
            return ContinuousClock.now
        }
        try? await Task.sleep(for: .milliseconds(100))
        let lastMotion = ContinuousClock.now
        gate.moved()
        let published = await task.value
        #expect(published - lastMotion >= .milliseconds(570))
    }

    @Test func olderMarkdownHasItsFinalBlocksOnFirstDisplay() async {
        let cache = WatchRichCache()
        let row = WatchMessage(id: "old", isUser: false, text: String(repeating: "**Long** answer.\n\n", count: 160))
        #expect(cache.document(id: row.id, text: row.text) == nil)
        await cache.prepareOlder([row])
        let first = cache.document(id: row.id, text: row.text)
        #expect(first != nil)
        await cache.prepareOlder([row])
        #expect(cache.parses == 1)
    }
}
