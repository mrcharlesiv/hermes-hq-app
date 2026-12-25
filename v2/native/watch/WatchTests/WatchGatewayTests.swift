import Foundation
import Testing
@testable import HermesWatch

// The watch's gateway list (#1149): rosters for several gateways in one handoff, who wins between the watch's pick and
// the iPhone's current gateway, and what a switch leaves behind. Made-up gateways and bots only (example.com, tail1234).

private func gateway(_ id: String, _ label: String, url: String = "https://hermes.example.com", bots: [String] = ["otto"],
                     known: Bool? = true, ssh: Bool = false, session: Bool = true) -> WatchAccount {
    WatchAccount(id: id, label: label, url: url, bearer: session ? "access-\(id)" : nil, overSSH: ssh,
                 bots: bots.map { WatchRosterBot(profile: $0, name: $0.capitalized, session: "20260101_090000_\($0)") },
                 rosterKnown: known)
}

private func handoff(current: String? = "a", _ accounts: WatchAccount...) -> WatchHandoff {
    WatchHandoff(current: current, accounts: accounts)
}

private let three = handoff(gateway("a", "Demo", bots: ["otto", "ivy"]),
                            gateway("b", "Studio", url: "https://studio.tail1234.ts.net", bots: ["juno"]),
                            gateway("c", "Lab", url: "http://127.0.0.1:19119", bots: [], known: false, ssh: true))

@Suite("Watch handoff with several rosters") struct WatchGatewayHandoffTests {
    @Test func everyGatewayCarriesItsOwnBotsAndTheyReadBack() throws {
        let data = try three.encoded()
        let back = try #require(WatchHandoff.decode(data))
        #expect(back == three)
        #expect(back.accounts.map { $0.bots.map(\.profile) } == [["otto", "ivy"], ["juno"], []])
        #expect(back.accounts.map(\.rosterKnown) == [true, true, false])
    }

    @Test func aHandoffFromBeforeTheGatewayListStillDecodes() throws {
        // No `rosterKnown` anywhere: only the current gateway's bots are there.
        let old = #"{"accounts":[{"bots":[{"name":"Otto","profile":"otto","unread":false}],"cookies":[],"id":"a","label":"Demo","overSSH":false,"url":"https://hermes.example.com"},{"bots":[],"cookies":[],"id":"b","label":"Studio","overSSH":false,"url":"https://studio.example.com"}],"current":"a","version":1}"#
        let back = try #require(WatchHandoff.decode(Data(old.utf8)))
        #expect(back.accounts.map(\.rosterKnown) == [nil, nil])
        #expect(back.accounts[0].knowsRoster(phoneCurrent: true))
        #expect(!back.accounts[1].knowsRoster(phoneCurrent: false))   // the iPhone never said: open it there
        // And a handoff the other way round: an older watch ignores the new field.
        struct Older: Decodable { var accounts: [Account]; struct Account: Decodable { var id: String; var bots: [WatchRosterBot] } }
        let older = try JSONDecoder().decode(Older.self, from: three.encoded())
        #expect(older.accounts.map(\.id) == ["a", "b", "c"])
    }

    @Test func aRelayedMessageNamesItsGatewayAndOldOnesStillRead() {
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", gateway: "b")
        #expect(WatchRelayMessage(message.dictionary) == message)
        #expect(WatchRelayMessage(["watchRelay": "send", "profile": "otto", "text": "Hi"])?.gateway == nil)
    }

    @Test func facesOfTwoGatewaysDontShareAFile() {
        #expect(WatchFaces.url(profile: "otto", gateway: "a") != WatchFaces.url(profile: "otto", gateway: "b"))
        #expect(WatchFaces.url(profile: "otto", gateway: nil) == WatchFaces.url(profile: "otto"))
        #expect(WatchFaces.url(profile: "otto", gateway: "a") == WatchFaces.url(profile: "otto", gateway: "a"))
    }
}

