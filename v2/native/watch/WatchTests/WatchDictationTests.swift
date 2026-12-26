import Foundation
import Testing
@testable import HermesWatch

// Dictation on the watch: the setting from the iPhone and the watch's own pick. Made-up data only.

@Suite("Watch dictation setting") struct WatchDictationChoiceTests {
    @Test func theIPhonesSettingUntilThePersonPicksOnTheWatch() {
        var choice = WatchDictationChoice()
        #expect(choice.effective == .device)                   // the iPhone's own default: words from the device
        choice.phoneSent(.hermes)
        #expect(choice.effective == .hermes)
        #expect(choice.winner == .phone)
        choice.choose(.device)
        #expect(choice.effective == .device)
        #expect(choice.winner == .watch)
        choice.phoneSent(.hermes)                               // the same value again: no change, the watch's pick stays
        #expect(choice.effective == .device)
        choice.phoneSent(.device)
        choice.phoneSent(.hermes)                               // the iPhone's setting changed: it takes over
        #expect(choice.effective == .hermes)
        #expect(choice.winner == .phone)
    }

    @Test func aPickBeforeTheIPhoneSaidAnythingIsKept() {
        var choice = WatchDictationChoice()
        choice.choose(.hermes)
        choice.phoneSent(.device)                               // the first handoff carrying the setting
        #expect(choice.effective == .hermes)
        #expect(choice.origin.hasPrefix("Set on this watch"))
        choice.phoneSent(.hermes)
        choice.phoneSent(.device)
        #expect(choice.effective == .device)
        #expect(choice.origin.hasPrefix("From your iPhone"))
    }

    @Test func itIsKeptAcrossLaunches() throws {
        let name = "watch-dictation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        var choice = WatchDictationChoice()
        choice.phoneSent(.device)
        choice.choose(.hermes)
        choice.save(defaults)
        #expect(WatchDictationChoice.load(defaults) == choice)
        #expect(WatchDictationChoice.load(UserDefaults(suiteName: name + "-empty")!) == WatchDictationChoice())
    }

    @MainActor @Test func theStoreTakesItFromTheHandoffAndTheWatchsSettings() throws {
        let name = "watch-dictation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { _ in
            NoGatewayWatchConversationSource()
        })
        store.take(WatchHandoff(current: nil, accounts: [], dictation: .hermes))
        #expect(store.dictation == .hermes)
        store.chooseDictation(.device)
        #expect(store.dictation == .device)
        let again = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults)
        #expect(again.dictation == .device)                     // the pick survives a relaunch
        again.take(WatchHandoff(current: nil, accounts: []))     // an older iPhone build sends no setting
        #expect(again.dictation == .device)
    }
}

@Suite("Watch silence detector") struct WatchSilenceDetectorTests {
    /// Feeds levels a tenth of a second apart; the events in order.
    private func run(_ levels: [Double], into detector: inout WatchSilenceDetector) -> [WatchDictationEvent] {
        levels.compactMap { detector.feed(decibels: $0, seconds: 0.1) }
    }

    private func isSpeech(_ event: WatchDictationEvent) -> Bool { if case .speech = event { true } else { false } }
    private func isWaiting(_ event: WatchDictationEvent) -> Bool { if case .waiting = event { true } else { false } }

    @Test func speechThenTwoPointSevenSecondsOfQuietSends() {
        var detector = WatchSilenceDetector()
        var countdown = WatchSilenceCountdown()
        let quiet = Array(repeating: -55.0, count: 5), talk = Array(repeating: -22.0, count: 12)
        let events = run(quiet + talk + Array(repeating: -55.0, count: 40), into: &detector)
        #expect(events.prefix(5).allSatisfy(isWaiting))
        #expect(isWaiting(events[5]))                           // the first loud reading alone is not speech yet
        #expect(events.dropFirst(6).prefix(11).allSatisfy(isSpeech))
        for event in events { countdown.apply(event) }
        #expect(countdown.shouldSend)
        #expect(countdown.progress == 1)
    }

    @Test func aShortPauseBetweenWordsDoesNotSend() {
        var detector = WatchSilenceDetector()
        var countdown = WatchSilenceCountdown()
        let levels = [-55.0, -24, -24, -24] + Array(repeating: -55.0, count: 8) + [-25.0, -25, -25]
        for event in run(levels, into: &detector) { countdown.apply(event) }
        #expect(!countdown.shouldSend)
        #expect(countdown.progress == 0)                        // the second word reset the countdown
    }

