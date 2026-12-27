import Foundation
import SwiftUI
import Testing
@testable import HermesWatch

@Suite("Watch bots list to chat transition") struct WatchChatEntryTests {
    @Test func botsScrollOnlyLeavesWhileChatIsPlaced() {
        #expect(WatchChatEntry.list.mountsBots)
        #expect(WatchChatEntry.mounting.mountsBots)
        #expect(!WatchChatEntry.entering.mountsBots)
        #expect(!WatchChatEntry.open.mountsBots)
        #expect(WatchChatEntry.open.closing().mountsBots)
        #expect(WatchChatEntry.entering.closing().mountsBots)
    }

    @MainActor @Test func backRestoresTheOpenedRowBeforeTheFirstGeometryReport() throws {
        var carousel = WatchCarousel()
        let tracker = CarouselTracker()
        let bots = ["one", "two", "three"]
        var input = WatchCarouselInput.State()
        carousel.settle(on: bots[2])
        input.update(restingID: carousel.centered)
        let target = carousel.open()
        let opened = try #require(target)
        input.update(restingID: nil)
        #expect(input.botID == opened && input.away)
        let position = carousel.returning(to: opened, among: bots, tracker: tracker, pitch: 120)
        input.update(restingID: carousel.centered)
        #expect(position.viewID(type: String.self) == opened)
        #expect(tracker.centeredID() == opened && tracker.scrolled == 240)
        let seededOffset = Double(carousel.initialAnchor(in: bots).y) * Double(bots.count) * tracker.pitch
        #expect(abs(seededOffset - tracker.scrolled) < 0.5)
        #expect(carousel.canTap(opened) && !input.away && input.botID == opened)
        _ = carousel.returning(to: opened, among: ["two", "three", "one"], tracker: tracker, pitch: 120)
        #expect(tracker.centeredID() == opened && tracker.scrolled == 120)
        _ = carousel.returning(to: opened, among: ["two"], tracker: tracker, pitch: 120)
        #expect(carousel.canTap("two") && tracker.centeredID() == "two")
    }

    @Test func tapMountsThenPlacesThenSettles() {
        var entry = WatchChatEntry.list
        #expect(!entry.showsChat && !entry.isFlying && !entry.isPlaced)
        entry = entry.opening()
        #expect(entry == .mounting)
        #expect(entry.showsChat && entry.isFlying && !entry.isPlaced)
        entry = entry.placed()
        #expect(entry == .entering)
        #expect(entry.isFlying && entry.isPlaced)
        entry = entry.settled()
        #expect(entry == .open)
        #expect(entry.showsChat && !entry.isFlying && entry.isPlaced)
    }

    @Test func backPlaysInReverseAndEndsOnTheList() {
        var entry = WatchChatEntry.open.closing()
        #expect(entry == .leaving)
        #expect(entry.isFlying && !entry.isPlaced)
        entry = entry.settled()
        #expect(entry == .list)
    }

    @Test func backWhileStillComingInTurnsAround() {
        #expect(WatchChatEntry.entering.closing() == .leaving)
    }

    @Test func eventsThatDoNotApplyChangeNothing() {
        #expect(WatchChatEntry.open.opening() == .open)
        #expect(WatchChatEntry.entering.opening() == .entering)
        #expect(WatchChatEntry.list.closing() == .list)
        #expect(WatchChatEntry.mounting.closing() == .mounting)
        #expect(WatchChatEntry.list.placed() == .list)
        #expect(WatchChatEntry.open.placed() == .open)
        #expect(WatchChatEntry.list.settled() == .list)
        #expect(WatchChatEntry.mounting.settled() == .mounting)
        #expect(WatchChatEntry.open.settled() == .open)
    }
}