@Suite("Watch gateway choice") struct WatchGatewayChoiceTests {
    @Test func theWatchGoesWithTheIPhoneUntilItPicks() throws {
        var choice = WatchGatewayChoice()
        choice.phoneSent(current: "a")
        #expect(choice.selected(in: three)?.id == "a")
        choice.choose("b", in: three)
        #expect(choice.selected(in: three)?.id == "b")
        // The same handoff again (every renewed cookie sends one) is not a change on the iPhone.
        choice.phoneSent(current: "a")
        #expect(choice.selected(in: three)?.id == "b")
    }

    @Test func theLastRealChangeWins() {
        var choice = WatchGatewayChoice()
        choice.phoneSent(current: "a")
        choice.choose("b", in: three)
        // The iPhone switches to Lab: it takes over from the watch's pick.
        choice.phoneSent(current: "c")
        #expect(choice.selected(in: handoff(current: "c", gateway("a", "Demo"), gateway("b", "Studio"), gateway("c", "Lab")))?.id == "c")
        // Then the watch picks again, and the iPhone repeating itself changes nothing.
        let all = handoff(current: "c", gateway("a", "Demo"), gateway("b", "Studio"), gateway("c", "Lab"))
        choice.choose("a", in: all)
        choice.phoneSent(current: "c")
        #expect(choice.selected(in: all)?.id == "a")
    }

    @Test func aPickBeforeTheIPhoneEverNamedOneSurvivesItsFirstWord() {
        var choice = WatchGatewayChoice()
        choice.choose("b", in: three)
        choice.phoneSent(current: "a")
        #expect(choice.selected(in: three)?.id == "b")
        choice.phoneSent(current: "a")
        #expect(choice.selected(in: three)?.id == "b")            // the same word again
        choice.phoneSent(current: "c")
        #expect(choice.picked == nil)                              // a real change on the iPhone takes over
    }

    @Test func aGatewayTheIPhoneRemovedFallsBackToItsCurrentOne() {
        var choice = WatchGatewayChoice()
        choice.phoneSent(current: "a")
        choice.choose("b", in: three)
        let without = handoff(current: "a", gateway("a", "Demo"), gateway("c", "Lab"))
        #expect(choice.selected(in: without)?.id == "a")
    }

    @Test func pickingTheIPhonesOwnGatewayIsFollowingItAgain() {
        var choice = WatchGatewayChoice()
        choice.phoneSent(current: "a")
        choice.choose("b", in: three)
        choice.choose("a", in: three)
        #expect(choice.picked == nil)
    }

    @Test func theListMarksTheChosenOneAndGreysSSH() {
        let rows = WatchGateways.rows(three, selected: "b")
        #expect(rows.map(\.name) == ["Demo", "Studio", "Lab"])
        #expect(rows.map(\.selected) == [false, true, false])
        #expect(rows.map(\.enabled) == [true, true, false])
        #expect(rows.map(\.note) == [nil, "iPhone nearby", "Not available on Apple Watch"])
    }

    @Test func oneGatewayHasNoSwitcher() {
        #expect(!WatchGateways.showsSwitcher(nil))
        #expect(!WatchGateways.showsSwitcher(handoff(gateway("a", "Demo"))))
        #expect(WatchGateways.showsSwitcher(handoff(gateway("a", "Demo"), gateway("b", "Studio"))))
    }
}

