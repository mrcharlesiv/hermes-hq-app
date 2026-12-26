import Foundation
import Testing
@testable import HermesWatch

// #1149 v9: the build line in Settings, a tap on the carousel's row right after the snap, and the Bots View choice that
// has to survive a crash. Made-up ids only.

@Suite("Watch build line") struct WatchBuildInfoTests {
    @Test func versionAndBuildAreOneLine() {
        #expect(WatchBuildInfo.line(short: "1.0.8", build: "202601020304") == "Version 1.0.8 (202601020304)")
    }

    @Test func missingOrBlankPartsAreLeftOut() {
        #expect(WatchBuildInfo.line(short: "1.0.8", build: nil) == "Version 1.0.8")
        #expect(WatchBuildInfo.line(short: " ", build: "7") == "Build 7")
        #expect(WatchBuildInfo.line(short: nil, build: "") == nil)
        #expect(WatchBuildInfo.line(short: "\n", build: nil) == nil)
    }
}

@Suite("Watch carousel row tap") struct WatchCarouselRowTapTests {
    @Test func onlyTheRestingCentreOpens() {
        var carousel = WatchCarousel()
        carousel.settle(on: "otto")
        #expect(carousel.canTap("otto"))
        #expect(!carousel.canTap("ivy"))
        carousel.scrollingBegan()
        #expect(!carousel.canTap("otto"))
        carousel.center(on: "ivy")
        #expect(!carousel.canTap("ivy"))
        carousel.finishScroll(nearest: "ivy")
        #expect(carousel.canTap("ivy"))
        carousel.open()
        #expect(!carousel.canTap("ivy"))
    }

    @Test func stoppingOnSettingsDoesNotActivateIt() {
        var carousel = WatchCarousel()
        carousel.scrollingBegan()
        carousel.center(on: WatchCarousel.settingsID)
        #expect(!carousel.canTap(WatchCarousel.settingsID))
        carousel.finishScroll(nearest: WatchCarousel.settingsID)
        #expect(carousel.canTap(WatchCarousel.settingsID))
    }
}

@Suite("Watch Bots View survives a crash") struct WatchBotsViewDurabilityTests {
    private func defaults() -> UserDefaults { UserDefaults(suiteName: "WatchTaps-\(UUID().uuidString)")! }

    @Test func theChoiceIsAlsoKeptUnderItsOwnKey() {
        let defaults = defaults()
        var local = WatchLocalSettings()
        local.botsView = .list
        local.save(defaults)
        #expect(defaults.string(forKey: WatchLocalSettings.botsViewKey) == "list")
        local.botsView = .carousel
        local.save(defaults)
        #expect(defaults.string(forKey: WatchLocalSettings.botsViewKey) == "carousel")
        #expect(WatchLocalSettings.load(defaults).botsView == .carousel)
    }

    @Test func theOwnKeyWinsOverAnOlderOrUnreadableBlock() {
        let defaults = defaults()
        defaults.set(Data(#"{"botsView":"list","approvals":true}"#.utf8), forKey: WatchLocalSettings.defaultsKey)
        defaults.set("carousel", forKey: WatchLocalSettings.botsViewKey)
        let local = WatchLocalSettings.load(defaults)
        #expect(local.botsView == .carousel && local.approvals)             // the choice from the flat key, the rest from the block
        defaults.set(Data("not json".utf8), forKey: WatchLocalSettings.defaultsKey)
        defaults.set("list", forKey: WatchLocalSettings.botsViewKey)
        #expect(WatchLocalSettings.load(defaults).botsView == .list)        // an unreadable block no longer loses the choice
        defaults.set("grid", forKey: WatchLocalSettings.botsViewKey)
        #expect(WatchLocalSettings.load(defaults).botsView == .carousel)    // an unknown value is the default
    }

    @MainActor @Test func aHandoffNeverChangesTheChoice() {
        let defaults = defaults()
        let store = WatchStore(defaults: defaults)
        store.setBotsView(.list)
        store.take(WatchHandoff(current: nil, accounts: []))
        #expect(store.local.botsView == .list)
        #expect(WatchStore(defaults: defaults).local.botsView == .list)
    }
}
