import Foundation
import Testing
@testable import HermesWatch

// All Gateways Together on the watch (#1149 v4): the switch and where its default comes from, the combined carousel's
// order and labels, which gateway a tapped bot opens on, and the gateway list's "All Gateways" row. Made-up gateways
// and bots only (example.com, tail1234).

private func gateway(_ id: String, _ label: String, bots: [String], unread: Set<String> = [], ssh: Bool = false,
                     known: Bool? = true, session: Bool = true) -> WatchAccount {
    WatchAccount(id: id, label: label, url: "https://\(id).example.com", bearer: session ? "access-\(id)" : nil, overSSH: ssh,
                 bots: bots.map { WatchRosterBot(profile: $0, name: $0.capitalized, session: "s-\(id)-\($0)", unread: unread.contains($0)) },
                 rosterKnown: known)
}

private func handoff(current: String? = "a", all: Bool? = nil, order: [String]? = nil, _ accounts: WatchAccount...) -> WatchHandoff {
    WatchHandoff(current: current, accounts: accounts, allGateways: all, gatewayOrder: order)
}

private let two = handoff(gateway("a", "Demo", bots: ["otto", "ivy"], unread: ["ivy"]),
                          gateway("b", "Studio", bots: ["juno", "otto"]),
                          gateway("c", "Lab", bots: [], ssh: true, known: false))

@Suite("Watch All Gateways switch") struct WatchAllGatewaysChoiceTests {
    @Test func offUntilTheIPhoneOrTheWatchSaysOtherwise() {
        var choice = WatchAllGatewaysChoice()
        #expect(!choice.effective)
        choice.phoneSent(nil)                                   // an iPhone build that doesn't send it
        #expect(!choice.effective)
        choice.phoneSent(false)
        #expect(!choice.effective)
        choice.phoneSent(true)                                  // switched on on the iPhone
        #expect(choice.effective)
    }

    @Test func theNewestChangeWins() {
        var choice = WatchAllGatewaysChoice()
        choice.phoneSent(true)
        choice.choose(false)                                    // the watch's pick
        choice.phoneSent(true)                                  // the same value sent again with every handoff is no change
        #expect(!choice.effective)
        choice.phoneSent(false)
        choice.phoneSent(true)                                  // a real change on the iPhone takes over again
        #expect(choice.effective)
        #expect(choice.origin.hasPrefix("From your iPhone"))
    }

    @Test func aPickBeforeTheFirstHandoffSurvivesIt() {
        var choice = WatchAllGatewaysChoice()
        choice.choose(true)
        choice.phoneSent(false)
        #expect(choice.effective)
        #expect(choice.origin.hasPrefix("Set on this watch"))
    }

    @Test func itIsKeptInTheDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "WatchAllGatewaysTests-\(UUID().uuidString)"))
        var choice = WatchAllGatewaysChoice()
        choice.choose(true)
        choice.save(defaults)
        #expect(WatchAllGatewaysChoice.load(defaults).effective)
    }

    @Test func theHandoffCarriesTheIPhonesSwitchAndOrderAndOldOnesStillDecode() throws {
        let sent = handoff(all: true, order: ["b", "a"], gateway("a", "Demo", bots: []), gateway("b", "Studio", bots: []))
        let back = try #require(WatchHandoff.decode(sent.encoded()))
        #expect(back.allGateways == true)
        #expect(back.gatewayOrder == ["b", "a"])
        let old = #"{"accounts":[],"version":1}"#
        let decoded = try #require(WatchHandoff.decode(Data(old.utf8)))
        #expect(decoded.allGateways == nil && decoded.gatewayOrder == nil)
    }
}

@Suite("Watch combined carousel") struct WatchCombinedCarouselTests {
    @Test func theIPhonesOrderOfGroupsIsKeptAndOthersFollow() {
        // No order sent: the saved order. SSH is never in it.
        #expect(WatchAllGateways.ordered(two).map(\.id) == ["a", "b"])
        var moved = two
        moved.gatewayOrder = ["b"]                               // the person moved Studio first; Demo wasn't named
        #expect(WatchAllGateways.ordered(moved).map(\.id) == ["b", "a"])
        moved.gatewayOrder = ["c", "b", "gone", "a"]             // SSH and unknown gateways are skipped
        #expect(WatchAllGateways.ordered(moved).map(\.id) == ["b", "a"])
    }