@Suite("Watch store switches gateways") @MainActor struct WatchGatewaySwitchTests {
    private func store(_ defaults: UserDefaults? = nil) -> (WatchStore, UserDefaults) {
        let defaults = defaults ?? UserDefaults(suiteName: "WatchGatewayTests-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
            DemoWatchConversationSource(gateway: account.label, bots: account.bots.map {
                WatchBot(id: $0.profile, name: $0.name, unread: 0, activity: 1)
            })
        })
        return (store, defaults)
    }

    @Test func aPickShowsThatGatewaysBots() {
        let (store, _) = store()
        store.take(three)
        #expect(store.environmentName == "Demo")
        #expect(store.bots.map(\.id).sorted() == ["ivy", "otto"])
        #expect(store.showsGatewaySwitcher)
        store.selectGateway("b")
        #expect(store.appState == .bots)
        #expect(store.environmentName == "Studio")
        #expect(store.bots.map(\.id) == ["juno"])
        #expect(store.gatewayRows.map(\.selected) == [false, false, true, false])   // "All Gateways" is the first row
    }

    @Test func switchingLeavesNothingOfTheLastGateway() async {
        let (store, _) = store()
        store.take(three)
        store.open("otto")
        store.startReply(to: "Plan it", in: "otto")
        #expect(store.working.contains("otto"))
        store.selectGateway("b")
        #expect(store.working.isEmpty)                        // the reply stopped and its state went
        #expect(store.messages(in: "otto").isEmpty)           // the chat's memory went
        #expect(store.bot("otto") == nil)
        // A reply that was still being read does not come back after the switch.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.working.isEmpty)
    }

    @Test func anErrorBelongsToTheGatewayItCameFrom() {
        let (store, _) = store()
        store.take(three)
        store.failed(.unreachable)
        #expect(store.appState.isUnreachable)
        store.selectGateway("b")
        #expect(store.appState == .bots)                      // Studio hasn't failed
        store.failed(.signInExpired)
        #expect(store.appState == .signInExpired)
        store.selectGateway("a")
        #expect(store.appState == .bots)
    }

    @Test func aGatewayOverSSHCantBePicked() {
        let (store, _) = store()
        store.take(three)
        store.selectGateway("c")
        #expect(store.selectedGateway?.id == "a")
        #expect(store.appState == .bots)
        #expect(store.gatewayRows.last?.enabled == false)
    }

    @Test func aGatewayTheIPhoneNeverOpenedSaysSo() {
        let (store, _) = store()
        store.take(handoff(gateway("a", "Demo"), gateway("b", "Studio", bots: [], known: false)))
        store.selectGateway("b")
        #expect(store.appState == .rosterMissing)
        #expect(store.appState.notice?.message == "Open HQ on your iPhone once.")
        #expect(store.environmentName == "Studio")            // the notice still names its gateway
        store.selectGateway("a")
        #expect(store.appState == .bots)
    }

    @Test func aGatewayWithNoBotsIsEmptyNotMissing() {
        let (store, _) = store()
        store.take(handoff(gateway("a", "Demo"), gateway("b", "Studio", bots: [], known: true)))
        store.selectGateway("b")
        #expect(store.appState == .bots)
        #expect(store.bots.isEmpty)
    }

    @Test func theIPhonesCurrentGatewayAlwaysCountsAsKnownForAnOlderPhone() {
        let (store, _) = store()
        store.take(handoff(gateway("a", "Demo", known: nil), gateway("b", "Studio", bots: [], known: nil)))
        #expect(store.appState == .bots)
        store.selectGateway("b")
        #expect(store.appState == .rosterMissing)
    }

    @Test func theWatchFollowsTheIPhoneWhenItSwitchesAndKeepsItsPickOtherwise() {
        let (store, _) = store()
        store.take(three)
        store.selectGateway("b")
        store.take(three)                                      // a handoff for a renewed cookie: same current gateway
        #expect(store.selectedGateway?.id == "b")
        var moved = three
        moved.current = "b"
        moved.accounts[1].bots = [WatchRosterBot(profile: "wren", name: "Wren")]
        store.take(moved)                                      // the iPhone moved to Studio: same one, no change
        #expect(store.selectedGateway?.id == "b")
        store.selectGateway("a")
        moved.current = "a"
        store.take(moved)                                      // the iPhone moved to Demo (a change): follows it
        #expect(store.selectedGateway?.id == "a")
        store.selectGateway("b")
        var other = moved
        other.current = "b"
        store.take(other)                                      // the iPhone moved to the one the watch is on
        #expect(store.selectedGateway?.id == "b")
        #expect(store.bots.map(\.id) == ["wren"])
    }

    @Test func aPickSurvivesARelaunch() {
        let (first, defaults) = store()
        first.take(three)
        first.selectGateway("b")
        let (second, _) = store(defaults)
        second.take(three)
        #expect(second.selectedGateway?.id == "b")
        #expect(second.environmentName == "Studio")
    }

    @Test func oneGatewayAsksNothingOfTheList() {
        let (store, _) = store()
        store.take(handoff(gateway("a", "Demo")))
        #expect(!store.showsGatewaySwitcher)
        store.selectGateway("a")
        #expect(store.appState == .bots)
    }
}
