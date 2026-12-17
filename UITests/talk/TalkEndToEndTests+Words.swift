// Talk with Words From set to Hermes (docs/spec/3x-talk.md §4.1.1, docs/spec/3x-live-words.md §2.3): the gateway hears the
// take as it is said (`transcribe-stream?purpose=conversation`), its words are the turn, and the upload is never made.

import XCTest

extension TalkEndToEndTests {
    @MainActor func testE41_TalkHearsTheTakeFromHermesWhileItIsSaid() throws {
        let said = "What is the plan for today"
        try account.control("/__fixture/voice", ["transcript": "text from the upload", "wordsMode": "ok", "wordsScript": said, "wordsPace": 0.2,
                                                   // stt.streaming stays off: Talk's own switch is voice.streaming_stt (auto)
                                                   "voiceConfig": ["stt": ["provider": "xai", "streaming": false]]])
        try account.control("/__fixture/plan", ["plans": [["replyDelay": 0.5, "replyText": "Here is the plan."]]])
        let app = launch(["-hq.voice.liveWordsSource", "hermes"], script: "say:2.5")
        openChat(app, "ivy")
        talk(app).tap()
        XCTAssertTrue(dockTitle(app).waitForExistence(timeout: 8))
        XCTAssertTrue(waitUntil(timeout: 40) { self.prompts().count == 1 }, "the turn went out (\(prompts().count) prompts)")
        XCTAssertEqual(prompts().first?["text"] as? String, said, "Hermes' live words are the turn")
        XCTAssertEqual(ledger("transcribes").count, 0, "no upload: the words were ready when the take ended")
        let streams = ledger("wordStreams")
        XCTAssertEqual(streams.count, 1, "one live socket for the take")
        XCTAssertEqual(streams.first?["purpose"] as? String, "conversation", "asked for as a conversation")
        XCTAssertEqual(streams.first?["eos"] as? Bool, true)
        shot(app, "E41-words-from-hermes")
    }

    /// Hermes has no live speech to text for the provider: the take is uploaded and transcribed, as before.
    @MainActor func testE41b_WhenHermesCannotHearLiveTheTakeIsUploaded() throws {
        try account.control("/__fixture/voice", ["transcript": "text from the upload", "wordsMode": "none",
                                                   "voiceConfig": ["stt": ["provider": "xai"]]])
        try account.control("/__fixture/plan", ["plans": [["replyDelay": 0.5, "replyText": "Here is the plan."]]])
        let app = launch(["-hq.voice.liveWordsSource", "hermes"], script: "say:2")
        openChat(app, "ivy")
        talk(app).tap()
        XCTAssertTrue(waitUntil(timeout: 40) { self.prompts().count == 1 }, "the turn went out (\(prompts().count) prompts)")
        XCTAssertEqual(prompts().first?["text"] as? String, "text from the upload", "the upload's transcription is the turn")
        XCTAssertEqual(ledger("transcribes").count, 1)
        XCTAssertEqual(ledger("wordStreams").first?["purpose"] as? String, "conversation")
    }

    /// A provider that runs on the computer has no live wire: the settings say so, nothing is dialled, the take is uploaded.
    @MainActor func testE41c_AProviderOnTheComputerIsNeverDialled() throws {
        try account.control("/__fixture/voice", ["transcript": "text from the upload", "voiceConfig": ["stt": ["provider": "local"]]])
        try account.control("/__fixture/plan", ["plans": [["replyDelay": 0.5, "replyText": "Here is the plan."]]])
        let app = launch(["-hq.voice.liveWordsSource", "hermes"], script: "say:2")
        openChat(app, "ivy")
        talk(app).tap()
        XCTAssertTrue(waitUntil(timeout: 40) { self.prompts().count == 1 }, "the turn went out (\(prompts().count) prompts)")
        XCTAssertEqual(prompts().first?["text"] as? String, "text from the upload")
        XCTAssertEqual(ledger("transcribes").count, 1)
        XCTAssertEqual(ledger("wordStreams").count, 0, "nothing was dialled")
    }
}
