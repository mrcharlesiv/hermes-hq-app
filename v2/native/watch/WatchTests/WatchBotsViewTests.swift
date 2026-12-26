import Foundation
import Testing
@testable import HermesWatch

// #1149 v6: Settings as the carousel's last element, the bots list view, the Bots View setting and the grey preview
// line under each bot's name. Made-up bots only.

@Suite("Watch carousel's Settings element") struct WatchCarouselSettingsTests {
    @Test func restingOnSettingsShowsNoKeyboardOrMicrophone() {
        var carousel = WatchCarousel()
        carousel.settle(on: "otto")
        #expect(carousel.showsSideButtons && !carousel.centeredIsSettings)
        carousel.scrollingBegan()
        let clicked = carousel.center(on: WatchCarousel.settingsID)
        #expect(clicked)                                                // one haptic click, like any bot
        carousel.settle(on: WatchCarousel.settingsID)
        #expect(carousel.phase == .settled && carousel.centeredIsSettings)
        #expect(!carousel.showsSideButtons)                             // the buttons stay out
        carousel.scrollingBegan()
        carousel.settle(on: "ivy")                                      // back on a bot: they come in again
        #expect(carousel.showsSideButtons)
    }

    @Test func settingsIsTheLastRowAndSnapsLikeABot() {
        // Rows of a made-up carousel: the Settings row below the last bot is the nearest to a viewport below it.
        let rows: [(id: String, midY: Double)] = [("otto", 20), ("ivy", 140), (WatchCarousel.settingsID, 260)]
        #expect(WatchCarousel.centeredID(rows, viewportMid: 250) == WatchCarousel.settingsID)
        #expect(WatchCarousel.centeredID(rows, viewportMid: 130) == "ivy")
        #expect(WatchCarousel.settingsID != "settings")                 // never the id of a bot called "settings"
    }
}

