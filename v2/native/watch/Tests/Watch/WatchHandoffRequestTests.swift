// [watch] v8: the watch asks for a handoff (`watchWantsHandoff`) and the iPhone answers with one built from its state at
// that moment; a change of a pin, a section, the order or Group By makes a different handoff, so it is sent. Made-up data.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("iPhone answers the watch's handoff request")
struct WatchHandoffRequestTests {
    private func bot(_ id: String, section: String? = nil, pinned: Bool = false) -> Bot {
        Bot(id: id, name: id.capitalized, role: nil, preview: nil, lastActive: nil,
            isWorking: false, unread: false, pinned: pinned, pinOrder: nil, sectionName: section, hidden: false,
            canonicalSessionId: nil, head: nil)
    }

    private let one = StoredAccount(url: "https://one.example.com", username: "me", cookies: [], label: "One")
    private var saved: SavedAccounts { SavedAccounts(current: one.key, accounts: [one]) }

    private func data(_ bots: [Bot], manual: Bool = false, groupBy: String? = "sections") throws -> Data {
        try WatchSync.handoff(saved: saved, roster: WatchSyncRoster(account: one.key, bots: bots, manual: manual), groupBy: groupBy).encoded()
    }

    @Test func aRequestIsRecognisedAndAnyOtherMessageIsNot() {
        #expect(WatchHandoffRequest.isRequest(["watchWantsHandoff": true]))
        #expect(!WatchHandoffRequest.isRequest(["watchWantsHandoff": false]) && !WatchHandoffRequest.isRequest([:]))
        #expect(WatchRelayMessage(["watchWantsHandoff": true]) == nil)             // not a relay message either
    }

    @Test func theAnswerCarriesTheHandoffEvenWhenNothingChanged() throws {
        let first = try data([bot("otto", section: "Work")])
        let again = try data([bot("otto", section: "Work")])
        #expect(first == again)                                                      // an identical context would not be delivered...
        let reply = WatchHandoffRequest.reply(again)                                 // ...a reply always is
        let carried = try #require(WatchHandoffRequest.handoff(in: reply))
        let handoff = try #require(WatchHandoff.decode(carried))
        #expect(handoff.groupBy == "sections" && handoff.accounts.first?.bots.first?.section == "Work")
    }

    @Test func aChangedPinSectionOrderOrGroupByIsADifferentHandoff() throws {
        let base = try data([bot("otto", section: "Work"), bot("ivy")])
        #expect(base != (try data([bot("otto", section: "Work"), bot("ivy", pinned: true)])))     // a pin
        #expect(base != (try data([bot("otto", section: "Home"), bot("ivy")])))                    // a section
        #expect(base != (try data([bot("ivy"), bot("otto", section: "Work")])))                    // the order
        #expect(base != (try data([bot("otto", section: "Work"), bot("ivy")], manual: true)))      // Sort By
        #expect(base != (try data([bot("otto", section: "Work"), bot("ivy")], groupBy: "none")))   // Group By
    }

    @Test func aChangedPinOrSectionIsNewsToTheRosterGuard() {
        let rows = WatchSyncRoster(account: one.key, bots: [bot("otto", section: "Work"), bot("ivy")]).rows
        #expect(rows != WatchSyncRoster(account: one.key, bots: [bot("otto", section: "Work"), bot("ivy", pinned: true)]).rows)
        #expect(rows != WatchSyncRoster(account: one.key, bots: [bot("otto"), bot("ivy")]).rows)
        #expect(rows != WatchSyncRoster(account: one.key, bots: [bot("ivy"), bot("otto", section: "Work")]).rows)
    }

    @Test func groupByIsItsOwnDefaultsKeyTheSyncWatches() {
        #expect(BotGroupBy.key == "hq.bots.groupBy")
        #expect(BotGroupBy.sections.rawValue == "sections" && BotGroupBy.none.rawValue == "none")   // the words the watch reads
    }
}