    @Test func everyBotIsThereOnceWithItsGatewayNameAndAUniqueId() {
        let bots = WatchAllGateways.bots(two)
        #expect(bots.map(\.name) == ["Otto", "Ivy", "Juno", "Otto"])
        #expect(bots.map(\.gatewayName) == ["Demo", "Demo", "Studio", "Studio"])
        #expect(Set(bots.map(\.id)).count == 4)                  // both gateways have an "otto"
        #expect(bots.map(\.conversation) == ["otto", "ivy", "juno", "otto"])
        #expect(bots.map(\.activity) == [4, 3, 2, 1])            // the list's order is the roster's
        #expect(bots.map(\.unread) == [0, 1, 0, 0])
    }

    @Test func movingTheGroupsMovesTheBots() {
        var moved = two
        moved.gatewayOrder = ["b", "a"]
        #expect(WatchAllGateways.bots(moved).map(\.gatewayName) == ["Studio", "Studio", "Demo", "Demo"])
    }

    @Test func aGatewayWithoutARosterAddsNothingAndOpenedBotsLoseTheirBadge() {
        let partial = handoff(gateway("a", "Demo", bots: ["otto"], unread: ["otto"]),
                              gateway("b", "Studio", bots: [], known: false))
        let bots = WatchAllGateways.bots(partial, read: [WatchAllGateways.id(gateway: "a", profile: "otto")])
        #expect(bots.map(\.name) == ["Otto"])
        #expect(bots.first?.unread == 0)
    }

    @Test func theLabelIsSpokenAfterTheName() {
        let bot = WatchAllGateways.bots(two)[1]
        #expect(bot.spokenLabel == "Ivy, Demo, 1 unread")
        var waiting = bot; waiting.pendingApprovals = 1
        #expect(waiting.spokenLabel == "Ivy, Demo, 1 waiting for you, 1 unread")
        waiting.pendingApprovals = 2
        #expect(waiting.spokenLabel == "Ivy, Demo, 2 waiting for you, 1 unread")
        waiting.pendingApprovals = 0; waiting.attention = true
        #expect(waiting.spokenLabel == "Ivy, Demo, Waiting for your answer, 1 unread")
        #expect(WatchBot(id: "x", name: "Xan", unread: 0, activity: 1).spokenLabel == "Xan")
    }

    @Test func theModeNeedsTwoGatewaysTheWatchCanUse() {
        #expect(WatchAllGateways.isAvailable(two))
        #expect(!WatchAllGateways.isAvailable(handoff(gateway("a", "Demo", bots: []), gateway("c", "Lab", bots: [], ssh: true))))
        #expect(!WatchAllGateways.isAvailable(nil))
    }

    @Test func aBotOnAnotherGatewayAsksForThatGatewayAndOneOnTheCurrentAsksForNone() {
        let bots = WatchAllGateways.bots(two)
        #expect(WatchAllGateways.gatewayToOpen(bots[3], current: "a") == "b")
        #expect(WatchAllGateways.gatewayToOpen(bots[0], current: "a") == nil)
        #expect(WatchAllGateways.gatewayToOpen(WatchBot(id: "otto", name: "Otto", unread: 0, activity: 1), current: "a") == nil)
    }

    @Test func theListOffersAllGatewaysFirstAndTicksOnlyIt() {
        let on = WatchGateways.rows(two, selected: "a", allActive: true)
        #expect(on.map(\.name) == ["All Gateways", "Demo", "Studio", "Lab"])
        #expect(on.map(\.selected) == [true, false, false, false])
        let off = WatchGateways.rows(two, selected: "a", allActive: false)
        #expect(off.map(\.selected) == [false, true, false, false])
        #expect(WatchGateways.rows(two, selected: "a").map(\.name) == ["Demo", "Studio", "Lab"])
    }

    @Test func aSendRefusedForAnotherGatewayNamesItReadably() {
        #expect(WatchRelayMessage.notSent(toGateway: "Studio") == "Not sent. Switch to Studio on your iPhone first.")
        #expect(WatchRelayMessage.notSent(toGateway: "") == WatchRelayMessage.otherGateway)
    }
}

