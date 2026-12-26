import Testing
@testable import HermesWatch

@MainActor @Suite("Watch carousel input") struct WatchCarouselInputTests {
    private let bots = [WatchBot(id: "otto", name: "Otto", unread: 0, activity: 0),
                        WatchBot(id: "ivy", name: "Ivy", unread: 0, activity: 0)]

    @Test func targetsTheCentredBotNotTheFirstBot() {
        let target = WatchCarouselInput.target(bots: bots, centered: "ivy", view: .carousel,
                                               entry: .list, pathIsEmpty: true, settled: true)
        #expect(target == bots[1])
        #expect(WatchCarouselInput.writeID == "watch.carousel.write")
        #expect(WatchCarouselInput.dictateID == "watch.carousel.dictate")
    }

    @Test func absentFromListSettingsAndMovingCarousel() {
        #expect(WatchCarouselInput.target(bots: bots, centered: "ivy", view: .list,
                                          entry: .list, pathIsEmpty: true, settled: true) == nil)
        #expect(WatchCarouselInput.target(bots: bots, centered: WatchCarousel.settingsID, view: .carousel,
                                          entry: .list, pathIsEmpty: true, settled: true) == nil)
        #expect(WatchCarouselInput.target(bots: bots, centered: "ivy", view: .carousel,
                                          entry: .list, pathIsEmpty: false, settled: true) == nil)
        #expect(WatchCarouselInput.target(bots: bots, centered: "ivy", view: .carousel,
                                          entry: .list, pathIsEmpty: true, settled: false) == nil)
    }

    @Test(arguments: [WatchChatEntry.mounting, .entering, .open, .leaving])
    func absentThroughoutChatAndBackTransition(_ entry: WatchChatEntry) {
        #expect(WatchCarouselInput.target(bots: bots, centered: "ivy", view: .carousel,
                                          entry: entry, pathIsEmpty: true, settled: true) == nil)
    }

    @Test(arguments: [String?.none, "missing"])
    func noFallbackToAnotherBot(_ centered: String?) {
        #expect(WatchCarouselInput.target(bots: bots, centered: centered, view: .carousel,
                                          entry: .list, pathIsEmpty: true, settled: true) == nil)
    }

    @Test(arguments: [WatchDictationSource.hermes, .device])
    func textSubmissionLaunchesSendForCentredBot(_ source: WatchDictationSource) {
        var received: [(WatchBot, WatchChatLaunch)] = []
        let view = WatchCarouselInputView(bot: bots[1], source: source, presenting: {},
                                         submit: { received.append(($0, $1)) })
        view.submitText("A demo message")
        #expect(received.count == 1)
        #expect(received.first?.0 == bots[1])
        #expect(received.first?.1 == .send("A demo message"))
    }

    @Test func hermesMicrophoneLaunchesDictationForCentredBot() {
        var received: [(WatchBot, WatchChatLaunch)] = []
        let view = WatchCarouselInputView(bot: bots[1], source: .hermes, presenting: {},
                                         submit: { received.append(($0, $1)) })
        view.startDictation()
        #expect(received.count == 1)
        #expect(received.first?.0 == bots[1])
        #expect(received.first?.1 == .dictate)
    }

    @Test func swipeStartSlidesAwayRetainingTheSettledBot() {
        var state = WatchCarouselInput.State()
        state.update(restingID: "otto")
        #expect(!state.away)
        state.update(restingID: nil)
        #expect(state.away)
        #expect(state.botID == "otto")
        #expect(state.offset(keyboard: true) == -170)
        #expect(state.offset(keyboard: false) == 170)
        #expect(state.opacity(reduceMotion: false) == 1)
    }

    @Test func settleSlidesInAndRebindsOnlyAtRest() {
        var state = WatchCarouselInput.State()
        state.update(restingID: "otto")
        state.update(restingID: nil)
        let moving = state
        for _ in 0..<120 { state.update(restingID: nil) }
        #expect(state == moving)
        state.update(restingID: "ivy")
        #expect(!state.away && state.botID == "ivy")
        #expect(state.offset(keyboard: true) == 0)
        #expect(state.offset(keyboard: false) == 0)
        #expect(state.opacity(reduceMotion: true) == 1)
        state.update(restingID: WatchCarousel.settingsID)
        #expect(state.away && state.botID == "ivy")
    }

    @Test func reduceMotionUsesTheOriginalAwayFade() {
        var state = WatchCarouselInput.State()
        state.update(restingID: "ivy")
        #expect(state.opacity(reduceMotion: true) == 1)
        state.update(restingID: nil)
        #expect(state.opacity(reduceMotion: true) == 0)
        #expect(state.opacity(reduceMotion: false) == 1)
    }

    @Test func stateEdgesBreakEqualityButScrollFramesDoNot() {
        var state = WatchCarouselInput.State()
        state.update(restingID: "ivy")
        let resting = WatchCarouselInputView(bot: bots[1], source: .device, state: state,
                                             presenting: {}, submit: { _, _ in })
        state.update(restingID: nil)
        let away = WatchCarouselInputView(bot: bots[1], source: .device, state: state,
                                          presenting: {}, submit: { _, _ in })
        #expect(resting != away)
        for _ in 0..<120 {
            let frame = WatchCarouselInputView(bot: bots[1], source: .device, state: state,
                                               presenting: {}, submit: { _, _ in })
            #expect(frame == away)
        }
        let reduced = WatchCarouselInputView(bot: bots[1], source: .device, state: state, reduceMotion: true,
                                             presenting: {}, submit: { _, _ in })
        #expect(reduced != away)
    }

    @Test func stableInputsHaveAnEquatableRedrawBoundary() {
        let first = WatchCarouselInputView(bot: bots[1], source: .device, presenting: {}, submit: { _, _ in })
        let same = WatchCarouselInputView(bot: bots[1], source: .device, presenting: {}, submit: { _, _ in })
        let otherBot = WatchCarouselInputView(bot: bots[0], source: .device, presenting: {}, submit: { _, _ in })
        let otherSource = WatchCarouselInputView(bot: bots[1], source: .hermes, presenting: {}, submit: { _, _ in })
        #expect(first == same)
        #expect(first != otherBot)
        #expect(first != otherSource)
    }
}
