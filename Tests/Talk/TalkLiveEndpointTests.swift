// The words steer when a Talk take ends (docs/spec/3x-talk.md §4.1.1): the controller hands the capture a new quiet window each
// time the live words change, and leaves the fixed one alone when there are no words or the person set one on Hermes.

import Foundation
import Testing
@testable import HermesHQNative

/// The stand-in microphone, remembering each quiet window it was told.
@MainActor final class SilenceSpyCapture: FixtureTalkCapture {
    private(set) var holds: [Int] = []
    override func setTakeSilence(ms: Int) {
        holds.append(ms)
        super.setTakeSilence(ms: ms)
    }
}

@Suite("Talk live endpoint", .serialized)
@MainActor
struct TalkLiveEndpointTests {
    private func run(words: String?, speech: String = "say:0.9;hold", silence: Int? = nil, wait: Bool = true) async throws -> (holds: [Int], sent: String?) {
        AudioSessionCoordinator.shared.reset()
        KeepAwake.reset()
        FixtureTalkCapture.script = TalkFixtureStep.parse(speech)
        FixtureTalkCapture.permission = "granted"
        FixtureTalkCapture.startDelay = 0.02
        let talk = TalkController()
        var config = TalkConfig()
        if let silence {
            config.silenceMs = silence
            config.silenceIsSet = true
        }
        var spy: SilenceSpyCapture?
        talk.makeCapture = { clock in
            let made = SilenceSpyCapture(clock: clock)
            spy = made
            return made
        }
        talk.speaker = FakeSpeaker()
        talk.loadConfig = { _ in config }
        talk.transcribe = { _, _ in .success("from the gateway") }
        talk.makeWords = { onText in words.map { ScriptedLiveWords(script: $0, onText: onText) } }
        talk.holdsLeases = false
        talk.isOnScreen = { true }
        talk.speaksReplies = { true }
        let chat = FakeTalkChat()
        talk.setFront(chat, onScreen: true)
        talk.start(in: chat, name: "Ivy")
        if wait { _ = await waitUntil(timeout: .seconds(8)) { chat.sent.count == 1 } }
        let seen = (holds: spy?.holds ?? [], sent: chat.sent.first?.text)
        talk.end()
        _ = await waitUntil { !talk.isLive }
        await talk.resetForTests()
        return seen
    }

    @Test func englishWordsThatSoundFinishedShortenTheWindowAndATrailingWordLengthensIt() async throws {
        let seen = try await run(words: "Tell me about the weather today")
        // "Tell" opens a command (600), "…about" and "…the" trail off (1,400), "…weather" and "…today" read as finished (600).
        #expect(seen.holds == [600, 1_400, 600], "\(seen.holds)")
        #expect(seen.sent == "Tell me about the weather today")
    }

    @Test func polishWordsDoTheSame() async throws {
        let seen = try await run(words: "Sprawdź mój kalendarz na jutro")
        #expect(seen.holds.contains(1_400), "…na ends the thought for now: \(seen.holds)")
        #expect(seen.holds.last == 600, "\(seen.holds)")
        #expect(seen.sent == "Sprawdź mój kalendarz na jutro")
    }

    @Test func wordsThatTrailOffAtTheEndKeepTheLongWindow() async throws {
        let seen = try await run(words: "Sprawdź mój kalendarz i")
        #expect(seen.holds.last == 1_400, "\(seen.holds)")
        #expect(seen.sent == "Sprawdź mój kalendarz i", "it still ends, after the long window")
    }

    @Test func noWordsLeaveTheFixedWindowAndTheGatewayTranscribes() async throws {
        let seen = try await run(words: nil)
        #expect(seen.holds.isEmpty, "nothing heard the take: the 1.25 s window is never touched")
        #expect(seen.sent == "from the gateway")
    }

    @Test func aWindowSetOnHermesIsNeverShortenedByTheWords() async throws {
        let seen = try await run(words: "What is the time now", silence: 700)
        #expect(seen.holds.isEmpty, "\(seen.holds)")
        #expect(seen.sent == "What is the time now")
    }
}

@Suite("Talk capture silence")
struct TalkCaptureSilenceTests {
    private func take(silenceMs: Int, changeTo: Int?, afterQuietBuffers: Int) -> Int {
        let ended = Locked(0)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("talk-silence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let core = TalkCaptureCore(folder: folder, delivery: nil) { event in
            if case .takeEnded = event { ended.set(1) }
        }
        core.beginTake(silenceMs: silenceMs)
        let speech = [Int16](repeating: 8_000, count: 341), quiet = [Int16](repeating: 0, count: 341)
        for _ in 0..<47 { speech.withUnsafeBufferPointer { core.feed($0) } }
        var buffers = 0
        while ended.value == 0, buffers < 300 {
            if buffers == afterQuietBuffers, let changeTo { core.setTakeSilence(ms: changeTo) }
            quiet.withUnsafeBufferPointer { core.feed($0) }
            buffers += 1
        }
        return buffers
    }

    @Test func aShorterWindowEndsTheTakeSoonerAndALongerOneLater() {
        let fixed = take(silenceMs: 1_250, changeTo: nil, afterQuietBuffers: 0)       // 21.3 ms a buffer: about 59
        let shorter = take(silenceMs: 1_250, changeTo: 600, afterQuietBuffers: 5)
        let longer = take(silenceMs: 600, changeTo: 1_400, afterQuietBuffers: 5)
        #expect((57...61).contains(fixed), "\(fixed)")
        #expect((28...30).contains(shorter), "600 ms is about 29 buffers: \(shorter)")
        #expect((66...67).contains(longer), "1,400 ms is about 66 buffers: \(longer)")
    }

    @Test func aWindowAlreadyPassedEndsTheTakeAtOnce() {
        let ended = take(silenceMs: 1_250, changeTo: 300, afterQuietBuffers: 40)
        #expect(ended == 41, "\(ended)")
    }

    @Test func noOpenTakeIgnoresIt() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("talk-silence-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let core = TalkCaptureCore(folder: folder, delivery: nil) { _ in }
        core.setTakeSilence(ms: 600)
        #expect(!core.isTakeOpen)
    }
}
