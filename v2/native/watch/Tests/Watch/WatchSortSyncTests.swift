// [watch] v5: the handoff tells the watch the iPhone's Sort By for each gateway and each bot's pin and last activity;
// the iPhone's own recency sort is the shared rule. Made-up gateways and bots only.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Watch handoff carries the sort")
struct WatchSortSyncTests {
    private func bot(_ id: String, pinned: Bool = false, last: Double? = nil) -> Bot {
        Bot(id: id, name: id.capitalized, role: nil, preview: nil, lastActive: last.map { Date(timeIntervalSince1970: $0) },
            isWorking: false, unread: false, pinned: pinned, pinOrder: nil, sectionName: nil, hidden: false,
            canonicalSessionId: nil, head: nil)
    }

    private let one = StoredAccount(url: "https://one.example.com", username: "me", cookies: [], label: "One")
    private let two = StoredAccount(url: "https://two.example.com", username: "me", cookies: [], label: "Two")

    @Test func eachGatewaySaysItsSortAndEachBotItsPinAndTime() throws {
        let saved = SavedAccounts(current: one.key, accounts: [one, two])
        let live = WatchSyncRoster(account: one.key, bots: [bot("pin", pinned: true, last: 10), bot("ivy", last: 90.4)], manual: false)
        let parked = [two.key: WatchParkedRoster.rows(bots: [bot("zed", last: 1), bot("juno", last: 7)])]
        let handoff = WatchSync.handoff(saved: saved, roster: live, parked: parked, parkedManual: [two.key])
        let first = try #require(handoff.accounts.first { $0.id == one.key }), second = try #require(handoff.accounts.first { $0.id == two.key })
        #expect(first.sortMode == .recent && second.sortMode == .manual)
        #expect(first.bots.map(\.pinned) == [true, false])
        #expect(first.bots.map(\.lastActive) == [10, 90])
        #expect(second.bots.map(\.profile) == ["zed", "juno"])                 // the saved order, as the phone shows it
    }

    @Test func aGatewayWithNoRosterSaysNoSortAndManualIsTheSavedRowOrder() throws {
        let handoff = WatchSync.handoff(saved: SavedAccounts(current: one.key, accounts: [one, two]), roster: nil)
        #expect(handoff.accounts.allSatisfy { $0.sort == nil })
        #expect(WatchParkedRoster.isManual(nil) == false)
        var state = BotDeviceState()
        #expect(WatchParkedRoster.isManual(state) == false)
        state.rowOrder = ["ivy"]
        #expect(WatchParkedRoster.isManual(state))
    }

    @Test func theIPhonesRecencySortIsPinnedThenNewestWithTiesInPlace() {
        let sorted = BotList.sorted([bot("a", last: 5), bot("b", pinned: true, last: 1), bot("c", last: 9), bot("d", last: 5), bot("e")])
        #expect(sorted.map(\.id) == ["b", "c", "a", "d", "e"])
    }
}
