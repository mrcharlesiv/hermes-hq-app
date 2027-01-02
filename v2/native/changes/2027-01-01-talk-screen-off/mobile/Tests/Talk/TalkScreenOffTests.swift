// A Talk reply is spoken with the screen off. A display link does not fire then, which is what the `.manual` chats here
// stand in for: nothing is delivered from the screen unless a test calls `fire()`. Only a phone shows the rest.

import Foundation
import Testing
import UIKit
@testable import HermesHQNative

@Suite("Talk with the screen off", .serialized)
@MainActor
struct TalkScreenOffTests {
    private let center = NotificationCenter()
    private func leave() { center.post(name: UIApplication.didEnterBackgroundNotification, object: nil) }
    private func comeBack() { center.post(name: UIApplication.willEnterForegroundNotification, object: nil) }

    /// A real chat in a conversation that has started listening and will hear one request.
    private func talking() async throws -> (ChatHarness, TalkController, FakeSpeaker) {
        AudioSessionCoordinator.shared.reset()
        KeepAwake.reset()
        FixtureTalkCapture.script = TalkFixtureStep.parse("say:0.5;hold")
        FixtureTalkCapture.permission = "granted"
        FixtureTalkCapture.startDelay = 0.02
        let h = try ChatHarness()
        try h.setPage("24", "perf-page-latest-24.json")
        let s = h.make()
        #expect(await h.open())
        h.client.onCall { method, _ in method == "prompt.submit" ? ["status": "streaming"] : [:] }
        let talk = TalkController(), speaker = FakeSpeaker()
        var config = TalkConfig()
        config.silenceMs = 300
        talk.makeCapture = { FixtureTalkCapture(clock: $0) }
        talk.speaker = speaker
        talk.loadConfig = { [config] _ in config }
        talk.transcribe = { _, _ in .success("What is the plan") }
        talk.holdsLeases = false
        talk.isOnScreen = { true }
        talk.speaksReplies = { true }
        talk.start(in: s, name: "Ivy")
        #expect(s.ticker.away != nil, "Talk asks for deliveries with the screen off")
        // The same, on a center of its own: the app under test stays on screen.
        s.ticker.deliverAway(false)
        s.ticker.deliverAway(true, center: center)
        #expect(await waitUntil { talk.view?.phase == .listening })
        return (h, talk, speaker)
    }

    private func heard(_ h: ChatHarness) async {
        #expect(await waitUntil(timeout: .seconds(6)) { h.client.calls("prompt.submit").count == 1 })
    }

    @Test func aReplyIsSpokenWhileTheScreenIsOff() async throws {
        let (h, talk, speaker) = try await talking()
        let s = h.session!
        leave()
        await heard(h)
        h.changes = []
        h.client.emit(frame: h.event("message.start"))
        h.client.emit(frame: h.event("message.delta", ["text": "Here is"]))
        #expect(await waitUntil { speaker.sessions.count == 1 }, "the reply's first words start the speech")
        h.client.emit(frame: h.event("message.complete", ["text": "Here is the plan.", "status": "complete"]))
        #expect(await waitUntil { speaker.sessions.first?.finished == true })
        #expect(speaker.sessions.first?.appended.last == "Here is the plan.")
        #expect(h.changes.isEmpty, "nothing is drawn with the screen off")
        comeBack()
        #expect(s.ticker.isScheduled, "what the screen missed waits for the display link")
        s.ticker.fire()
        #expect(!h.changes.isEmpty)
        await talk.resetForTests()
        #expect(s.ticker.away == nil)
    }

    /// The reported fault: with no display link and no timer the reply waits. Leaving the screen then hands it over.
    @Test func aReplyAlreadyWaitingForTheScreenIsSpokenOnceTheAppLeavesIt() async throws {
        let (h, talk, speaker) = try await talking()
        await heard(h)
        h.client.emit(frame: h.event("message.start"))
        h.client.emit(frame: h.event("message.delta", ["text": "Here is the plan."]))
        #expect(await waitUntil { h.session.ticker.isScheduled })
        try await Task.sleep(for: .milliseconds(500))
        #expect(speaker.sessions.isEmpty, "on screen only the display link delivers")
        leave()
        #expect(await waitUntil { speaker.sessions.count == 1 })
        await talk.resetForTests()
    }

    // MARK: The timer

    @Test func changesInTheBackgroundGoOutTogetherAndOnlyWhenThereAreSome() async throws {
        var fired = 0
        let ticker = FrameTicker(mode: .manual) { fired += 1 }
        ticker.deliverAway(true, center: center)
        leave()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fired == 0, "no timer runs without a change")
        for _ in 0..<20 { ticker.schedule() }
        #expect(await waitUntil { fired > 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(fired == 1)
    }

    @Test func comingBackOrEndingTalkLeavesTheRestToTheScreen() async throws {
        var fired = 0
        let ticker = FrameTicker(mode: .manual) { fired += 1 }
        let ends: [@MainActor () -> Void] = [{ comeBack() }, { ticker.deliverAway(false) }]
        for end in ends {
            ticker.deliverAway(true, center: center)
            leave()
            ticker.schedule()
            end()
            try await Task.sleep(for: .milliseconds(200))
            #expect(fired == 0 && ticker.isScheduled)
            ticker.fire()
            #expect(fired == 1)
            fired = 0
        }
    }

    @Test func aChatThatIsGoneStaysQuietInTheBackground() async throws {
        var fired = 0
        let ticker = FrameTicker(mode: .manual) { fired += 1 }
        ticker.deliverAway(true, center: center)
        leave()
        ticker.schedule()
        ticker.invalidate()
        ticker.schedule()
        try await Task.sleep(for: .milliseconds(200))
        #expect(fired == 0)
    }

    /// The real link, on a simulator whose screen is on: streaming is as it was, with Talk listening or not.
    @Test func onScreenTheDisplayLinkStillDelivers() async throws {
        for talk in [false, true] {
            var fired = 0
            let ticker = FrameTicker(mode: .displayLink) { fired += 1 }
            ticker.deliverAway(talk, center: center)
            ticker.schedule()
            #expect(await waitUntil { fired == 1 })
            ticker.invalidate()
        }
    }
}
