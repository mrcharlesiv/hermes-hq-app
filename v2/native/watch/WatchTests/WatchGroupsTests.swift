import Foundation
import Testing
@testable import HermesWatch

// #1149 v8: Group By on the watch's bots list: sections built from the iPhone's filing, empty ones left out, None as one
// list, the watch's own choice over the iPhone's, an older iPhone as None. Made-up bots only.

private func bot(_ id: String, section: String? = nil, pinned: Bool = false, gateway: String? = nil, gatewayName: String? = nil) -> WatchBot {
    WatchBot(id: id, name: id.capitalized, unread: 0, activity: 0, gateway: gateway, gatewayName: gatewayName, pinned: pinned, section: section)
}

@Suite("Watch bot groups") struct WatchBotGroupsTests {
    private let roster = [bot("otto", section: "Work"), bot("ivy", section: "Home"), bot("wren", section: "Work"), bot("juno"), bot("herald", section: "Home")]

    @Test func sectionsFollowTheFirstBotsOrderThenUnassignedAndKeepTheSortInside() {
        let blocks = WatchBotGroups.blocks(roster, groupBy: .sections)
        #expect(blocks.map(\.title) == ["Work", "Home", "Unassigned"])
        #expect(blocks.map { $0.bots.map(\.id) } == [["otto", "wren"], ["ivy", "herald"], ["juno"]])
    }

    @Test func noneIsOneListWithNoHeaderInTheSentOrder() {
        let blocks = WatchBotGroups.blocks(roster, groupBy: .none)
        #expect(blocks.count == 1 && blocks[0].title == nil && blocks[0].bots.map(\.id) == roster.map(\.id))
    }

    @Test func anEmptySectionHasNoBlockAndUnassignedIsOnlyThereWhenNotEmpty() {
        let blocks = WatchBotGroups.blocks([bot("otto", section: "Work"), bot("ivy", section: "Work")], groupBy: .sections)
        #expect(blocks.map(\.title) == ["Work"])
        #expect(WatchBotGroups.blocks([], groupBy: .sections).isEmpty)
    }

    @Test func nothingToNameIsOneListWithoutAHeader() {
        // An older iPhone (no sections), or an iPhone with none made: Sections looks like None.
        let plain = [bot("otto"), bot("ivy")]
        let blocks = WatchBotGroups.blocks(plain, groupBy: .sections)
        #expect(blocks.count == 1 && blocks[0].title == nil && blocks[0].bots.count == 2)
    }

    @Test func pinnedBotsAreTheFirstBlockUnderSections() {
        let blocks = WatchBotGroups.blocks([bot("wren", pinned: true), bot("otto", section: "Work"), bot("juno")], groupBy: .sections)
        #expect(blocks.map(\.title) == ["Pinned", "Work", "Unassigned"])
        #expect(WatchBotGroups.blocks([bot("wren", pinned: true), bot("juno")], groupBy: .sections).map(\.title) == ["Pinned", "Unassigned"])
    }

    @Test func allGatewaysKeepsEachGatewaysSectionsApartAndNamesTheGateway() {
        let bots = [bot("a|otto", section: "Work", gateway: "a", gatewayName: "Studio"), bot("a|ivy", gateway: "a", gatewayName: "Studio"),
                    bot("b|wren", section: "Work", gateway: "b", gatewayName: "Lab")]
        let blocks = WatchBotGroups.blocks(bots, groupBy: .sections)
        #expect(blocks.map(\.title) == ["Work · Studio", "Work · Lab", "Unassigned · Studio"])
        #expect(WatchBotGroups.blocks(bots, groupBy: .none).count == 1)
    }
}

@Suite("Watch Group By setting") @MainActor struct WatchGroupBySettingTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "WatchGroupBy-\(UUID().uuidString)")! }
    private func makeStore(_ defaults: UserDefaults) -> WatchStore {
        WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
            LiveWatchConversationSource(account: account, relay: PhoneRelay(), fetch: { _ in throw URLError(.notConnectedToInternet) })
        })
    }
    private func handoff(groupBy: String?) -> WatchHandoff {
        WatchHandoff(current: "a", accounts: [WatchAccount(id: "a", label: "Demo", url: "https://a.example.com", bearer: "x",
                                                           bots: [WatchRosterBot(profile: "otto", name: "Otto", section: "Work")], rosterKnown: true)],
                     groupBy: groupBy)
    }

    @Test func untilThePersonChoosesTheWatchFollowsTheIPhone() {
        let store = makeStore(defaults())
        store.take(handoff(groupBy: "sections"))
        #expect(store.groupBy == .sections && store.local.groupBy == nil)
        store.take(handoff(groupBy: "none"))
        #expect(store.groupBy == .none)                                  // the iPhone's change comes through
    }

    @Test func aChoiceOnTheWatchOverridesTheIPhoneAndIsKept() {
        let defaults = defaults()
        let store = makeStore(defaults)
        store.take(handoff(groupBy: "sections"))
        store.setGroupBy(.none)
        store.take(handoff(groupBy: "sections"))
        #expect(store.groupBy == .none)
        #expect(makeStore(defaults).local.groupBy == WatchGroupBy.none)   // after a relaunch
    }

    @Test func anOlderIPhoneMeansNoneAndAnOlderSaveFollowsTheIPhone() throws {
        let store = makeStore(defaults())
        store.take(handoff(groupBy: nil))
        #expect(store.groupBy == .none)
        let old = defaults()
        old.set(Data(#"{"approvals":true,"botsView":"list"}"#.utf8), forKey: WatchLocalSettings.defaultsKey)
        #expect(WatchLocalSettings.load(old).groupBy == nil)
        old.set(Data(#"{"groupBy":"columns"}"#.utf8), forKey: WatchLocalSettings.defaultsKey)
        #expect(WatchLocalSettings.load(old).groupBy == nil)             // a value a later build wrote: the iPhone's again
        #expect(WatchGroupBy.allCases.map(\.title) == ["Sections", "None"] && WatchGroupBy.settingTitle == "Group By")
    }

    @Test func theSectionAndGroupByCrossTheWireAndAnOldHandoffHasNeither() throws {
        let back = try #require(WatchHandoff.decode(try handoff(groupBy: "sections").encoded()))
        #expect(back.groupBy == "sections" && back.accounts[0].bots[0].section == "Work")
        let old = Data(#"{"version":1,"accounts":[{"id":"a","label":"Demo","url":"https://a.example.com","cookies":[],"overSSH":false,"bots":[{"profile":"ivy","name":"Ivy","unread":false}]}]}"#.utf8)
        let decoded = try #require(WatchHandoff.decode(old))
        #expect(decoded.groupBy == nil && decoded.accounts[0].bots[0].section == nil)
    }

    @Test func theLiveSourceHandsTheSectionToTheBot() {
        let store = makeStore(defaults())
        store.take(handoff(groupBy: "sections"))
        #expect(store.bots.map(\.section) == ["Work"])
    }
}