    @Test func steadyNoiseIsNotSpeechAndEndsAsNoSpeech() {
        var detector = WatchSilenceDetector()
        let events = run(Array(repeating: -38.0, count: 100), into: &detector)
        #expect(!events.contains(where: isSpeech))
        #expect(events.last == .noSpeech)
        #expect(events.count == 80)                             // 8 s, then nothing more
        #expect(detector.feed(decibels: -10, seconds: 0.1) == nil)
    }

    @Test func nothingCountsDownBeforeTheFirstWord() {
        var detector = WatchSilenceDetector()
        var countdown = WatchSilenceCountdown()
        for event in run(Array(repeating: -60.0, count: 40), into: &detector) { countdown.apply(event) }
        #expect(countdown.progress == 0)
        #expect(!detector.heardSpeech)
    }

    @Test func aRisingRoomIsFollowedSlowly() {
        var detector = WatchSilenceDetector()
        _ = run(Array(repeating: -60.0, count: 5), into: &detector)
        // A loud fan comes on: it reads as speech at first, and the quiet level doesn't move while it does.
        _ = run([-40.0, -40.0], into: &detector)
        #expect(detector.floor == -60)
        // Then it is quiet (after the hangover) and the quiet level catches up only at 2 dB a second, after a second.
        let quietAgain = run(Array(repeating: -58.0, count: 20), into: &detector)
        #expect(quietAgain.dropFirst(3).allSatisfy { if case .silence = $0 { true } else { false } })
        #expect((detector.floor ?? 0) <= -58)
    }

    @Test func aFanTurningOnIsFollowedAfterASecondOfQuiet() {
        var detector = WatchSilenceDetector()
        _ = run(Array(repeating: -60.0, count: 5), into: &detector)
        _ = run(Array(repeating: -53.0, count: 4), into: &detector)       // the first second in all: nothing moves yet
        #expect(detector.floor == -60)
        _ = run(Array(repeating: -53.0, count: 40), into: &detector)      // then 2 dB a second, up to the fan
        #expect(detector.floor == -53)
    }

    @Test func aSilentMicrophoneAndOddReadingsAreSafe() {
        var detector = WatchSilenceDetector()
        let events = run([-.infinity, .nan, -160, -160], into: &detector)
        #expect(events.allSatisfy(isWaiting))
        #expect(WatchSilenceDetector.level(-160) == 0)
        #expect(WatchSilenceDetector.level(-.infinity) == 0)
        #expect(WatchSilenceDetector.level(-30) == 0.5)
        #expect(WatchSilenceDetector.level(0) == 1)
        // Above the floor but below the speech minimum: a whisper of noise in a silent room isn't speech.
        #expect(detector.feed(decibels: -50, seconds: 0.1).map(isWaiting) == true)
        #expect(detector.feed(decibels: -30, seconds: 0.1).map(isSpeech) == false)      // one reading is not enough
        #expect(detector.feed(decibels: -30, seconds: 0.1).map(isSpeech) == true)
    }
}

