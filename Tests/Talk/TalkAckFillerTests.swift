// The acknowledgement filler (docs/spec/3x-talk.md §4.10): a short pre-made line in the bot's voice when the first sound is slow.
// The rules (delay, once per turn, no sound yet, the setting, the language) are pure; the controller tests drive a scripted
// conversation with a fake renderer and a fake player, so nothing is rendered or played for real.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Acknowledgement filler: rules")
struct AckFillerRulesTests {
    @Test func playsOnlyAfterTheDelayAndOnlyWithNoSound() {
        var filler = AckFiller()
        filler.sent(text: "What is the plan", at: 10, device: "en")
        let r13x1 = filler.due(at: 10.3, soundStarted: false)
        #expect(!r13x1)      // too early
        let r15x2 = filler.due(at: 10.7, soundStarted: true)
        #expect(!r15x2)       // the reply is already sounding
        let r17x3 = filler.due(at: 10.7, soundStarted: false)
        #expect(r17x3)       // 700 ms of silence: plays
    }

    @Test func atMostOncePerTurnAndAgainInTheNext() {
        var filler = AckFiller()
        filler.sent(text: "One", at: 0, device: "en")
        let r24x4 = filler.due(at: 1, soundStarted: false)
        #expect(r24x4)
        let r26x5 = filler.due(at: 2, soundStarted: false)
        #expect(!r26x5)          // used up
        let r28x6 = filler.fire(soundStarted: false)
        #expect(!r28x6)
        filler.sent(text: "Two", at: 5, device: "en")
        let r31x7 = filler.due(at: 6, soundStarted: false)
        #expect(r31x7)           // a new turn
    }

    @Test func soundOrTheEndOfTheTurnCancelsIt() {
        var filler = AckFiller()
        filler.sent(text: "One", at: 0, device: "en")
        filler.cancel()
        let r39x8 = filler.due(at: 5, soundStarted: false)
        #expect(!r39x8)
        let r41x9 = filler.fire(soundStarted: false)
        #expect(!r41x9)
    }

    @Test func offMeansNeverArmed() {
        var filler = AckFiller(enabled: false)
        filler.sent(text: "One", at: 0, device: "en")
        let r48x10 = filler.due(at: 5, soundStarted: false)
        #expect(!r48x10)
        filler.enabled = true
        let r51x11 = filler.due(at: 5, soundStarted: false)
        #expect(!r51x11)          // this turn was sent while off
        filler.sent(text: "Two", at: 6, device: "en")
        let r54x12 = filler.due(at: 7, soundStarted: false)
        #expect(r54x12)
    }

    @Test func linesRotateAndNeverRepeatBackToBack() {
        var filler = AckFiller()
        let picks = (0..<6).map { _ in filler.pick(from: 3) }
        #expect(picks == [0, 1, 2, 0, 1, 2])
        let r62x13 = filler.pick(from: 0)
        #expect(r62x13 == 0)
    }

    @Test func thePolishLinesAreForPolishTalk() {
        #expect(AckLanguage.of("Sprawdź mi kalendarz na jutro", device: "en") == .polish)
        #expect(AckLanguage.of("zrob to dla mnie", device: "en") == .polish)     // no Polish letters, Polish words
        #expect(AckLanguage.of("What is the plan for tomorrow", device: "pl") == .english)
        #expect(AckLanguage.of("", device: "pl") == .polish)                      // nothing to go on: the phone's language
        #expect(AckLanguage.of("", device: "en") == .english)
        var filler = AckFiller()
        filler.sent(text: "Jak się masz", at: 0, device: "en")
        #expect(filler.language == .polish)
    }

    @Test func everyLineIsShortAndEveryLanguageHasSome() {
        for language in AckLanguage.allCases {
            let lines = AckLines.lines(language)
            #expect(lines.count >= 3)
            #expect(lines.allSatisfy { $0.count <= 24 && !$0.isEmpty })
        }
        // The Polish set keeps its letters.
        #expect(AckLines.lines(.polish).contains { $0.contains("ę") || $0.contains("ą") })
    }

    @MainActor @Test func theLinesAreRenderedOncePerLanguageAndAFailedOneIsSkipped() async {
        var asked: [String] = []
        let clips = AckClips { text in
            asked.append(text)
            if text == AckLines.lines(.english)[1] { throw VoiceFailure(reason: "no", detail: nil) }
            return SpeechClip(data: Data([1, 2, 3]), mime: "audio/wav")
        }
        await clips.prepare(.english)
        await clips.prepare(.english)
        #expect(asked.count == 3)
        #expect(clips.clips(for: .english).count == 2 && clips.clips(for: .polish).isEmpty)
    }
}

