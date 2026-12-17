// Per-turn timing (docs/spec/3x-talk.md §4.5, #729) and the first words of a reply: where a long opening may be cut at a
// comma so the voice starts earlier, and that nothing else about what is sent changes.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Talk turn timing", .serialized)
@MainActor
struct TalkTurnTimingTests {
    final class Clock { var now = 100.0 }

    private func timed(_ clock: Clock) {
        TalkTiming.reset()
        TalkTiming.now = { clock.now }
    }

    @Test func aTurnIsTimedFromTheEndOfSpeechAndWrittenOnceWhenTheSoundStarts() {
        let clock = Clock()
        timed(clock)
        TalkTiming.begin()
        let steps: [(TalkTurnMark, Double)] = [(.transcribeStart, 0.01), (.transcriptReady, 0.9), (.promptSent, 0.02), (.firstDelta, 1.3),
                                               (.firstSentence, 0.2), (.ttsRequest, 0.01), (.firstAudio, 0.6), (.playback, 0.01)]
        for (mark, after) in steps {
            clock.now += after
            TalkTiming.mark(mark)
        }
        let turn = TalkTiming.last
        #expect(TalkTiming.current == nil, "written once the sound starts")
        #expect(turn?.ms(.speechEnd) == 0)
        #expect(turn?.ms(.transcriptReady) == 910)
        #expect(turn?.ms(.firstDelta) == 2_230)
        #expect(turn?.ms(.playback) == 3_050)
        #expect(turn?.gap(.firstDelta, .playback) == 820, "the gap #729 is about: the reply's first text to the first sound")
        #expect(turn?.line.contains("text to sound 820") == true)
        TalkTiming.reset()
    }

    @Test func theLineHoldsOnlyNumbersAndTheNamesOfTheSteps() {
        let clock = Clock()
        timed(clock)
        TalkTiming.begin()
        clock.now += 0.5
        TalkTiming.mark(.transcriptReady)
        TalkTiming.note("tts_socket", "prepared at send")
        clock.now += 0.5
        TalkTiming.mark(.playback)
        let line = TalkTiming.last?.line ?? ""
        #expect(line == "talk timing: speech_end 0 · transcript_ready +500 · playback +1000 (ms) · tts_socket prepared at send")
        TalkTiming.reset()
    }

    @Test func aMomentCountsTheFirstTimeAndAStepThatDidNotHappenIsLeftOut() {
        let clock = Clock()
        timed(clock)
        TalkTiming.begin()
        clock.now += 1
        TalkTiming.mark(.firstDelta)
        clock.now += 1
        TalkTiming.mark(.firstDelta)
        #expect(TalkTiming.current?.ms(.firstDelta) == 1_000)
        #expect(TalkTiming.current?.ms(.uploadDone) == nil)
        #expect(TalkTiming.current?.line.contains("upload_done") == false)
        TalkTiming.reset()
    }

    @Test func aTurnThatNeverSoundsIsWrittenWhenTheNextOneBeginsOrTheConversationEnds() {
        let clock = Clock()
        timed(clock)
        TalkTiming.begin()
        clock.now += 1
        TalkTiming.mark(.transcriptReady)
        TalkTiming.begin()
        #expect(TalkTiming.last?.facts["ended"] == "next turn began")
        #expect(TalkTiming.current?.marks.count == 1, "the new turn starts clean")
        TalkTiming.drop("conversation ended")
        #expect(TalkTiming.current == nil)
        TalkTiming.reset()
    }

    @Test func nothingTimedMeansNothingHappens() {
        TalkTiming.reset()
        TalkTiming.mark(.playback)
        TalkTiming.drop("nothing")
        #expect(TalkTiming.current == nil && TalkTiming.last == nil)
    }
}

@Suite("Talk first words")
struct TalkFirstClauseTests {
    private func send(_ text: String, rule: FirstClause = .standard, now: Double = 0, finished: Bool = false) -> String? {
        var feed = SpeechFeed()
        feed.set(text)
        return feed.nextStreamText(finished: finished, firstClause: rule, now: now)
    }

    @Test func aLongOpeningIsCutAtItsLastCommaThatLeavesARealHead() {
        let text = "Well, I looked at the build you asked about, and the unit tests all pass, but the "
        // The latest comma followed by a space with at least 28 characters before it.
        let cut = SpeechText.firstChunk(of: text)
        guard case .cut(let scalars) = cut else { Issue.record("expected a cut, got \(cut)"); return }
        #expect(String(String.UnicodeScalarView(text.unicodeScalars.prefix(scalars))) == "Well, I looked at the build you asked about, and the unit tests all pass,")
        #expect(send(text) == "Well, I looked at the build you asked about, and the unit tests all pass,\n\n")
    }