@Suite("Watch Speech to Text wire") struct WatchSpeechWireTests {
    @Test func theRequestIsTheIPhonesJSONWithADataURL() throws {
        let audio = Data([0x00, 0x01, 0xfe, 0xff])
        let body = try WatchSpeechWire.body(audio: audio)
        let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: String])
        #expect(object == ["data_url": "data:audio/x-m4a;base64,AAH+/w==", "mime_type": "audio/x-m4a"])
        #expect(WatchSpeechWire.path == "/api/audio/transcribe")
        #expect(WatchSpeechWire.query(profile: "atlas") == [URLQueryItem(name: "profile", value: "atlas")])
        #expect(WatchSpeechWire.query(profile: "").isEmpty)
    }

    @Test func theRequestCarriesTheAccountsSignIn() throws {
        let account = WatchAccount(id: "a1", label: "Home", url: "https://hermes.example.com", bearer: "demo-token")
        let request = try #require(account.request(WatchSpeechWire.path, query: WatchSpeechWire.query(profile: "atlas"),
                                                   method: "POST", body: try WatchSpeechWire.body(audio: Data([1]))))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://hermes.example.com/api/audio/transcribe?profile=atlas")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer demo-token")
    }

    private func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject: object) }

    private func failure(_ data: Data, _ status: Int) -> WatchDictationFailure? {
        do { _ = try WatchSpeechWire.transcript(data, status: status); return nil }
        catch { return error as? WatchDictationFailure }
    }

    @Test func wordsComeBackTrimmed() throws {
        let words = try WatchSpeechWire.transcript(json(["ok": true, "transcript": "  Add a picnic stop.\n", "provider": "local"]), status: 200)
        #expect(words == "Add a picnic stop.")
    }

    @Test func errorsReadAsOnTheIPhone() {
        #expect(failure(json(["ok": true, "transcript": "", "provider": "local"]), 200) == .noSpeech)
        #expect(failure(json(["detail": "STT is disabled in config.yaml (stt.enabled: false)."]), 400) == .speechToTextOff)
        #expect(failure(json(["ok": false, "error": "STT is disabled in config.yaml (stt.enabled: false)."]), 200) == .speechToTextOff)
        #expect(failure(json(["detail": "Not authenticated"]), 401) == .signInExpired)
        #expect(failure(Data("<html>Access</html>".utf8), 403) == .unreachable)   // a proxy, not Hermes
        #expect(failure(Data(), 502) == .unreachable)
        #expect(failure(json(["detail": "Audio payload is not valid base64."]), 400) == .failed("Audio payload is not valid base64."))
        #expect(failure(Data(), 413) == .failed("it’s too long for your gateway."))
        #expect(failure(Data("not json".utf8), 200) == .failed("your gateway’s answer wasn’t understood."))
        #expect(WatchDictationFailure.speechToTextOff.message.hasPrefix("Speech to Text is off on your gateway."))
        #expect(WatchDictationFailure.noSpeech.title == "No Speech Detected")
        #expect(WatchDictationFailure.microphoneOff.title == "Microphone Access Is Off")
        #expect(WatchDictationFailure.unreachable.title == "Voice Transcription Failed")
        #expect(WatchDictationFailure.recordingFailed("didn’t start.").title == "Voice Recording Failed")
        #expect(WatchDictationFailure.recordingFailed("didn’t start.").message == "The microphone didn’t start. Try again.")
        // The gateway's own sentence never reaches the wrist.
        #expect(WatchDictationFailure.failed("Audio payload is not valid base64.").message == "The gateway could not transcribe that.")
        #expect(WatchDictationFailure.failed(WatchDictationFailure.tooLong).message == "That was too long. Try a shorter one.")
    }

    @Test func theGatewaysSettingSaysWhetherSpeechToTextIsOn() {
        #expect(WatchSpeechWire.speechToTextEnabled(config: json(["stt": ["enabled": false]])) == false)
        #expect(WatchSpeechWire.speechToTextEnabled(config: json(["stt": ["enabled": true]])) == true)
        #expect(WatchSpeechWire.speechToTextEnabled(config: json(["tts": [:]])) == true)          // unknown counts as on
        #expect(WatchSpeechWire.speechToTextEnabled(config: Data("x".utf8)) == true)
    }
}

/// A recorder that hears what the test says.
@MainActor private final class ScriptedEngine: WatchDictationEngine {
    var prepareError: WatchDictationFailure?
    var script: [WatchDictationEvent]
    var result: Result<String, WatchDictationFailure>
    private(set) var stopped = 0
    init(_ events: [WatchDictationEvent], result: Result<String, WatchDictationFailure> = .success("Hello")) {
        self.script = events
        self.result = result
    }
    func prepare() async throws { if let prepareError { throw prepareError } }
    func events() -> AsyncStream<WatchDictationEvent> {
        AsyncStream { continuation in
            for event in script { continuation.yield(event) }
            continuation.finish()
        }
    }
    func transcribe() async throws -> String { try result.get() }
    func stop() { stopped += 1 }
}

