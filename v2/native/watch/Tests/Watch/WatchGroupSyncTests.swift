// [watch] v8: the handoff carries the iPhone's Group By and each bot's section; a change of either is news to the watch,
// and the sections survive the handoff's budget cut (the preview lines go first). Made-up gateways and bots only.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Watch handoff carries Group By and sections")
struct WatchGroupSyncTests {
    private func bot(_ id: String, section: String? = nil, pinned: Bool = false, hidden: Bool = false, preview: String? = nil) -> Bot {
        Bot(id: id, name: id.capitalized, role: nil, preview: preview, lastActive: nil,
            isWorking: false, unread: false, pinned: pinned, pinOrder: nil, sectionName: section, hidden: hidden,
            canonicalSessionId: nil, head: nil)
    }

    private let one = StoredAccount(url: "https://one.example.com", username: "me", cookies: [], label: "One")

    @Test func eachBotCarriesItsSectionAndAPinnedOrUnfiledBotHasNone() {
        let rows = WatchSyncRoster(account: one.key, bots: [
            bot("otto", section: "Work"), bot("ivy", section: "Home"), bot("wren", section: "Work", pinned: true),
            bot("juno"), bot("herald", section: "Work", hidden: true)]).rows
        #expect(rows.map(\.profile) == ["otto", "ivy", "wren", "juno"])
        #expect(rows.map(\.section) == ["Work", "Home", nil, nil])
    }

    @Test func theHandoffSaysTheGroupByAndAnOlderCallSaysNone() {
        let saved = SavedAccounts(current: one.key, accounts: [one])
        let roster = WatchSyncRoster(account: one.key, bots: [bot("otto", section: "Work")])
        #expect(WatchSync.handoff(saved: saved, roster: roster, groupBy: BotGroupBy.sections.rawValue).groupBy == "sections")
        #expect(WatchSync.handoff(saved: saved, roster: roster, groupBy: BotGroupBy.none.rawValue).groupBy == "none")
        #expect(WatchSync.handoff(saved: saved, roster: roster).groupBy == nil)
        #expect(WatchSync.handoff(saved: nil, roster: nil, groupBy: "sections").groupBy == "sections")
    }

    @Test func movingABotToAnotherSectionOrRenamingOneIsNewsButTheSameFilingIsNot() {
        let a = WatchSyncRoster(account: one.key, bots: [bot("otto", section: "Work")]).rows
        #expect(a != WatchSyncRoster(account: one.key, bots: [bot("otto", section: "Home")]).rows)
        #expect(a != WatchSyncRoster(account: one.key, bots: [bot("otto")]).rows)
        #expect(a == WatchSyncRoster(account: one.key, bots: [bot("otto", section: "  Work ")]).rows)
    }

    @Test func theSectionsStayWhenThePreviewsAreCut() throws {
        let saved = SavedAccounts(current: one.key, accounts: [one])
        let bots = (0..<30).map { bot("bot\($0)", section: "Section \($0 % 4)", preview: String(repeating: "word ", count: 20)) }
        let full = WatchSync.handoff(saved: saved, roster: WatchSyncRoster(account: one.key, bots: bots), groupBy: "sections")
        let fitted = WatchSync.fit(full, budget: try full.encoded().count - 1)
        #expect(fitted.accounts[0].bots.allSatisfy { $0.preview == nil })
        #expect(fitted.accounts[0].bots.map(\.section) == full.accounts[0].bots.map(\.section) && fitted.groupBy == "sections")
        #expect(full.accounts[0].bots.allSatisfy { $0.section != nil })
    }
}
