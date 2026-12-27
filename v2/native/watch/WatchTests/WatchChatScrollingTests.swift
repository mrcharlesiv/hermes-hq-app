import Foundation
import Testing
@testable import HermesWatch

@Suite("Chat scrolling: the setting and the recorder") struct WatchChatScrollingTests {
    private func defaults() -> UserDefaults {
        let name = "WatchChatScrollingTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func file() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("scroll-\(UUID().uuidString)/recorder.json")
    }

    // The setting

    @Test func lightIsTheDefaultAndTheChoiceIsKept() {
        let defaults = defaults()
        #expect(WatchChatScrolling.load(defaults) == .light)
        WatchChatScrolling.standard.save(defaults)
        #expect(WatchChatScrolling.load(defaults) == .standard)
        defaults.set("something a later build wrote", forKey: WatchChatScrolling.defaultsKey)
        #expect(WatchChatScrolling.load(defaults) == .light)
    }

    @Test func standardIsTheTranscriptAsItWas() {
        #expect(WatchChatScrolling.standard.features == WatchTranscriptFeatures())
        #expect(WatchChatScrolling.light.features == .light)
        #expect(WatchChatScrolling.light.features.focusApart && !WatchChatScrolling.light.features.renewOnlyAfterYield)
    }

    @Test func theStoreAppliesAndKeepsTheChoice() {
        let defaults = defaults()
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults)
        #expect(store.chatScrolling == .light)
        store.setChatScrolling(.standard)
        #expect(store.chatScrolling == .standard)
        let again = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults)
        #expect(again.chatScrolling == .standard)
    }

    // One scroll

    private func tally(at time: Double = 10, busy: Double = 0, lost: Bool = false) -> WatchScrollTally {
        WatchScrollTally(mode: .light, input: .finger, rows: 120, at: time, busyBefore: busy, focusLostBefore: lost,
                         offset: 500, progress: 0.5, height: 1000)
    }

    @Test func theStartIsTheTimeFromThePanToTheFirstOffsetChange() {
        var scroll = tally()
        scroll.sample(offset: 500, progress: 0.5, height: 1000, at: 10.016)     // nothing moved yet
        #expect(scroll.record.start == nil)
        scroll.sample(offset: 494, progress: 0.494, height: 1000, at: 10.048)
        scroll.sample(offset: 480, progress: 0.48, height: 1000, at: 10.064)
        #expect(abs((scroll.record.start ?? 0) - 48) < 0.001)
        #expect(scroll.record.rows == 120 && scroll.record.mode == .light && scroll.record.input == .finger)
    }

    @Test func aScrollThatNeverMovedHasNoStart() {
        var scroll = tally()
        scroll.rest(at: 10.4)
        #expect(scroll.record.start == nil)
    }

    @Test func onlyTheFirst300MillisecondsCountForBodiesAndWaits() {
        var scroll = tally()
        scroll.bodyEvaluated(at: 10.01)
        scroll.bodyEvaluated(at: 10.29)
        scroll.bodyEvaluated(at: 10.31)
        scroll.blocked(4, postedAt: 10.008, every: 0.008)
        scroll.blocked(90, postedAt: 10.016, every: 0.008)
        scroll.blocked(82, postedAt: 10.024, every: 0.008)
        scroll.blocked(12, postedAt: 10.2, every: 0.008)
        scroll.blocked(400, postedAt: 10.35, every: 0.008)                       // after the window
        #expect(scroll.record.bodies == 2)
        #expect(scroll.record.blockedMax == 90)
        #expect(abs(scroll.record.blockedSum - 16) < 0.001)                      // two answers later than a frame
    }

    @Test func theIndicatorJumpsWithAHeightChangeWhileScrollingAndWithAnyMoveAtRest() {
        var scroll = tally()
        // The person's own movement is no jump.
        scroll.sample(offset: 400, progress: 0.4, height: 1000, at: 10.05)
        #expect(scroll.record.jumpDuring == 0 && scroll.record.heightChanges == 0)
        // An older page comes in above: the same place is now further down the indicator.
        scroll.sample(offset: 1400, progress: 0.7, height: 2000, at: 10.1)
        #expect(scroll.record.heightChanges == 1)
        #expect(abs(scroll.record.jumpDuring - 30) < 0.001)
        scroll.rest(at: 10.6)
        // At rest nothing the person does moves it: a new scroll view that lands at the end does.
        scroll.sample(offset: 1900, progress: 1, height: 2000, at: 11.2)
        #expect(abs(scroll.record.jumpAfter - 30) < 0.001)
        #expect(abs(scroll.record.jumpDuring - 30) < 0.001)
    }

    @Test func aLargeStepAtConstantHeightCountsButNotTheSameDistanceAcrossADelayedSample() {
        var scroll = tally()
        scroll.sample(offset: 200, progress: 0.2, height: 1000, at: 10.1)
        scroll.sample(offset: 210, progress: 0.21, height: 1000, at: 10.101)
        #expect(scroll.record.jumpDuring == 0)
        scroll.sample(offset: 510, progress: 0.51, height: 1000, at: 10.117)
        #expect(abs(scroll.record.jumpDuring - 30) < 0.001)
        #expect(scroll.record.heightChanges == 0)
    }

    @Test func aScrollIsWatchedForAWhileAfterItRests() {
        var scroll = tally()
        #expect(scroll.isOpen(at: 100))
        scroll.rest(at: 11)
        scroll.rest(at: 12)                                                      // the first rest stands
        #expect(scroll.isOpen(at: 11 + WatchScrollTally.after))
        #expect(!scroll.isOpen(at: 11.01 + WatchScrollTally.after))
    }

    @Test func focusLossesAndNewScrollViewsAreCounted() {
        var scroll = tally(busy: 42, lost: true)
        scroll.focusLost()
        scroll.renewed()
        #expect(scroll.record.focusLost == 2 && scroll.record.renewals == 1 && scroll.record.busyBefore == 42)
    }

    // The log

    private func record(_ mode: WatchChatScrolling, _ input: WatchScrollInput, start: Double?, blocked: Double = 0) -> WatchScrollRecord {
        WatchScrollRecord(mode: mode, input: input, start: start, blockedMax: blocked, rows: 30)
    }

    @Test func theLogKeepsTheLastTwenty() {
        var log = WatchScrollLog()
        for index in 0..<27 { log.add(record(.light, .finger, start: Double(index))) }
        #expect(log.records.count == WatchScrollLog.limit)
        #expect(log.records.first?.start == 7 && log.records.last?.start == 26)
        log.clear()
        #expect(log.records.isEmpty)
    }

    @Test func theMedianIsTheMiddleOrTheMeanOfTheTwoMiddles() {
        #expect(WatchScrollLog.median([]) == 0)
        #expect(WatchScrollLog.median([5]) == 5)
        #expect(WatchScrollLog.median([9, 1, 5]) == 5)
        #expect(WatchScrollLog.median([1, 3, 9, 100]) == 6)
    }

    @Test func theListShowsLastAndMedianForEachModeAndInputApart() {
        var log = WatchScrollLog()
        log.add(record(.standard, .finger, start: 80, blocked: 200))
        log.add(record(.light, .finger, start: 10, blocked: 30))
        log.add(record(.light, .crown, start: 0))
        log.add(record(.light, .finger, start: 30, blocked: 10))
        log.add(record(.light, .finger, start: 20, blocked: 20))
        let finger = log.summary(mode: .light, input: .finger)
        #expect(finger?.title == "Light · Finger · 3")
        #expect(finger?.lines.first == "Pan to first move: 20 (20) ms")
        #expect(finger?.lines.contains("Blocked, longest: 20 (20) ms") == true)
        #expect(log.summary(mode: .standard, input: .crown) == nil)
        #expect(log.summaries.map(\.title) == ["Light · Finger · 3", "Light · Crown · 1", "Standard · Finger · 1"])
        #expect(log.summary(mode: .standard, input: .finger)?.lines.first == "Pan to first move: 80 (80) ms")
    }

    @Test func aScrollWithoutAStartSaysSo() {
        var log = WatchScrollLog()
        log.add(record(.light, .finger, start: nil))
        #expect(log.summary(mode: .light, input: .finger)?.lines.first == "Pan to first move: none (none) ms")
    }

    @Test func theFileHoldsNumbersAndTheTwoLabelsOnly() throws {
        var log = WatchScrollLog()
        log.input = .crown
        log.add(WatchScrollRecord(mode: .light, input: .crown, start: 12.5, busyBefore: 3, blockedMax: 40, blockedSum: 16, bodies: 2,
                                  rows: 160, heightChanges: 1, jumpDuring: 0.5, jumpAfter: 2, focusLost: 1, renewals: 0))
        let url = file()
        log.save(to: url)
        #expect(WatchScrollLog.load(from: url) == log)
        // Every value in the file is a number, or one of the two labels.
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        #expect(object?["input"] as? String == "crown")
        let records = object?["records"] as? [[String: Any]] ?? []
        #expect(records.count == 1)
        for (key, value) in records[0] {
            if let text = value as? String {
                #expect(["mode", "input"].contains(key) && ["light", "standard", "finger", "crown"].contains(text))
            } else {
                #expect(value is NSNumber)
            }
        }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @Test func aMissingOrBrokenFileIsAnEmptyLog() throws {
        let url = file()
        #expect(WatchScrollLog.load(from: url) == WatchScrollLog())
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: url)
        #expect(WatchScrollLog.load(from: url) == WatchScrollLog())
        // A file with more than the limit (written by a build with another limit) is cut on reading.
        let one = String(decoding: try JSONEncoder().encode(record(.light, .finger, start: 1)), as: UTF8.self)
        let many = Array(repeating: one, count: 30).joined(separator: ",")
        try Data(#"{"input":"finger","records":[\#(many)]}"#.utf8).write(to: url)
        #expect(WatchScrollLog.load(from: url).records.count == WatchScrollLog.limit)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    // The guided test

    @Test func theTestNamesFiveScrollsTheFingersThenFiveTheCrowns() {
        var log = WatchScrollLog()
        #expect(log.step == .off && log.result.isEmpty)
        log.input = .crown
        log.startTest()
        #expect(log.step == .finger(0) && log.input == .finger)
        var moves: [WatchScrollLog.Step?] = []
        for index in 0..<10 {
            var scroll = record(.light, log.input, start: log.input == .finger ? 80 : 20, blocked: Double(index))
            if log.input == .finger { scroll.touchLead = 30; scroll.focusLost = 1; scroll.jumpAfter = 4 }
            moves.append(log.add(scroll))
        }
        #expect(moves[4] == .crown(0) && moves[9] == .done && moves.compactMap { $0 }.count == 2)
        #expect(log.step == .done && log.test == nil && log.input == .finger)
        #expect(log.tested.filter { $0.input == .finger }.count == 5 && log.tested.filter { $0.input == .crown }.count == 5)
        #expect(log.result == [
            "Light · 30 rows · 5 + 5", "Start 80 · 20 ms", "Busy before 0 · 0 ms", "Blocked 2 · 7 ms",
            "Jump 4.0 · 0.0 %", "Crown lost 5 · new 0", "Touch seen 5/5: 30 ms",
        ])
        // Seven short lines: one 40 mm screen, one photograph.
        #expect(log.result.count == 7 && log.result.allSatisfy { $0.count <= 28 })
        // A scroll after the test is kept, and is not the test's.
        #expect(log.add(record(.light, .finger, start: 1)) == nil && log.tested.count == 10 && log.records.count == 11)
        log.startTest()
        #expect(log.tested.isEmpty && log.step == .finger(0))
    }

    @Test func aStoppedTestShowsWhatItHas() throws {
        var log = WatchScrollLog()
        log.startTest()
        for _ in 0..<6 { log.add(record(.standard, log.input, start: nil)) }
        #expect(log.step == .crown(1))
        log.stopTest()
        #expect(log.step == .done && log.input == .finger)
        #expect(log.result.prefix(2) == ["Standard · 30 rows · 5 + 1", "Start – · – ms"])
        #expect(log.result.last == "Touch not seen")
        // The test survives the file, running or done.
        let url = file()
        log.save(to: url)
        #expect(WatchScrollLog.load(from: url) == log)
        log.startTest()
        log.add(record(.light, .finger, start: 5))
        log.save(to: url)
        #expect(WatchScrollLog.load(from: url).step == .finger(1))
        log.clear()
        #expect(log.step == .off)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    @MainActor @Test func theRecorderTimesTheCrownsFocusLeavingBeforeThePan() {
        let recorder = WatchScrollRecorder(file: file())
        recorder.startTest()
        recorder.chatOpened()
        recorder.sample(offset: 100, progress: 0.2, height: 800)
        recorder.focusChanged(false, owns: true)                                 // a touch takes the crown
        recorder.phaseChanged(.interacting, mode: .light, rows: 12)
        recorder.sample(offset: 90, progress: 0.18, height: 800)
        recorder.phaseChanged(.idle, mode: .light, rows: 12)
        recorder.phaseChanged(.interacting, mode: .light, rows: 12)             // no sign before this one
        recorder.stopTest()
        recorder.chatClosed()
        #expect(recorder.log.tested.count == 2 && recorder.log.step == .done)
        #expect(recorder.log.tested[0].touchLead != nil && recorder.log.tested[0].focusLost == 1)
        #expect(recorder.log.tested[1].touchLead == nil && recorder.log.tested[1].focusLost == 0)
    }

    @MainActor @Test func theRecorderWritesAScrollToItsFileAndReadsItBack() async throws {
        let url = file()
        let recorder = WatchScrollRecorder(file: url)
        recorder.setInput(.crown)
        recorder.chatOpened()
        recorder.sample(offset: 100, progress: 0.2, height: 800)
        recorder.phaseChanged(.interacting, mode: .standard, rows: 44)
        recorder.bodyEvaluated()
        recorder.sample(offset: 90, progress: 0.18, height: 800)
        recorder.focusChanged(false, owns: true)
        recorder.phaseChanged(.idle, mode: .standard, rows: 44)
        recorder.renewed()
        recorder.chatClosed()                                                    // closes the scroll at once
        #expect(recorder.log.records.count == 1)
        let kept = try #require(recorder.log.records.first)
        #expect(kept.mode == .standard && kept.input == .crown && kept.rows == 44)
        #expect(kept.start != nil && kept.bodies == 1 && kept.renewals == 1)
        // The file is written off the main thread.
        var read = WatchScrollLog()
        for _ in 0..<50 where read.records.isEmpty {
            try await Task.sleep(for: .milliseconds(20))
            read = WatchScrollLog.load(from: url)
        }
        #expect(read == recorder.log)
        recorder.clear()
        #expect(recorder.log.records.isEmpty)
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}