    @Test func aSentenceEndTheGatewayCutsAtNeedsNoHelp() {
        #expect(SpeechText.firstChunk(of: "Here is the plan for today. First we check the build, then we") == .release)
        #expect(SpeechText.firstChunk(of: "Is it ready? Then we go on, and we carry on until it ends") == .release)
    }

    @Test func aShortFirstSentenceIsMergedLikeTheGatewayDoes() {
        // "Sure." is under the gateway's 20 characters: it speaks it with what follows, so a long clause after it is
        // cut at its own comma, and the head keeps the short sentence in front.
        let text = "Sure. Let me check the build, and then the tests, which take a while to run so"
        let cut = SpeechText.firstChunk(of: text)
        guard case .cut(let scalars) = cut else { Issue.record("expected a cut, got \(cut)"); return }
        #expect(String(String.UnicodeScalarView(text.unicodeScalars.prefix(scalars))) == "Sure. Let me check the build, and then the tests,")
    }

    @Test func wordsThatAreStillTooFewWaitForAPlaceToCutButNotForLong() {
        #expect(SpeechText.firstChunk(of: "Let me look at") == .hold)
        #expect(send("Let me look at", now: 10) == nil, "held")
        var feed = SpeechFeed()
        feed.set("Let me look at")
        #expect(feed.nextStreamText(finished: false, firstClause: .standard, now: 10) == nil)
        #expect(feed.nextStreamText(finished: false, firstClause: .standard, now: 10.2) == nil, "still within the hold")
        #expect(feed.nextStreamText(finished: false, firstClause: .standard, now: 10.5) == "Let me look at", "past the hold they go as written")
    }

    @Test func aFinishedShortReplyIsNotHeldAtAll() {
        #expect(send("Done", finished: true) == "Done")
    }

    @Test func markdownCodeAndLinksAreNeverCut() {
        let bold = "Well, **this long opening, with bold words**, runs on without any end in sight at all"
        #expect(SpeechText.firstChunk(of: bold) == .release)
        let link = "Read [the docs for that thing](https://example.com/x), they explain it all very well so"
        #expect(SpeechText.firstChunk(of: link) == .release)
        #expect(SpeechText.firstChunk(of: "Here is the command, run it like this:\n```sh\nls -la\n```") == .release)
        #expect(SpeechText.firstChunk(of: "First paragraph without an end\n\nsecond paragraph goes on") == .release)
    }

    @Test func numbersAndTimesAreNotClauses() {
        #expect(SpeechText.firstChunk(of: "The meeting starts at 10:30 and costs 1,200 dollars for the whole group of us") == .release)
    }

    @Test func afterTheFirstCutEverythingGoesAsWrittenEveryCharacterOnce() {
        let reply = "Well, I looked at the build you asked about, and the unit tests all pass, but the lint step is slow today. Everything else is fine."
        for step in [1, 3, 7, 20] {
            var feed = SpeechFeed()
            var sent = ""
            var clock = 0.0
            for prefix in TalkSpeechFeedTests.growing(reply, step: step) {
                feed.set(prefix)
                clock += 0.15
                sent += feed.nextStreamText(finished: false, firstClause: .standard, now: clock) ?? ""
            }
            sent += feed.nextStreamText(finished: true, firstClause: .standard, now: clock + 1) ?? ""
            // Only the cut's own break is added; the written words are all there, in order.
            #expect(sent.replacingOccurrences(of: "\n\n", with: "") == reply, "step \(step)")
            #expect(sent.components(separatedBy: "\n\n").count <= 2, "one cut at most")
        }
    }

    @Test func withoutTheRuleTheFeedIsExactlyWhatItWas() {
        var feed = SpeechFeed()
        feed.set("Let me look at")
        #expect(feed.nextStreamText(finished: false) == "Let me look at")
    }

    @Test func aPolishOpeningIsCutTheSameWay() {
        let text = "Dobrze, sprawdziłem budowanie, o które pytałeś, i wszystkie testy przechodzą, ale krok z linterem jest"
        if case .cut = SpeechText.firstChunk(of: text) {} else { Issue.record("expected a cut") }
    }
}