@Suite("Watch dictation take") @MainActor struct WatchDictationTakeTests {
    private func settle(_ dictation: WatchDictation) async throws {
        for _ in 0..<50 where dictation.phase != .sent && dictation.phase != .cancelled {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func quietAfterSpeechSendsTheWordsOnce() async throws {
        let dictation = WatchDictation()
        var sent: [String] = []
        let engine = ScriptedEngine([.speech(0.6), .speech(0.9)] + Array(repeating: .silence(0.1), count: 45))
        dictation.start(engine: engine) { sent.append($0) }
        try await settle(dictation)
        #expect(sent == ["Hello"])
        #expect(dictation.phase == .sent)
        #expect(dictation.levels.allSatisfy { $0 == 0 })          // the quiet ran the bars down to the idle motion
        #expect(dictation.failure == nil)
    }

    @Test func noSpeechEndsWithItsMessage() async throws {
        let dictation = WatchDictation()
        var sent = 0
        let engine = ScriptedEngine([.waiting(0.1), .noSpeech])
        dictation.start(engine: engine) { _ in sent += 1 }
        try await settle(dictation)
        #expect(sent == 0)
        #expect(dictation.failure == .noSpeech)
        #expect(engine.stopped == 1)                              // the recording is deleted
    }

    @Test func aRefusedMicrophoneAndSpeechToTextOffSayWhy() async throws {
        for failure in [WatchDictationFailure.microphoneOff, .speechToTextOff] {
            let dictation = WatchDictation()
            let engine = ScriptedEngine([.speech(0.5)])
            engine.prepareError = failure
            dictation.start(engine: engine) { _ in Issue.record("sent") }
            try await settle(dictation)
            #expect(dictation.failure == failure)
            dictation.dismissFailure()
            #expect(dictation.failure == nil)
        }
    }

    @Test func aFailedTranscriptionSendsNothing() async throws {
        let dictation = WatchDictation()
        let engine = ScriptedEngine([.speech(0.5)] + Array(repeating: .silence(0.1), count: 45), result: .failure(.speechToTextOff))
        dictation.start(engine: engine) { _ in Issue.record("sent") }
        try await settle(dictation)
        #expect(dictation.failure == .speechToTextOff)
        #expect(dictation.phase == .cancelled)
    }
}


/// A made-up talker, reading by reading (a tenth of a second each): deterministic, no microphone.
private struct Talker {
    private var state: UInt64 = 12345
    mutating func random() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 33) % 10_000) / 10_000
    }
    /// Syllables between `loud` and `soft` dB; every `dipEvery` readings a dip of one or two readings to `dip`.
    mutating func sentence(readings: Int, loud: Double, soft: Double, dip: Double, dipEvery: Int) -> [Double] {
        var out: [Double] = []
        var index = 0
        while out.count < readings {
            index += 1
            if index % dipEvery == 0 { out += Array(repeating: dip, count: 1 + index % 2) } else { out.append(loud + (soft - loud) * random()) }
        }
        return Array(out.prefix(readings))
    }
}

/// Speech that keeps going must not turn into "quiet": the take was sent by itself while the person still spoke.
@Suite("Watch silence detector on long speech") struct WatchSilenceLongSpeechTests {
    private struct Result {
        var longestSilence: TimeInterval = 0
        var sentAt: Int?
        var speech = 0
        var floor = 0.0
        var firstSpeech: Int?
    }

    private func play(_ levels: [Double]) -> Result {
        var detector = WatchSilenceDetector(), countdown = WatchSilenceCountdown(), result = Result()
        var run: TimeInterval = 0
        for (index, level) in levels.enumerated() {
            guard let event = detector.feed(decibels: level, seconds: 0.1) else { continue }
            countdown.apply(event)
            if case .silence(let seconds) = event, detector.heardSpeech {
                run += seconds
                result.longestSilence = max(result.longestSilence, run)
            } else { run = 0 }
            if case .speech = event { result.speech += 1; if result.firstSpeech == nil { result.firstSpeech = index } }
            if countdown.shouldSend, result.sentAt == nil { result.sentAt = index + 1 }
        }
        result.floor = detector.floor ?? 0
        return result
    }

    private let background = Array(repeating: -55.0, count: 5)

    /// The take that went out by itself: a soft talker, the short dips between syllables read as quiet, each one
    /// raised the floor a little, and 14 s in no syllable was 12 dB above it any more.
    @Test func aSoftTalkerIsNotSentWhileTalking() {
        var talker = Talker()
        let sentence = talker.sentence(readings: 300, loud: -34, soft: -40, dip: -46, dipEvery: 4)
        let result = play(background + sentence)
        #expect(result.sentAt == nil)
        #expect(result.longestSilence <= WatchSilenceDetector.hangover + 0.0001)
        #expect(result.floor <= -54)                            // the quiet level didn't creep up under the voice
    }

    @Test func twentySecondsOfVaryingSpeechNeverCountAsQuiet() {
        var talker = Talker()
        let sentence = talker.sentence(readings: 200, loud: -20, soft: -38, dip: -45, dipEvery: 6)
        let result = play(background + sentence)
        #expect(result.sentAt == nil)
        #expect(result.longestSilence <= WatchSilenceDetector.hangover + 0.0001)
        #expect(result.longestSilence == 0)                     // the dips (0.1–0.2 s) are inside the hangover
    }

