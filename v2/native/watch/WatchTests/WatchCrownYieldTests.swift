import Foundation
import Testing
@testable import HermesWatch

@Suite("Crown: who took it") struct WatchCrownYieldTests {
    /// A chat that has come in and holds the crown.
    private func held() -> WatchCrownYield {
        var crown = WatchCrownYield()
        crown.focusChanged(true, owns: true)
        return crown
    }

    @Test func aChatComingInMayMakeANewScrollViewOnce() {
        var crown = WatchCrownYield()
        // It has never held the crown: the screen it came in over did.
        let first = crown.renew(owns: true, onlyAfterYield: true)
        #expect(first && crown.identity == 1)
        let second = crown.renew(owns: true, onlyAfterYield: true)
        #expect(!second && crown.identity == 1)
    }

    @Test func aTouchThatTakesTheCrownNeverMakesANewScrollView() {
        var crown = held()
        crown.focusChanged(false, owns: true)
        #expect(crown.lostInFront == 1)
        let renewed = crown.renew(owns: true, onlyAfterYield: true)
        #expect(!renewed && crown.identity == 0 && crown.renewals == 0)
        // It comes back, by itself or when asked.
        crown.focusChanged(true, owns: true)
        #expect(crown.returned == 1)
        // Again and again: still the same scroll view.
        for _ in 0..<5 {
            crown.focusChanged(false, owns: true)
            let again = crown.renew(owns: true, onlyAfterYield: true)
            #expect(!again)
            crown.focusChanged(true, owns: true)
        }
        #expect(crown.identity == 0 && crown.lostInFront == 6 && crown.returned == 6)
    }

    @Test func theSameLossMakesANewScrollViewUnderTheOldRule() {
        var crown = held()
        crown.focusChanged(false, owns: true)
        let renewed = crown.renew(owns: true, onlyAfterYield: false)
        #expect(renewed && crown.identity == 1 && crown.renewals == 1)
    }

    @Test func aSheetThatKeepsTheCrownIsFollowedByANewScrollView() {
        var crown = held()
        // The sheet is counted before the focus goes.
        crown.gaveWay()
        crown.focusChanged(false, owns: false)
        #expect(crown.lostInFront == 0)
        let under = crown.renew(owns: false, onlyAfterYield: true)
        #expect(!under)
        let after = crown.renew(owns: true, onlyAfterYield: true)
        #expect(after && crown.identity == 1)
        crown.focusChanged(true, owns: true)
        #expect(crown.returned == 0)
    }

    @Test func aSheetCountedAfterTheFocusWentIsNotATouch() {
        var crown = held()
        crown.focusChanged(false, owns: true)
        #expect(crown.lostInFront == 1)
        crown.gaveWay()
        #expect(crown.lostInFront == 0)
        let renewed = crown.renew(owns: true, onlyAfterYield: true)
        #expect(renewed)
    }

    @Test func aSheetThatGivesTheCrownBackNeedsNoNewScrollView() {
        var crown = held()
        crown.gaveWay()
        crown.focusChanged(false, owns: false)
        crown.focusChanged(true, owns: true)
        let renewed = crown.renew(owns: true, onlyAfterYield: true)
        #expect(!renewed && crown.identity == 0)
        // A touch after it is a touch again.
        crown.focusChanged(false, owns: true)
        let touched = crown.renew(owns: true, onlyAfterYield: true)
        #expect(!touched && crown.lostInFront == 1)
    }

    @Test func theKeyboardHoldsTheCrownAndNothingIsRenewedUnderIt() {
        var crown = held()
        crown.presentInput()
        crown.focusChanged(false, owns: true)
        #expect(crown.textInputPresented && crown.lostInFront == 0)
        let under = crown.renew(owns: true, onlyAfterYield: true)
        #expect(!under)
        // Sent: the words are in and the input is gone. The crown did not come back: a new scroll view.
        crown.inputSubmitted()
        let after = crown.renew(owns: true, onlyAfterYield: true)
        #expect(after && crown.identity == 1)
    }

    @Test func aCancelledKeyboardGivesTheCrownBack() {
        var crown = held()
        crown.presentInput()
        crown.focusChanged(false, owns: true)
        // Cancel has no callback: the focus coming back ends the input.
        crown.focusChanged(true, owns: true)
        #expect(!crown.textInputPresented)
        let renewed = crown.renew(owns: true, onlyAfterYield: true)
        #expect(!renewed && crown.identity == 0 && crown.returned == 0)
    }

    @Test func aThreadOverTheChatIsFollowedByANewScrollViewOnlyOnce() {
        var crown = held()
        crown.gaveWay()
        crown.focusChanged(false, owns: false)
        let first = crown.renew(owns: true, onlyAfterYield: true)
        // The new one did not get the crown either: a second would do no better.
        let second = crown.renew(owns: true, onlyAfterYield: true)
        #expect(first && !second && crown.identity == 1 && crown.renewals == 1)
    }

    @Test func todaysTranscriptKeepsTheFocusApartAndStillRenewsWhenTheCrownStaysAway() {
        #expect(WatchTranscriptFeatures.light.focusApart && !WatchTranscriptFeatures.light.renewOnlyAfterYield)
        #expect(!WatchTranscriptFeatures.standard.focusApart && !WatchTranscriptFeatures.standard.renewOnlyAfterYield)
    }
}