@Suite("Watch store in All Gateways Together") @MainActor struct WatchStoreAllGatewaysTests {
    private func store(_ handoff: WatchHandoff? = two) -> WatchStore {
        let defaults = UserDefaults(suiteName: "WatchAllGatewaysTests-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
            DemoWatchConversationSource(gateway: account.label, bots: account.bots.map {
                WatchBot(id: $0.profile, name: $0.name, unread: 0, activity: 1)
            })
        })
        if let handoff { store.take(handoff) }
        return store
    }

    @Test func offByDefaultTheListIsTheGatewayBeingRead() {
        let store = store()
        #expect(!store.isAllGateways)
        #expect(store.offersAllGateways)
        #expect(store.bots.map(\.id).sorted() == ["ivy", "otto"])
        #expect(store.environmentName == "Demo")
    }

    @Test func theIPhonesSwitchIsTheDefault() {
        var sent = two
        sent.allGateways = true
        let store = store(sent)
        #expect(store.isAllGateways)
        #expect(store.bots.map(\.name) == ["Otto", "Ivy", "Juno", "Otto"])
        #expect(store.environmentName == "All")
        #expect(store.appState == .bots)
    }

    @Test func theSwitchInSettingsTurnsItOnAndOffAndTheWatchKeepsIt() {
        let store = store()
        store.setAllGateways(true)
        #expect(store.isAllGateways)
        #expect(store.gatewayRows.map(\.selected) == [true, false, false, false])
        store.setAllGateways(false)
        #expect(!store.isAllGateways)
        #expect(store.bots.map(\.id).sorted() == ["ivy", "otto"])
    }

    @Test func oneGatewayHasNothingToCombine() {
        var sent = handoff(gateway("a", "Demo", bots: ["otto"]))
        sent.allGateways = true
        let store = store(sent)
        #expect(!store.isAllGateways && !store.offersAllGateways)
        store.setAllGateways(true)
        #expect(!store.isAllGateways)
        #expect(store.gatewayRows.first?.name == "Demo")        // no "All Gateways" row
    }

    @Test func openingABotOnAnotherGatewayReadsThatGatewayAndKeepsTheMode() throws {
        let store = store()
        store.setAllGateways(true)
        #expect(store.selectedGateway?.id == "a")
        let studioOtto = try #require(store.bots.last)
        #expect(studioOtto.gatewayName == "Studio")
        store.focus(studioOtto)
        #expect(store.selectedGateway?.id == "b")               // the live source now reads Studio
        #expect(store.isAllGateways)
        #expect(store.bots.count == 4)
        #expect(store.bot("otto")?.name == "Otto")              // the chat's bot, by its profile, on Studio
        store.open("otto")
        #expect(store.messages(in: "otto").first?.text.contains("Studio") == true)
        // A bot on the gateway already read changes nothing.
        let juno = try #require(store.bots.first { $0.profile == "juno" })
        store.focus(juno)
        #expect(store.selectedGateway?.id == "b")
    }

    @Test func openedBotsLoseTheirBadgeInTheCombinedList() throws {
        let store = store()
        store.setAllGateways(true)
        #expect(store.bots[1].unread == 1)
        store.markRead("ivy")                                    // opened on Demo, the gateway being read
        #expect(store.bots[1].unread == 0)
    }

    @Test func pickingAGatewayInTheListLeavesTheMode() {
        let store = store()
        store.setAllGateways(true)
        store.pickGatewayRow("b")
        #expect(!store.isAllGateways)
        #expect(store.environmentName == "Studio")
        #expect(store.bots.map(\.id) == ["juno", "otto"])
        store.pickGatewayRow(WatchAllGateways.rowID)
        #expect(store.isAllGateways)
        // Picking the gateway already read still ends the mode.
        store.pickGatewayRow("b")
        #expect(!store.isAllGateways)
        #expect(store.selectedGateway?.id == "b")
    }

    @Test func aGatewayTheWatchCantReadDoesntBlankTheCombinedList() {
        let broken = handoff(current: "a", all: true,
                             gateway("a", "Demo", bots: ["otto"], session: false),   // signed out on the iPhone
                             gateway("b", "Studio", bots: ["juno"]))
        let store = store(broken)
        #expect(store.isAllGateways)
        #expect(store.appState == .bots)
        #expect(store.bots.map(\.name) == ["Otto", "Juno"])
        // Without the mode the same handoff would say "sign in again" for Demo.
        store.setAllGateways(false)
        #expect(store.appState == .signInExpired)
    }

    @Test func theWatchFollowsTheIPhonesSwitchWhenItChanges() {
        let store = store()
        store.setAllGateways(true)
        var sent = two
        sent.allGateways = false                                 // first word from the iPhone: doesn't undo the watch's pick
        store.take(sent)
        #expect(store.isAllGateways)
        sent.allGateways = true                                  // a change on the iPhone: takes over
        store.take(sent)
        #expect(store.isAllGateways)
        sent.allGateways = false
        store.take(sent)
        #expect(!store.isAllGateways)
    }
}