    @Test func speechFromTheVeryFirstReadingIsHeardAndQuietAfterItSends() {
        var talker = Talker()
        let sentence = talker.sentence(readings: 30, loud: -20, soft: -28, dip: -45, dipEvery: 8)
        let tail = Array(repeating: -55.0, count: 40)
        let result = play(sentence + tail)
        #expect(result.firstSpeech == 1)                        // two readings in a row; the first alone waits
        // The last speech reading, the 0.3 s hangover, then 2.7 s of quiet: 3.0 s after the words, ±0.15 s.
        let afterWords = Double(result.sentAt! - sentence.count) / 10
        #expect(abs(afterWords - (WatchSilenceDetector.hangover + WatchSilenceCountdown.total)) <= 0.15)
    }

    @Test func aBreathOfHalfASecondFillsNothing() {
        var detector = WatchSilenceDetector(), countdown = WatchSilenceCountdown()
        let levels = background + Array(repeating: -24.0, count: 20) + Array(repeating: -55.0, count: 5) + Array(repeating: -24.0, count: 5)
        for level in levels { if let event = detector.feed(decibels: level, seconds: 0.1) { countdown.apply(event); if case .silence = event { #expect(countdown.progress == 0) } } }
        #expect(!countdown.shouldSend)
    }

    @Test func aKnockDuringTheQuietDoesNotResetIt() {
        var plain = Array(repeating: -24.0, count: 15) + Array(repeating: -55.0, count: 40)
        plain.insert(contentsOf: Array(repeating: -55.0, count: 5), at: 0)
        var knocked = plain
        knocked[5 + 15 + 12] = -12                              // one loud reading in the middle of the quiet
        #expect(play(plain).sentAt != nil)
        #expect(play(knocked).sentAt == play(plain).sentAt)
    }

    @Test func aFanFromTheStartIsNotSpeech() {
        let result = play(Array(repeating: -35.0, count: 70))
        #expect(result.speech == 0)
    }

    @Test func aLoudRoomDoesNotHideSpeech() {
        var talker = Talker()
        let room = (0..<40).map { _ in -38 + 6 * talker.random() }
        let words = Array(repeating: -20.0, count: 25)
        var detector = WatchSilenceDetector()
        let before = room.compactMap { detector.feed(decibels: $0, seconds: 0.1) }
        #expect(!before.contains { if case .speech = $0 { true } else { false } })
        let during = words.compactMap { detector.feed(decibels: $0, seconds: 0.1) }
        #expect(during.dropFirst().allSatisfy { if case .speech = $0 { true } else { false } })
        #expect(detector.heardSpeech)
    }

    @Test func missingReadingsAreNotQuiet() {
        var detector = WatchSilenceDetector()
        for level in background + Array(repeating: -24.0, count: 10) { _ = detector.feed(decibels: level, seconds: 0.1) }
        // A late timer: nothing is fed for a while, then speech goes on. No event in between, no ring.
        #expect(detector.feed(decibels: -26, seconds: 0.1) == .speech(WatchSilenceDetector.level(-26)))
    }
}

/// Levels a tenth of a second apart through the detector and the countdown, on a made-up clock.
private struct Take {
    var detector = WatchSilenceDetector()
    var countdown = WatchSilenceCountdown()
    var clock = Date(timeIntervalSince1970: 1_000)
    /// The ring's fill after each reading, by the clock; and when (reading number) the take would send.
    var rings: [Double] = []
    var sentAt: Int?
    private var readings = 0

    static let quiet = -55.0, talk = -22.0

    mutating func feed(_ levels: [Double]) {
        for level in levels {
            clock.addTimeInterval(0.1)
            readings += 1
            guard sentAt == nil, let event = detector.feed(decibels: level, seconds: 0.1) else { continue }
            countdown.apply(event, at: clock)
            rings.append(countdown.progress(at: clock))
            if countdown.shouldSend { sentAt = readings }
        }
    }
    /// Quiet or talk for this many seconds.
    mutating func quiet(_ seconds: Double) { feed(Array(repeating: Self.quiet, count: Int((seconds * 10).rounded()))) }
    mutating func talk(_ seconds: Double) { feed(Array(repeating: Self.talk, count: Int((seconds * 10).rounded()))) }
}

@Suite("Watch silence countdown") struct WatchSilenceCountdownTests {
    private func opening() -> Take {
        var take = Take()
        take.quiet(0.5)         // the room's level
        take.talk(1.2)
        take.quiet(WatchSilenceDetector.hangover)       // the hangover still counts as speech; the quiet starts after it
        take.rings = []
        return take
    }

    @Test func theTimingsAreAGraceThenTheRing() {
        #expect(WatchSilenceCountdown.grace == 0.7)
        #expect(WatchSilenceCountdown.fill == 2.0)
        #expect(abs(WatchSilenceCountdown.total - 2.7) < 0.0001)
        #expect(WatchSilenceCountdown.resetDuration == 0.2)
    }

    @Test func aBreathOfHalfASecondSendsNothingAndTheRingStaysEmpty() {
        var take = opening()
        take.quiet(0.5)         // a breath: inside the grace period
        #expect(take.rings.allSatisfy { $0 == 0 })
        take.talk(0.5)
        take.quiet(0.6)         // still inside the grace period
        #expect(take.sentAt == nil)
        #expect(take.rings.last == 0)
        #expect(!take.countdown.shouldSend)
    }

    @Test func twoPointSevenSecondsOfQuietSend() {
        var take = opening()
        take.quiet(2.6)
        #expect(take.sentAt == nil)
        take.quiet(0.1)
        #expect(take.sentAt != nil)
        #expect(abs(take.countdown.silence - 2.7) < 0.001)
        #expect(take.countdown.progress == 1)
    }

    @Test func theRingStartsAfterTheGraceAndFillsEvenly() {
        var take = opening()
        take.quiet(0.7)
        #expect(abs(take.rings.last ?? 1) < 0.001)                          // grace over, nothing filled yet
        take.quiet(1.0)
        #expect(abs((take.rings.last ?? 0) - 0.5) < 0.001)                  // (1.7 - 0.7) / 2.0
        take.quiet(1.0)
        #expect(take.rings.last == 1)
        let fills = take.rings.filter { $0 > 0 && $0 < 1 }
        #expect(zip(fills, fills.dropFirst()).allSatisfy { abs(($1 - $0) - 0.05) < 0.001 })   // 0.1 s / 2.0 s each
    }

    @Test func theRingRunsSmoothlyBetweenReadings() {
        var take = opening()
        take.quiet(1.5)
        let now = take.clock
        let samples = stride(from: 0.0, through: 0.1, by: 0.01).map { take.countdown.progress(at: now.addingTimeInterval($0)) }
        #expect(zip(samples, samples.dropFirst()).allSatisfy { $1 > $0 })    // a frame every 10 ms, always further
        #expect(abs(samples[10] - samples[0] - 0.05) < 0.001)
    }

    @Test func speechAtTwoSecondsEmptiesTheRingInAFifthOfASecond() {
        var take = opening()
        take.quiet(2.0)
        let before = take.countdown.progress(at: take.clock)
        #expect(abs(before - 0.65) < 0.001)                                 // (2.0 - 0.7) / 2.0
        take.talk(0.2)       // two readings: the first is a loud blip (quiet), the second makes it speech
        #expect(take.countdown.silence == 0)
        #expect(take.sentAt == nil)
        let start = take.countdown.progress(at: take.clock)
        #expect(abs(start - 0.75) < 0.001)                                   // (2.2 - 0.7) / 2.0: the fill it had: not a jump to zero
        #expect(abs(take.countdown.progress(at: take.clock.addingTimeInterval(0.1)) - 0.375) < 0.001)   // running back
        #expect(take.countdown.progress(at: take.clock.addingTimeInterval(0.2)) == 0)
        #expect(take.countdown.progress(at: take.clock.addingTimeInterval(0.5)) == 0)
    }

    @Test func aSingleTapDoesNotResetTheRing() {
        var take = opening()
        take.quiet(1.5)
        let before = take.rings.last ?? 0
        take.feed([-15])                                                    // one loud reading: a tap on the table
        #expect((take.rings.last ?? 0) > before)                            // the ring went on
        #expect(take.countdown.silence > 1.5)
        take.quiet(1.2)
        #expect(take.sentAt != nil)                                         // sent at 2.7 s all the same
        #expect(zip(take.rings, take.rings.dropFirst()).allSatisfy { $1 >= $0 })   // never emptied
    }

    @Test func twoLoudReadingsInARowAreSpeech() {
        var take = opening()
        take.quiet(2.0)
        take.feed([-15, -15])
        #expect(take.countdown.silence == 0)
    }

    @Test func aTapBeforeAnyWordIsNotAWord() {
        var take = Take()
        take.quiet(0.5)
        take.feed([-15])
        take.quiet(5)
        #expect(!take.detector.heardSpeech)
        #expect(take.sentAt == nil)
        #expect(take.rings.allSatisfy { $0 == 0 })
    }
}

/// Plays its events, then holds the take open (as a real microphone does) until it is stopped.
@MainActor private final class HoldingEngine: WatchDictationEngine {
    let script: [WatchDictationEvent]
    init(_ events: [WatchDictationEvent]) { script = events }
    func events() -> AsyncStream<WatchDictationEvent> {
        AsyncStream { continuation in
            for event in script { continuation.yield(event) }
            // not finished: the take goes on
        }
    }
    func transcribe() async throws -> String { "Hello" }
}

@Suite("Watch dictation without auto-send") @MainActor struct WatchDictationNoAutoSendTests {
    @Test func sixtySecondCapRetainsDraftAndOnlyExplicitSendDispatchesOnce() async throws {
        #expect(RecordingWatchDictationEngine.longest == 60)
        let dictation = WatchDictation()
        let engine = CountingEngine(Array(repeating: .speech(0.7), count: 600))
        var sent: [String] = []
        dictation.start(engine: engine, autoSend: false) { sent.append($0) }
        for _ in 0..<100 where dictation.phase != .review { try await Task.sleep(for: .milliseconds(10)) }
        #expect(dictation.phase == .review)
        #expect(dictation.draft == "Hello")
        #expect(engine.transcribed == 1)
        #expect(sent.isEmpty)
        #expect(!dictation.phase.showsComposer)
        dictation.finish()
        dictation.finish()
        #expect(sent == ["Hello"])
        #expect(dictation.draft == nil && dictation.phase == .sent)
    }

    @Test func cancellingCappedDraftDropsItWithoutSending() async throws {
        let dictation = WatchDictation()
        dictation.start(engine: CountingEngine(Array(repeating: .speech(0.7), count: 600)), autoSend: false) {
            _ in Issue.record("capped draft sent without explicit consent")
        }
        for _ in 0..<100 where dictation.phase != .review { try await Task.sleep(for: .milliseconds(10)) }
        #expect(dictation.draft == "Hello")
        dictation.cancel()
        dictation.finish()
        #expect(dictation.phase == .cancelled && dictation.draft == nil)
    }

    @Test func backWhileCappedTranscriptionIsInFlightRejectsLateWords() async throws {
        let dictation = WatchDictation()
        let engine = CountingEngine(Array(repeating: .speech(0.7), count: 600), delay: .milliseconds(300))
        dictation.start(engine: engine, autoSend: false) { _ in Issue.record("late capped words sent") }
        for _ in 0..<100 where dictation.phase != .transcribing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(dictation.phase == .transcribing)
        dictation.cancel()
        try await Task.sleep(for: .milliseconds(400))
        #expect(dictation.phase == .cancelled && dictation.draft == nil)
    }

    @Test func quietRunsTheBarsDownAndTheIdleWaveMoves() async throws {
        let dictation = WatchDictation()
        let engine = HoldingEngine([.speech(0.6), .speech(0.9), .silence(0.1), .silence(0.1)])
        dictation.start(engine: engine, autoSend: false) { _ in }
        try await Task.sleep(for: .milliseconds(200))
        #expect(dictation.levels.suffix(4) == [0.6, 0.9, 0, 0])
        dictation.cancel()
        // The idle swell: low, never flat, drifting with the clock; Reduce Motion rests.
        let a = (0..<15).map { WatchWaveform.idle(index: $0, time: 1, reduceMotion: false) }
        let b = (0..<15).map { WatchWaveform.idle(index: $0, time: 1.4, reduceMotion: false) }
        #expect(a != b)
        #expect((a + b).allSatisfy { $0 >= 0.04 && $0 <= 0.24 })
        #expect(WatchWaveform.idle(index: 3, time: 1, reduceMotion: true) == WatchWaveform.idle(index: 3, time: 9, reduceMotion: true))
    }

    @Test func quietNeverFillsTheRingOrSends() async throws {
        let dictation = WatchDictation()
        var sent: [String] = []
        let engine = HoldingEngine([.speech(0.6), .speech(0.8)] + Array(repeating: .silence(0.1), count: 60))
        dictation.start(engine: engine, autoSend: false) { sent.append($0) }
        try await Task.sleep(for: .milliseconds(300))
        #expect(sent.isEmpty)
        #expect(dictation.phase == .listening)                  // never .countingDown
        #expect(dictation.countdown.progress == 0)
        #expect(dictation.countdown.silence == 0)
        dictation.finish()                                       // Send
        try await Task.sleep(for: .milliseconds(200))
        #expect(sent == ["Hello"])
        #expect(dictation.phase == .sent)
    }

    @Test func cancellingSendsNothing() async throws {
        let dictation = WatchDictation()
        let engine = HoldingEngine([.speech(0.6)] + Array(repeating: .silence(0.1), count: 60))
        dictation.start(engine: engine, autoSend: false) { _ in Issue.record("sent") }
        try await Task.sleep(for: .milliseconds(100))
        dictation.cancel()
        #expect(dictation.phase == .cancelled)
    }

    @Test func withAutoSendTheSameQuietSends() async throws {
        let dictation = WatchDictation()
        var sent: [String] = []
        let engine = HoldingEngine([.speech(0.6), .speech(0.8)] + Array(repeating: .silence(0.1), count: 41))
        dictation.start(engine: engine) { sent.append($0) }
        try await Task.sleep(for: .milliseconds(400))
        #expect(sent == ["Hello"])
    }
}

/// Counts how often the take was ended, stopped and transcribed; the words arrive after `delay`.
@MainActor private final class CountingEngine: WatchDictationEngine {
    let script: [WatchDictationEvent]
    let delay: Duration
    private(set) var transcribed = 0
    private(set) var stopped = 0
    init(_ events: [WatchDictationEvent], delay: Duration = .zero) { script = events; self.delay = delay }
    func events() -> AsyncStream<WatchDictationEvent> {
        AsyncStream { continuation in
            for event in script { continuation.yield(event) }
            continuation.finish()
        }
    }
    func transcribe() async throws -> String {
        transcribed += 1
        try await Task.sleep(for: delay)
        return "Hello"
    }
    func stop() { stopped += 1 }
}

/// The end of a take must happen once, whatever comes in on top of it (the ring full twice, Send tapped as the quiet
/// ends, the chat closed while the words travel).
@Suite("Watch dictation ends once") @MainActor struct WatchDictationEndsOnceTests {
    private let quiet = Array(repeating: WatchDictationEvent.silence(0.1), count: 60)   // far more than the 2.7 s

    @Test func theRingFullTwiceSendsOnce() async throws {
        let dictation = WatchDictation()
        var sent: [String] = []
        let engine = CountingEngine([.speech(0.6), .speech(0.8)] + quiet)
        dictation.start(engine: engine) { sent.append($0) }
        try await Task.sleep(for: .milliseconds(300))
        dictation.finish(); dictation.finish()                  // Send tapped as the ring ends
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent == ["Hello"])
        #expect(engine.transcribed == 1)
        #expect(dictation.phase == .sent)
    }

    @Test func stoppingAfterTheEndDoesNothing() async throws {
        let dictation = WatchDictation()
        var sent: [String] = []
        let engine = CountingEngine([.speech(0.6), .speech(0.8)] + quiet)
        dictation.start(engine: engine) { sent.append($0) }
        try await Task.sleep(for: .milliseconds(300))
        dictation.cancel(); dictation.cancel()                  // the chat disappears after the words went
        dictation.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(sent == ["Hello"])
        #expect(engine.stopped == 0)                            // the engine was let go at the end; nothing stops it again
        #expect(engine.transcribed == 1)
    }

    @Test func closingTheChatWhileTheWordsTravelSendsNothing() async throws {
        let dictation = WatchDictation()
        let engine = CountingEngine([.speech(0.6), .speech(0.8)] + quiet, delay: .milliseconds(300))
        dictation.start(engine: engine) { _ in Issue.record("sent into a closed chat") }
        try await Task.sleep(for: .milliseconds(150))
        #expect(dictation.phase == .transcribing)
        dictation.cancel()                                      // onDisappear
        dictation.finish()                                      // a late tap
        try await Task.sleep(for: .milliseconds(500))
        #expect(dictation.phase == .cancelled)
        #expect(engine.stopped == 1)
        #expect(engine.transcribed == 1)
    }

    @Test func aNewTakeAfterTheEndIsItsOwn() async throws {
        let dictation = WatchDictation()
        var sent: [String] = []
        for _ in 0..<2 {
            dictation.start(engine: CountingEngine([.speech(0.6), .speech(0.8)] + quiet)) { sent.append($0) }
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(sent == ["Hello", "Hello"])
    }
}