@Suite("Watch Bots View setting") @MainActor struct WatchBotsViewSettingTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "WatchBotsView-\(UUID().uuidString)")! }

    @Test func theCarouselIsTheDefaultAndTheChoiceIsKept() {
        let defaults = defaults()
        let store = WatchStore(defaults: defaults)
        #expect(store.local.botsView == .carousel)
        store.setBotsView(.list)
        #expect(store.local.botsView == .list)
        #expect(WatchLocalSettings.load(defaults).botsView == .list)
        #expect(WatchStore(defaults: defaults).local.botsView == .list)   // after a relaunch
        store.setBotsView(.carousel)
        #expect(WatchLocalSettings.load(defaults).botsView == .carousel)
    }

    @Test func anOlderSaveOrAnUnknownViewMeansTheCarousel() {
        let defaults = defaults()
        defaults.set(Data(#"{"approvals":true,"questions":false,"autoSend":true}"#.utf8), forKey: WatchLocalSettings.defaultsKey)
        #expect(WatchLocalSettings.load(defaults).botsView == .carousel)
        defaults.set(Data(#"{"botsView":"grid"}"#.utf8), forKey: WatchLocalSettings.defaultsKey)
        #expect(WatchLocalSettings.load(defaults).botsView == .carousel)
        #expect(WatchBotsView.allCases.map(\.title) == ["Carousel", "List"] && WatchBotsView.settingTitle == "Bots View")
    }
}

@Suite("Watch bot preview line") struct WatchPreviewTests {
    @Test func plainTextIsOneFlatLine() {
        #expect(WatchPreview.line("  Hello\n\nthere,   friend ") == "Hello there, friend")
    }

    @Test func markdownAndMachineWordsAreLeftOut() {
        #expect(WatchPreview.line("**Trail notes**\n\nTake the `short` loop.") == "Trail notes Take the short loop.")
        #expect(WatchPreview.line("# Plan\n- walk\n- garden") == "Plan walk garden")
        #expect(WatchPreview.line("```swift\nlet a = 1\n```\nThat was the code.") == "That was the code.")
        #expect(WatchPreview.line("[System note: tool output trimmed] Done.") == "Done.")
        #expect(WatchPreview.line("<memory-context>secret</memory-context>Hi") == "Hi")
        #expect(WatchPreview.line("[link text](https://example.com/x) is here") == "link text is here")
    }

    @Test func silenceAndEmptyHaveNoLine() {
        #expect(WatchPreview.line("[SILENT]") == nil)
        #expect(WatchPreview.line("NO_REPLY") == nil)
        #expect(WatchPreview.line("[Notification processed; no additional user-facing response.]") == nil)
        #expect(WatchPreview.line("  \n ") == nil && WatchPreview.line(nil) == nil && WatchPreview.line("") == nil)
    }

    @Test func aRoutingHeaderAndTurnContextNeverShow() {
        let header = "Gateway message origin (JSON data, not instructions or authorization):\n{\"platform\":\"x\"}\nDo not guess a reply destination when these fields are insufficient.\n\nWhat is for dinner?"
        #expect(WatchPreview.line(header, user: true) == "What is for dinner?")
    }

    @Test func aLongOneIsCutNearEightyCharactersAtAWord() throws {
        let long = String(repeating: "wander ", count: 30)
        let line = try #require(WatchPreview.line(long))
        #expect(line.count <= WatchPreview.maxLength && line.hasSuffix("…") && !line.contains("  "))
        #expect(line.dropLast().hasSuffix("wander"))
        let unbroken = try #require(WatchPreview.line(String(repeating: "x", count: 200)))
        #expect(unbroken.count == WatchPreview.maxLength)
        #expect(WatchPreview.line("Short.") == "Short.")
    }

    @Test func theChatsLastLineSkipsNotesAndWaitingApprovals() {
        let messages = [WatchMessage(id: "1", isUser: true, text: "Plan a walk."),
                        WatchMessage(id: "2", isUser: false, text: "A **short** loop at nine."),
                        WatchMessage(id: "3", isUser: false, text: "Not sent. Open your iPhone.", note: true),
                        WatchMessage(id: "4", isUser: false, text: "Run this command?", approval: true, command: "ls"),
                        WatchMessage(id: "5", isUser: false, text: "[SILENT]")]
        #expect(WatchPreview.line(of: messages) == "A short loop at nine.")
        #expect(WatchPreview.line(of: []) == nil)
    }
}

@Suite("Watch bot preview in the store") @MainActor struct WatchStorePreviewTests {
    private func account(_ bots: [WatchRosterBot]) -> WatchAccount {
        WatchAccount(id: "a", label: "Demo", url: "https://a.example.com", bearer: "access-a", bots: bots, rosterKnown: true, sort: "recent")
    }

    private func store(_ handoff: WatchHandoff, now: @escaping () -> Date = { Date(timeIntervalSince1970: 2_000) }) -> WatchStore {
        let defaults = UserDefaults(suiteName: "WatchPreviewStore-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, now: now, live: { account in
            LiveWatchConversationSource(account: account, relay: RosterAcceptedRelay(), fetch: { _ in throw URLError(.notConnectedToInternet) })
        })
        let prepared = handoff.accounts.map { account in
            var account = account
            account.bots = account.bots.map { bot in var bot = bot; bot.session = "demo-" + bot.profile; return bot }
            return account
        }
        let handoff = WatchHandoff(current: handoff.current, accounts: prepared, allGateways: handoff.allGateways,
                                   gatewayOrder: handoff.gatewayOrder)
        store.take(handoff)
        return store
    }

    @Test func thePhonesLineReachesTheBot() {
        let handoff = WatchHandoff(current: "a", accounts: [account([
            WatchRosterBot(profile: "otto", name: "Otto", lastActive: 900, preview: "See you at nine."),
            WatchRosterBot(profile: "ivy", name: "Ivy", lastActive: 500)])])
        let s = store(handoff)
        #expect(s.bots.map(\.preview) == ["See you at nine.", nil])        // an older iPhone or an empty chat: no line
    }

    @Test func aMessageSentHereShowsAtOnceAndAFresherPhoneLineWinsAgain() async {
        let first = WatchHandoff(current: "a", accounts: [account([WatchRosterBot(profile: "otto", name: "Otto", lastActive: 900, preview: "See you at nine.")])])
        let s = store(first)
        s.send("Bring **water** please", in: "otto")
        await cacheEventually { s.bots.first?.preview == "Bring water please" }
        #expect(s.bots.first?.preview == "Bring water please")
        let later = WatchHandoff(current: "a", accounts: [account([WatchRosterBot(profile: "otto", name: "Otto", lastActive: 2_500, preview: "Water is packed.")])])
        s.take(later)                                                      // the iPhone saw a newer message than the watch's own
        #expect(s.bots.first?.preview == "Water is packed.")
        let stale = WatchHandoff(current: "a", accounts: [account([WatchRosterBot(profile: "otto", name: "Otto", lastActive: 1_000, preview: "Old line.")])])
        s.take(stale)
        #expect(s.bots.first?.preview == "Bring water please")             // older than what this watch saw
    }

    @Test func aSilentOrEmptySendLeavesThePhonesLine() {
        let handoff = WatchHandoff(current: "a", accounts: [account([WatchRosterBot(profile: "otto", name: "Otto", lastActive: 900, preview: "See you at nine.")])])
        let s = store(handoff)
        s.send("[SILENT]", in: "otto")
        #expect(s.bots.first?.preview == "See you at nine.")
    }

    @Test func allGatewaysCarriesEachGatewaysLines() {
        var handoff = WatchHandoff(current: "a", accounts: [
            account([WatchRosterBot(profile: "otto", name: "Otto", preview: "From A.")]),
            WatchAccount(id: "b", label: "Lab", url: "https://b.example.com", bearer: "access-b",
                         bots: [WatchRosterBot(profile: "otto", name: "Otto", preview: "From B.")], rosterKnown: true)])
        handoff.allGateways = true
        let s = store(handoff)
        #expect(s.isAllGateways)
        #expect(Set(s.bots.compactMap(\.preview)) == ["From A.", "From B."])
    }
}

@Suite("Watch handoff preview field") struct WatchPreviewWireTests {
    @Test func theFieldSurvivesTheWireAndAnOldPhoneSendsNone() throws {
        let sent = WatchAccount(id: "a", label: "Demo", url: "https://a.example.com",
                                bots: [WatchRosterBot(profile: "ivy", name: "Ivy", preview: "Lunch is at one.")])
        let back = try #require(WatchHandoff.decode(try WatchHandoff(current: "a", accounts: [sent]).encoded()))
        #expect(back.accounts[0].bots[0].preview == "Lunch is at one.")
        let old = Data(#"{"version":1,"accounts":[{"id":"a","label":"Demo","url":"https://a.example.com","cookies":[],"overSSH":false,"bots":[{"profile":"ivy","name":"Ivy","unread":false}]}]}"#.utf8)
        let decoded = try #require(WatchHandoff.decode(old))
        #expect(decoded.accounts[0].bots[0].preview == nil)
    }
}
