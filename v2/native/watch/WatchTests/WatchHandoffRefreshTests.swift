import Foundation
import Testing
@testable import HermesWatch

// #1149 v8: the watch asks the iPhone for a fresh handoff when its last one is stale and the iPhone is reachable, at most
// once in 30 s. Made-up data only.

@Suite("Watch asks for a handoff") struct WatchHandoffRefreshTests {
    private let t0 = Date(timeIntervalSince1970: 10_000)

    @Test func itAsksWhenNothingWasReceivedAndTheIPhoneIsReachable() {
        var refresh = WatchHandoffRefresh()
        let ask1 = refresh.shouldAsk(now: t0, reachable: true)
        #expect(ask1)
    }

    @Test func itNeverAsksWhenTheIPhoneIsNotReachableAndDoesNotCountThat() {
        var refresh = WatchHandoffRefresh()
        let ask2 = refresh.shouldAsk(now: t0, reachable: false)
        #expect(!ask2)
        #expect(refresh.lastAsk == nil)
        let ask3 = refresh.shouldAsk(now: t0.addingTimeInterval(1), reachable: true)
        #expect(ask3)
    }

    @Test func aHandoffYoungerThanThirtySecondsIsNotAskedFor() {
        var refresh = WatchHandoffRefresh()
        refresh.received(at: t0)
        let ask4 = refresh.shouldAsk(now: t0.addingTimeInterval(29.9), reachable: true)
        #expect(!ask4)
        let ask5 = refresh.shouldAsk(now: t0.addingTimeInterval(30), reachable: true)
        #expect(ask5)
    }

    @Test func itAsksOnceInThirtySecondsWhateverTheTriggers() {
        var refresh = WatchHandoffRefresh()
        refresh.received(at: t0)
        let later = t0.addingTimeInterval(100)
        let ask6 = refresh.shouldAsk(now: later, reachable: true)
        #expect(ask6)
        let ask7 = refresh.shouldAsk(now: later.addingTimeInterval(5), reachable: true)
        #expect(!ask7)
        let ask8 = refresh.shouldAsk(now: later.addingTimeInterval(29), reachable: true)
        #expect(!ask8)
        let ask9 = refresh.shouldAsk(now: later.addingTimeInterval(30), reachable: true)
        #expect(ask9)
    }

    @Test func anAnswerOrAPushedHandoffStartsTheThirtySecondsAgain() {
        var refresh = WatchHandoffRefresh()
        let ask10 = refresh.shouldAsk(now: t0, reachable: true)
        #expect(ask10)
        refresh.received(at: t0.addingTimeInterval(2))
        let ask11 = refresh.shouldAsk(now: t0.addingTimeInterval(31), reachable: true)
        #expect(!ask11)
        let ask12 = refresh.shouldAsk(now: t0.addingTimeInterval(32), reachable: true)
        #expect(ask12)
    }

    @Test func theMessageAndTheReplyRoundTripAndAnOlderIPhoneAnswersNothingUseful() throws {
        #expect(WatchHandoffRequest.isRequest(WatchHandoffRequest.message))
        #expect(!WatchHandoffRequest.isRequest(["watchRelay": "send"]))
        let data = try WatchHandoff(current: "a", accounts: [], groupBy: "sections").encoded()
        let back = try #require(WatchHandoffRequest.handoff(in: WatchHandoffRequest.reply(data)))
        #expect(WatchHandoff.decode(back)?.groupBy == "sections")
        #expect(WatchHandoffRequest.handoff(in: ["ok": true]) == nil && WatchHandoffRequest.handoff(in: WatchHandoffRequest.reply(nil)) == nil)
    }
}
