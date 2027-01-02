import AVFAudio
import Foundation
import Testing
@testable import HermesHQNative

@Suite("Talk audio startup", .serialized)
@MainActor
struct TalkAudioStartTests {
    @Test func aLateBufferCannotOpenTheReplacementListener() {
        let core = TalkCaptureCore { _ in }
        let old = TalkInputAttempt(core)
        let retry = TalkInputAttempt(core)
        let silence = [Int16](repeating: 0, count: 160)
        silence.withUnsafeBufferPointer(old.feed)
        #expect(old.ready)
        #expect(!retry.ready)
        silence.withUnsafeBufferPointer(retry.feed)
        #expect(retry.ready)
    }

    @Test(arguments: ["zh-Hans", "zh-Hant"]) func localizedInputErrors(script: String) throws {
        let url = try #require(Bundle.main.url(forResource: script, withExtension: "lproj"))
        let bundle = try #require(Bundle(url: url))
        func text(_ key: String) -> String { bundle.localizedString(forKey: key, value: nil, table: nil) }
        let audio = TalkInputAttempt.noAudio(text: text)
        let bad = TalkInputAttempt.badFormat(0, 2, text: text)
        #expect(audio.contains(script == "zh-Hans" ? "麦克风" : "麥克風"))
        #expect(bad.contains(script == "zh-Hans" ? "输入" : "輸入"))
        #expect(bad.contains("0.0 Hz") && bad.contains("2"))
        #expect(TalkInputAttempt.fallback(text: text) == (script == "zh-Hans" ? "音频操作失败。" : "音訊操作失敗。"))
    }

    /// A route change makes input usable, without another activation or another user tap.
    final class Session {
        var activations = 0
        var attempts = 0
        var changes = 0
        var rate = 0.0
        var channels = 0
        var sockets = 0
        func activate() { activations += 1 }
        func start() throws {
            #expect(activations == 1)
            attempts += 1
            guard rate > 0, channels > 0 else {
                throw TalkAudioStart.failure(1, "No usable microphone input format.")
            }
        }
        func routeChanged() {
            changes += 1
            rate = 16_000
            channels = 1
        }
    }

    @Test func invalidFormatBecomesValidAfterRouteChange() async throws {
        let session = Session()
        try await TalkAudioStart.run(activate: { session.activate() }, start: { try session.start() },
                                     settle: { session.routeChanged() })
        #expect(session.activations == 1)
        #expect(session.attempts == 2)
        #expect(session.changes == 1)
    }

    @Test func retryIsBoundedAndErrorHasDomainAndCodeEvenWithEmptyDescription() async throws {
        let session = Session()
        var settles = 0
        do {
            try await TalkAudioStart.run(activate: { session.activate() }, start: { try session.start() },
                                         settle: { settles += 1 })
            Issue.record("Invalid input must not become ready")
        } catch {
            let description = TalkEngineCapture.describe(error)
            #expect(description.contains("HQ.TalkAudioStart 1"))
            #expect(!description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        #expect(session.attempts == 3)
        #expect(session.activations == 1)
        #expect(settles == 2)
        let empty = NSError(domain: "Test.Audio", code: -50, userInfo: [NSLocalizedDescriptionKey: ""])
        #expect(TalkEngineCapture.describe(empty).contains("Test.Audio -50"))
    }

    @Test func activationFailureDoesNotCreateEngineOrRetry() async {
        var starts = 0, settles = 0
        do {
            try await TalkAudioStart.run(activate: { throw TalkAudioStart.failure(3, "Activation failed.") },
                                         start: { starts += 1 }, settle: { settles += 1 })
            Issue.record("Activation should fail")
        } catch {
            #expect(TalkEngineCapture.describe(error).contains("HQ.TalkAudioStart 3"))
        }
        #expect(starts == 0)
        #expect(settles == 0)
    }

    @Test func stoppedEngineOrSilentStartupRetriesBeforeOpeningListener() async throws {
        let session = Session()
        try await TalkAudioStart.run(activate: { session.activate() }, start: {
            session.attempts += 1
            if session.attempts < 3 { throw TalkAudioStart.failure(2, "No audio received.") }
        }, settle: {})
        #expect(session.attempts == 3)
        #expect(session.activations == 1)
    }

    @Test func busyOwnerDoesNotRetryEngineStartup() async {
        var starts = 0, settles = 0
        do {
            try await TalkAudioStart.run(activate: {}, start: {
                starts += 1
                throw TalkCaptureError.busy
            }, settle: { settles += 1 })
            Issue.record("A busy owner must keep ownership")
        } catch TalkCaptureError.busy {
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(starts == 1)
        #expect(settles == 0)
    }

    @Test func cancellationDoesNotRetryEngineStartup() async {
        var starts = 0, settles = 0
        do {
            try await TalkAudioStart.run(activate: {}, start: {
                starts += 1
                throw CancellationError()
            }, settle: { settles += 1 })
            Issue.record("Cancellation must end startup")
        } catch is CancellationError {
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(starts == 1)
        #expect(settles == 0)
    }

    final class Capture: TalkCaptureBase {
        let session: Session
        init(_ session: Session) { self.session = session; super.init(clock: TalkClock()) }
        override func prepare() async throws {
            try await TalkAudioStart.run(activate: { self.session.activate() }, start: { try self.session.start() },
                                         settle: {
                #expect(self.session.sockets == 0, "No transcription listener during route negotiation")
                self.session.routeChanged()
            })
        }
    }

    @Test func controllerOpensOnlyOneTranscriptionListenerAfterAutomaticRecovery() async throws {
        let session = Session()
        let talk = TalkController()
        talk.makeCapture = { _ in Capture(session) }
        talk.loadConfig = { _ in TalkConfig() }
        talk.speaker = FakeSpeaker()
        talk.isOnScreen = { true }
        talk.holdsLeases = false
        let socket = ScriptedWordsSocket()
        let link = GatewayWordsLink(key: "synthetic-start") {
            await MainActor.run { session.sockets += 1 }
            return socket
        }
        talk.makeWords = { onText in GatewayLiveWords(link: link, onText: onText) }
        let chat = FakeTalkChat()
        talk.setFront(chat, onScreen: true)
        talk.start(in: chat, name: "Test")
        #expect(await waitUntil { talk.view?.phase == .listening })
        #expect(session.activations == 1)
        #expect(session.attempts == 2)
        #expect(await waitUntil { session.sockets == 1 })
        talk.end()
        await talk.resetForTests()
        #expect(socket.closed)
    }

}