@Suite("Acknowledgement filler: in a conversation")
@MainActor struct AckFillerConversationTests {
    private func make(on: Bool = true, delay: TimeInterval = 0.05, words: String = "What is the plan")
        -> (TalkController, FakeSpeaker, FakeTalkChat, Played) {
        AudioSessionCoordinator.shared.reset()
        KeepAwake.reset()
        FixtureTalkCapture.script = TalkFixtureStep.parse("say:0.5;hold")
        FixtureTalkCapture.permission = "granted"
        FixtureTalkCapture.startDelay = 0.02
        UserDefaults.standard.set(on, forKey: TalkController.ackFillerKey)
        let talk = TalkController(), speaker = FakeSpeaker(), played = Played()
        var config = TalkConfig()
        config.silenceMs = 300
        talk.makeCapture = { FixtureTalkCapture(clock: $0) }
        talk.speaker = speaker
        talk.loadConfig = { _ in config }
        talk.transcribe = { _, _ in .success(words) }
        talk.holdsLeases = false
        talk.isOnScreen = { true }
        talk.speaksReplies = { true }
        talk.ackDelay = delay
        talk.renderAck = { _, text in played.rendered.append(text); return SpeechClip(data: Data([1]), mime: "audio/wav") }
        talk.playAck = { _ in played.plays += 1 }
        let chat = FakeTalkChat()
        talk.setFront(chat, onScreen: true)
        talk.start(in: chat, name: "Ivy")
        return (talk, speaker, chat, played)
    }

    @MainActor final class Played {
        var rendered: [String] = []
        var plays = 0
    }

    private func finish(_ talk: TalkController) async {
        talk.end()
        _ = await waitUntil { !talk.isLive }
        await talk.resetForTests()
        UserDefaults.standard.removeObject(forKey: TalkController.ackFillerKey)
    }

    @Test func aSlowFirstSoundGetsOneLineInTheBotsVoice() async throws {
        let (talk, _, chat, played) = make()
        #expect(await waitUntil(timeout: .seconds(6)) { chat.sent.count == 1 })
        #expect(await waitUntil { played.plays == 1 })
        // Rendered from the English set, since the words were English; once only, however long the reply takes.
        #expect(Set(played.rendered) == Set(AckLines.lines(.english)))
        try await Task.sleep(for: .milliseconds(400))
        #expect(played.plays == 1)
        await finish(talk)
    }

    @Test func aReplyThatSoundsInTimeGetsNoLine() async throws {
        let (talk, speaker, chat, played) = make(delay: 0.4)
        #expect(await waitUntil(timeout: .seconds(6)) { chat.sent.count == 1 })
        chat.reply("m1", "Here is", done: false)
        #expect(await waitUntil { speaker.sessions.count == 1 })
        speaker.begin()                                             // first audio before the pause is over
        try await Task.sleep(for: .milliseconds(700))
        #expect(played.plays == 0)
        await finish(talk)
    }

    @Test func offMeansNothingIsRenderedOrPlayed() async throws {
        let (talk, _, chat, played) = make(on: false)
        #expect(await waitUntil(timeout: .seconds(6)) { chat.sent.count == 1 })
        try await Task.sleep(for: .milliseconds(500))
        #expect(played.plays == 0 && played.rendered.isEmpty)
        await finish(talk)
    }

    @Test func polishWordsGetPolishLines() async throws {
        let (talk, _, chat, played) = make(words: "Sprawdź mi kalendarz")
        #expect(await waitUntil(timeout: .seconds(6)) { chat.sent.count == 1 })
        #expect(await waitUntil { played.plays == 1 })
        #expect(Set(played.rendered) == Set(AckLines.lines(.polish)))
        await finish(talk)
    }

    @Test func theSettingDefaultsToOn() {
        UserDefaults.standard.removeObject(forKey: TalkController.ackFillerKey)
        #expect(TalkController.ackFillerOn)
        TalkController.ackFillerOn = false
        #expect(!TalkController.ackFillerOn)
        UserDefaults.standard.removeObject(forKey: TalkController.ackFillerKey)
    }
}
