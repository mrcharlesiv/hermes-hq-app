// The speech socket is made ready when a turn is sent (docs/spec/3x-talk.md §4.4, #729), so the reply's first words
// find it open. The socket here is one that never connects: what is checked is when it is made, who uses it, and when
// it is let go, not what the gateway says on it.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Talk prepared speech", .serialized)
@MainActor
struct TalkPreparedSpeechTests {
    @MainActor final class Dials {
        private(set) var profiles: [String?] = []
        func socket(_ profile: String?) -> URLSessionWebSocketTask {
            profiles.append(profile)
            return URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:9/never")!)
        }
    }

    private func rig(choice: PhoneVoiceChoice = .computer) -> (TalkSpeaker, FixtureSpeechOutput, Dials, VoiceFakeClient) {
        let output = FixtureSpeechOutput()
        let speaker = TalkSpeaker(output: output)
        let dials = Dials()
        speaker.connect = { _, profile in dials.socket(profile) }
        speaker.choice = { choice }
        speaker.fallback = PhoneVoiceFallback(now: { Date() })
        return (speaker, output, dials, VoiceFakeClient())
    }

    @Test func theSocketAndTheSpeakerAreMadeReadyWhenTheTurnIsSent() async throws {
        let (speaker, output, dials, client) = rig()
        speaker.prepare(profile: "ivy", client: client, host: nil)
        #expect(await waitUntil { dials.profiles.count == 1 }, "dialled at send, before any reply text")
        #expect(dials.profiles == ["ivy"])
        #expect(speaker.prepared != nil)
        #expect(await waitUntil { output.prepared == 1 }, "the output was told to get ready for 24 kHz speech")
        #expect(speaker.opened == 0, "no reply session yet")
        speaker.cancelPrepared()
    }

    @Test func theRepliesSessionUsesThePreparedSocketInsteadOfDialling() async throws {
        let (speaker, _, dials, client) = rig()
        speaker.prepare(profile: "ivy", client: client, host: nil)
        #expect(await waitUntil { dials.profiles.count == 1 })
        _ = speaker.open(messageId: "m1", profile: "ivy", client: client, owner: .conversation, host: nil)
        #expect(speaker.preparedUsed == 1)
        #expect(speaker.prepared == nil, "it is used up")
        try await Task.sleep(for: .milliseconds(150))
        #expect(dials.profiles.count == 1, "one dial for the whole turn")
        speaker.stop()
    }

    @Test func aReplyWithNothingPreparedDialsForItself() async throws {
        let (speaker, _, dials, client) = rig()
        _ = speaker.open(messageId: "m1", profile: "ivy", client: client, owner: .conversation, host: nil)
        #expect(await waitUntil { dials.profiles.count == 1 })
        #expect(speaker.preparedUsed == 0)
        speaker.stop()
    }

    @Test func preparingAgainForTheSameBotKeepsTheOpenSocket() async throws {
        let (speaker, _, dials, client) = rig()
        speaker.prepare(profile: "ivy", client: client, host: nil)
        speaker.prepare(profile: "ivy", client: client, host: nil)
        #expect(await waitUntil { dials.profiles.count == 1 })
        #expect(speaker.prepares == 1)
        speaker.cancelPrepared()
    }

    @Test func aSocketForAnotherBotIsLetGoAndNeverUsed() async throws {
        let (speaker, _, dials, client) = rig()
        speaker.prepare(profile: "ivy", client: client, host: nil)
        #expect(await waitUntil { dials.profiles.count == 1 })
        _ = speaker.open(messageId: "m1", profile: "wren", client: client, owner: .conversation, host: nil)
        #expect(speaker.preparedUsed == 0, "ivy's socket is not wren's")
        #expect(await waitUntil { dials.profiles.count == 2 })
        #expect(dials.profiles == ["ivy", "wren"])
        speaker.stop()
    }

    @Test func aSocketNobodyUsedClosesByItself() async throws {
        let (speaker, _, _, client) = rig()
        speaker.preparedLifetime = 0.1
        speaker.prepare(profile: "ivy", client: client, host: nil)
        #expect(speaker.prepared != nil)
        #expect(await waitUntil(timeout: .seconds(3)) { speaker.prepared == nil }, "closed after its lifetime")
    }

    @Test func nothingIsPreparedForTheIPhonesVoiceOrWhileSomethingSpeaks() async throws {
        let (phone, _, phoneDials, client) = rig(choice: .phone)
        phone.prepare(profile: "ivy", client: client, host: nil)
        #expect(phone.prepared == nil && phone.prepares == 0, "the iPhone's voice never asks the computer")
        #expect(phoneDials.profiles.isEmpty)

        let (speaker, _, _, other) = rig()
        _ = speaker.open(messageId: "m1", profile: "ivy", client: other, owner: .conversation, host: nil)
        speaker.prepare(profile: "ivy", client: other, host: nil)
        #expect(speaker.prepares == 0, "a reply is still being said: its own socket is the one")
        speaker.stop()
    }

    @Test func aFailingVoiceIsNotPreparedEither() async throws {
        let (speaker, _, dials, client) = rig()
        let key = PhoneVoiceFallback.key(account: client.account.id, profile: "ivy")
        speaker.fallback.remember(key)
        speaker.prepare(profile: "ivy", client: client, host: nil)
        #expect(speaker.prepares == 0)
        #expect(dials.profiles.isEmpty)
    }

    @Test func readAloudLetsGoOfWhatWasPreparedForAConversation() async throws {
        let (speaker, _, dials, client) = rig()
        speaker.prepare(profile: "ivy", client: client, host: nil)
        #expect(await waitUntil { dials.profiles.count == 1 })
        _ = speaker.open(messageId: "m9", profile: "ivy", client: client, owner: .readAloud, host: nil)
        #expect(speaker.prepared == nil)
        #expect(speaker.preparedUsed == 0, "Read Aloud connects as it always did")
        speaker.stop()
    }
}
