import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch bots list to chat transition") struct WatchChatEntryTests {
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
