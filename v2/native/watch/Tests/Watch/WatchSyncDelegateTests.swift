// [watch] #1149: WatchConnectivity calls the iPhone's delegate on its own queue, and a request that is never answered
// leaves the watch waiting (until its limit), one answered twice is a second resume of the watch's continuation. Every
// branch of `didReceiveMessage(_:replyHandler:)` must answer exactly once; the variant without a reply handler answers
// nothing and must not crash. Made-up data.

import Foundation
import ObjectiveC
import Testing
import WatchConnectivity
@testable import HermesHQNative

/// What the reply handler was given, from whichever queue called it.
private final class Replies: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [[String: Any]] = []
    func add(_ value: [String: Any]) { lock.withLock { items.append(value) } }
    var all: [[String: Any]] { lock.withLock { items } }
    var count: Int { lock.withLock { items.count } }
}

/// `WCSession.init` is unavailable (the system owns the one session), so a session for the delegate's first parameter is
/// allocated by the runtime, as in the watch's tests. The delegate does not use it.
private final class StandInSession: WCSession {
    static func make() -> StandInSession {
        unsafeDowncast(class_createInstance(StandInSession.self, 0) as AnyObject, to: StandInSession.self)
    }
}

@Suite("The iPhone answers each watch message once") @MainActor struct WatchSyncDelegateTests {
    /// The message goes in; the answers are counted once things have settled (a second answer would come soon after the first).
    private func ask(_ message: [String: Any], expecting expected: Int = 1) async -> [[String: Any]] {
        let replies = Replies()
        let session = StandInSession.make()
        WatchSync.shared.session(session, didReceiveMessage: message, replyHandler: { replies.add($0) })
        for _ in 0..<300 where replies.count < expected { try? await Task.sleep(for: .milliseconds(10)) }
        try? await Task.sleep(for: .milliseconds(200))
        return replies.all
    }

    /// The relay sends nothing real: the closure stands in for the Ask Bot shortcut's send.
    private func stubbingSend(_ send: @escaping @MainActor (WatchRelayMessage) async throws -> Void = { _ in },
                              _ body: () async -> Void) async {
        let sync = WatchSync.shared
        let before = sync.sendRelayed
        sync.sendRelayed = send
        await body()
        sync.sendRelayed = before
    }

    @Test func aHandoffRequestIsAnsweredOnceWithAHandoff() async {
        let answers = await ask(WatchHandoffRequest.message)
        #expect(answers.count == 1)
        #expect(answers.first.flatMap(WatchHandoffRequest.handoff(in:)) != nil)
    }

    @Test func aFaceRequestIsAnsweredOnceAndMakesTheIPhoneSendTheFacesAgain() async {
        let gateway = "parked-\(UUID().uuidString)"
        let ask = [WatchFaceRequest(gateway: gateway, profile: "otto", faceKey: "k")]
        let key = WatchFaceLedger.key(gateway: gateway, profile: "otto")
        WatchSync.shared.faces.queued(key, faceKey: "k")
        #expect(!WatchSync.shared.faces.isDue(key, faceKey: "k"))
        let answers = await self.ask(WatchFaceRequest.message(ask) ?? [:])
        #expect(answers.count == 1 && answers[0]["error"] == nil)
        #expect(WatchSync.shared.faces.isDue(key, faceKey: "k"))
    }

    @Test func aSettingsRequestIsAnsweredOnce() async {
        // A bot the iPhone's roster doesn't have: it says so, and does not touch a gateway.
        let answers = await ask(WatchRelaySettings(profile: "nobody-\(UUID().uuidString)", name: "Nobody").dictionary)
        #expect(answers.count == 1 && (answers[0]["error"] as? String)?.hasPrefix("Open HQ") == true)
    }

    @Test func aSettingsRequestForAnotherGatewayIsAnsweredOnce() async {
        // The iPhone's current gateway is unknown to the test, so any named gateway that differs is refused or the bot is
        // unknown: either way exactly one answer with an error.
        let answers = await ask(WatchRelaySettings(profile: "otto", name: "Otto", gateway: "tail-other-\(UUID().uuidString)").dictionary)
        #expect(answers.count == 1 && answers[0]["error"] is String)
    }

    @Test func aRelayedMessageIsSentAndAnsweredOnce() async {
        var sent: [String] = []
        await stubbingSend({ sent.append($0.text) }) {
            let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hello", id: "delegate-\(UUID().uuidString)")
            let answers = await ask(message.dictionary)
            #expect(sent == ["Hello"] && answers.count == 1 && answers[0]["ok"] as? Bool == true)
        }
    }

    @Test func aRelayedMessageThatFailsOrIsUnconfirmedIsAnsweredOnce() async {
        await stubbingSend({ _ in throw ShareFailure.noRoster }) {
            let answers = await ask(WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: "delegate-\(UUID().uuidString)").dictionary)
            #expect(answers.count == 1 && (answers[0]["error"] as? String)?.hasPrefix("Not sent") == true)
        }
        await stubbingSend({ _ in throw ShareFailure.unconfirmed }) {
            let answers = await ask(WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: "delegate-\(UUID().uuidString)").dictionary)
            #expect(answers.count == 1 && answers[0]["error"] as? String == WatchRelayMessage.unconfirmed)
        }
    }

    @Test func theSameRelayedIdArrivingTwiceIsAnsweredTwiceAndSentOnce() async {
        var sends = 0
        await stubbingSend({ _ in sends += 1 }) {
            let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hello", id: "delegate-\(UUID().uuidString)")
            let first = await ask(message.dictionary)
            let second = await ask(message.dictionary)
            #expect(sends == 1 && first.count == 1 && second.count == 1)
        }
    }

    @Test func anUnknownMessageIsAnsweredOnceWithARefusal() async {
        for message in [[:], ["watchRelay": "something-new"], ["profile": "otto", "text": "no kind"], ["watchRelay": "send", "profile": "otto", "text": "  "]] as [[String: Any]] {
            let answers = await ask(message)
            #expect(answers.count == 1 && answers[0]["error"] is String)
        }
    }

    @Test func aFaceRequestWithoutAReplyHandlerIsReadAndNothingElseIsDone() async {
        let gateway = "parked-\(UUID().uuidString)"
        let ask = [WatchFaceRequest(gateway: gateway, profile: "otto", faceKey: "k")]
        let key = WatchFaceLedger.key(gateway: gateway, profile: "otto")
        WatchSync.shared.faces.queued(key, faceKey: "k")
        let session = StandInSession.make()
        WatchSync.shared.session(session, didReceiveMessage: WatchFaceRequest.message(ask) ?? [:])
        for _ in 0..<300 where !WatchSync.shared.faces.isDue(key, faceKey: "k") { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(WatchSync.shared.faces.isDue(key, faceKey: "k"))
        // Anything else without a reply handler has nobody to answer and nothing to do: it must not crash or send.
        var sends = 0
        await stubbingSend({ _ in sends += 1 }) {
            let relay = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hello", id: "delegate-\(UUID().uuidString)")
            WatchSync.shared.session(session, didReceiveMessage: relay.dictionary)
            WatchSync.shared.session(session, didReceiveMessage: WatchHandoffRequest.message)
            WatchSync.shared.session(session, didReceiveMessage: [:])
            try? await Task.sleep(for: .milliseconds(200))
        }
        #expect(sends == 0)
    }
}
