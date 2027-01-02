import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch crown keeper") struct WatchCrownKeeperTests {
    @Test func aScreenComingInIsNotALoss() {
        var keeper = WatchCrownKeeper()
        #expect(!keeper.held && keeper.identity == 0)
        keeper.focusChanged(true)                       // the default focus as it appears
        #expect(keeper.held && keeper.focused)
        let r1 = keeper.renewIfLost(owns: true)
        #expect(!r1)                                    // it has the crown: nothing to do
        #expect(keeper.identity == 0)
    }

    /// Back from a chat: the chat took the crown, left, and the carousel's scroll view cannot ask for it again.
    @Test func backFromAChatMakesANewCarousel() {
        var keeper = WatchCrownKeeper()
        keeper.focusChanged(true)
        keeper.focusChanged(false)                      // the chat opened over it
        let r2 = keeper.renewIfLost(owns: false)
        #expect(!r2)                                    // the chat is in front: not the carousel's crown
        #expect(keeper.identity == 0)
        let r3 = keeper.renewIfLost(owns: true)
        #expect(r3)                                     // the chat left and the carousel is in front again
        #expect(keeper.identity == 1 && keeper.renewed)
        keeper.focusChanged(true)                       // the new scroll view got the default focus
        #expect(!keeper.renewed && keeper.focused)
    }

    /// A tap in a chat that let something else take the crown: the chat gets a new transcript once, not in a loop.
    @Test func aStolenCrownIsTakenBackOnce() {
        var keeper = WatchCrownKeeper()
        keeper.focusChanged(true)
        keeper.focusChanged(false)                      // something under the tap took it
        let r4 = keeper.renewIfLost(owns: true)
        #expect(r4)
        let r5 = keeper.renewIfLost(owns: true)
        #expect(!r5)                                    // still nothing: a second new scroll view would do no better
        #expect(keeper.identity == 1)
        keeper.focusChanged(true)
        keeper.focusChanged(false)                      // taken again later: one more try
        let r6 = keeper.renewIfLost(owns: true)
        #expect(r6)
        #expect(keeper.identity == 2)
    }

    @Test func systemInputKeepsItsPresenterUntilDismissed() {
        var keeper = WatchCrownKeeper()
        keeper.focusChanged(true)
        keeper.textInputPresented = true
        keeper.focusChanged(false)
        // Both the delayed focus-loss check and later checks during refresh must be harmless.
        for _ in 0..<3 {
            let renewed = keeper.renewIfLost(owns: true)
            #expect(!renewed && keeper.identity == 0 && !keeper.renewed)
        }
        keeper.textInputPresented = false
        let recovered = keeper.renewIfLost(owns: true)
        #expect(recovered && keeper.identity == 1)
    }

    @Test func cancellingSystemInputReturnsFocusWithoutARebuild() {
        var keeper = WatchCrownKeeper()
        keeper.focusChanged(true)
        keeper.textInputPresented = true
        keeper.focusChanged(false)
        keeper.focusChanged(true)
        #expect(!keeper.textInputPresented && keeper.identity == 0)
        keeper.focusChanged(false)
        let renewed = keeper.renewIfLost(owns: true)
        #expect(renewed && keeper.identity == 1)
    }

    /// Sheets hold the crown while up and hand it back as they close: no new transcript under them.
    @Test func aChatOwnsTheCrownOnlyInFront() {
        #expect(WatchCrownKeeper.chatOwns(placed: true, covered: false, sheets: 0))
        #expect(!WatchCrownKeeper.chatOwns(placed: false, covered: false, sheets: 0))   // flying in or out
        #expect(!WatchCrownKeeper.chatOwns(placed: true, covered: true, sheets: 0))     // a thread over it
        #expect(!WatchCrownKeeper.chatOwns(placed: true, covered: false, sheets: 1))    // a table, the bot menu
        var keeper = WatchCrownKeeper()
        keeper.focusChanged(true)
        keeper.focusChanged(false)                      // a sheet opened
        let r7 = keeper.renewIfLost(owns: WatchCrownKeeper.chatOwns(placed: true, covered: false, sheets: 1))
        #expect(!r7)
        keeper.focusChanged(true)                       // it closed and gave the crown back
        let r8 = keeper.renewIfLost(owns: true)
        #expect(!r8 && keeper.identity == 0)
    }
}
