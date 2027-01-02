import Foundation
import Testing
import WatchConnectivity
@testable import HermesWatch

// #1149: WatchConnectivity calls a reply or error handler on its own queue (`NSOperationQueue`, QoS utility, voucher
// `wcd`). A closure written in a @MainActor context (this target's default) is @MainActor, and Swift 6 checks that when the
// closure runs: called from that queue it traps (SIGTRAP in dispatch_assert_queue). That killed the watch app on a real
// watch right after its first ask for a handoff. The simulator never shows it: an unpaired WCSession never answers.
// `FakeSession` answers like the real one: on a queue of its own, with the handlers the code under test gave it. Made-up
// data only.

/// What a test carries across queues: a value that is used on one queue at a time.
private nonisolated struct Carried<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

private nonisolated final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String] = []
    func add(_ item: String) { lock.withLock { items.append(item) } }
    var all: [String] { lock.withLock { items } }
}

/// A `WCSession` that answers `sendMessage` from an OperationQueue at utility QoS, as WatchConnectivity does, and waits
/// until the handlers have returned, so a test sees what they did. `failure` and `reply` both set: both are called, the
/// failure first (a misbehaving session). `asynchronous` answers without waiting (the caller may not have started to wait
/// yet, or have given up); `hold` keeps the handlers and answers only when the test says (`deliverHeld`), as a session
/// whose answer comes after the watch stopped waiting.
private nonisolated final class FakeSession: WCSession, @unchecked Sendable {
    /// The runtime allocates the object with zeroed memory and runs no initializer, so the only stored property is an
    /// optional reference (zero is nil); everything else lives in the `State` it points to.
    final class State: @unchecked Sendable {
        var reply: [String: Any]?
        var failure: Error?
        var sent: [[String: Any]] = []
        var asynchronous = false
        var hold = false
        var heldReply: Carried<(([String: Any]) -> Void)?>?
        var heldError: Carried<((Error) -> Void)?>?
    }
    nonisolated(unsafe) private var state: State?
    var sent: [[String: Any]] { state?.sent ?? [] }

    /// `WCSession.init` is unavailable (the system owns the one session), so the fake is allocated by the runtime.
    static func make(reply: [String: Any]? = nil, failure: Error? = nil, asynchronous: Bool = false, hold: Bool = false) -> FakeSession {
        let session = unsafeDowncast(class_createInstance(FakeSession.self, 0) as AnyObject, to: FakeSession.self)
        let state = State()
        state.reply = reply
        state.failure = failure
        state.asynchronous = asynchronous
        state.hold = hold
        session.state = state
        return session
    }

    override func sendMessage(_ message: [String: Any], replyHandler: (([String: Any]) -> Void)?, errorHandler: ((any Error) -> Void)? = nil) {
        state?.sent.append(message)
        if state?.hold == true {
            state?.heldReply = Carried(replyHandler)
            state?.heldError = Carried(errorHandler)
            return
        }
        Self.answer(reply: Carried(state?.reply), failure: Carried(state?.failure), replyHandler: Carried(replyHandler), errorHandler: Carried(errorHandler),
                    wait: state?.asynchronous != true)
    }

    /// Answers a held message now, on WatchConnectivity's queue (after the caller gave up, for instance).
    func deliverHeld(reply: [String: Any]? = nil, failure: Error? = nil) {
        Self.answer(reply: Carried(reply), failure: Carried(failure), replyHandler: state?.heldReply ?? Carried(nil),
                    errorHandler: state?.heldError ?? Carried(nil), wait: true)
    }

    private static func answer(reply: Carried<[String: Any]?>, failure: Carried<Error?>,
                               replyHandler: Carried<(([String: Any]) -> Void)?>, errorHandler: Carried<((Error) -> Void)?>, wait: Bool) {
        let queue = OperationQueue()
        queue.name = "test.wcd.queue"
        queue.qualityOfService = .utility
        queue.addOperation {
            if let error = failure.value { errorHandler.value?(error) }
            if let answer = reply.value { replyHandler.value?(answer) }
        }
        if wait { queue.waitUntilAllOperationsAreFinished() }
    }
}

/// Outcomes from many queues at once, as WatchConnectivity's queue, the timer and the caller's cancellation can deliver them.
private nonisolated enum Burst: Error, Sendable {
    case timeout, other
    static func hammer(_ once: WatchReplyOnce<Int>) {
        DispatchQueue.concurrentPerform(iterations: 32) { @Sendable index in
            once.finish(index % 5 == 4 ? .failure(Burst.other) : .success(index))
        }
    }
}

@Suite("Handlers given to WatchConnectivity run off the main actor") struct WatchLinkTransportTests {
    private let handoffData = Data("handoff".utf8)
    private let away = WatchRelayError.phoneAway

    @Test func theHandoffAnswerIsTakenOnWatchConnectivitysQueue() {
        let seen = Seen()
        let session = FakeSession.make(reply: WatchHandoffRequest.reply(handoffData))
        WatchLinkTransport.askForHandoff(session: session) { data in seen.add(String(decoding: data, as: UTF8.self)) }
        #expect(seen.all == ["handoff"])
        #expect(session.sent.count == 1 && WatchHandoffRequest.isRequest(session.sent[0]))
    }

    @Test func anAnswerWithoutAHandoffTakesNothing() {
        let seen = Seen()
        for reply in [["ok": true], [:]] as [[String: Any]] {
            WatchLinkTransport.askForHandoff(session: FakeSession.make(reply: reply)) { _ in seen.add("taken") }
        }
        #expect(seen.all.isEmpty)
    }

    @Test func aFailedAskIsIgnored() {
        let seen = Seen()
        WatchLinkTransport.askForHandoff(session: FakeSession.make(failure: away)) { _ in seen.add("taken") }
        #expect(seen.all.isEmpty)
    }

    @Test func aWaitedForHandoffAnswerComesBackFromWatchConnectivitysQueue() async throws {
        let session = FakeSession.make(reply: WatchHandoffRequest.reply(handoffData), asynchronous: true)
        #expect(try await WatchLinkTransport.handoff(session: session) == handoffData)
        #expect(session.sent.count == 1 && WatchHandoffRequest.isRequest(session.sent[0]))
        for silent in [FakeSession.make(failure: away, asynchronous: true), FakeSession.make(reply: ["ok": true], asynchronous: true),
                       FakeSession.make(hold: true)] {
            await #expect(throws: WatchRelayError.self) {
                _ = try await WatchLinkTransport.handoff(session: silent, limit: .milliseconds(200))
            }
        }
    }

    @Test func aFaceRequestThatCannotBeSentLiveFallsBackToUserInfo() {
        let seen = Seen()
        let message = WatchFaceRequest.message([WatchFaceRequest(gateway: "tail1234", profile: "otto", faceKey: "k1")]) ?? [:]
        WatchLinkTransport.sendFaceRequest(session: FakeSession.make(failure: away), message: message) { sent in
            seen.add(WatchFaceRequest.items(in: sent)?.first?.profile ?? "none")
        }
        #expect(seen.all == ["otto"])
    }

    @Test func aFaceRequestIsSentWithAReplyHandlerSoTheIPhoneGetsIt() {
        // Without a reply handler the message reaches only a delegate that has the variant without one (#1149).
        let seen = Seen()
        let session = FakeSession.make(reply: ["ok": true])   // answers through the handler: it must exist
        WatchLinkTransport.sendFaceRequest(session: session, message: ["x": 1]) { _ in seen.add("fallback") }
        #expect(seen.all.isEmpty && session.sent.count == 1)
    }

    @Test func aRelayedMessageIsAnswered() async throws {
        try await WatchLinkTransport.send(session: FakeSession.make(reply: WatchRelayMessage.reply(error: nil)), payload: ["text": "hi"])
    }

    @Test func aRefusedMessageThrowsTheIPhonesWords() async {
        await #expect(throws: WatchRelayError.refused("Not sent. Test words.")) {
            try await WatchLinkTransport.send(session: FakeSession.make(reply: WatchRelayMessage.reply(error: "Not sent. Test words.")), payload: [:])
        }
    }

    @Test func aMessageThatFailsToReachTheIPhoneThrowsPhoneAway() async {
        await #expect(throws: WatchRelayError.phoneAway) {
            try await WatchLinkTransport.send(session: FakeSession.make(failure: away), payload: [:])
        }
    }

    @Test func aReplyAndAFailureForOneMessageAreNotAnsweredTwice() async {
        // A second resume of a CheckedContinuation is a crash; the first outcome counts.
        await #expect(throws: WatchRelayError.phoneAway) {
            try await WatchLinkTransport.send(session: FakeSession.make(reply: WatchRelayMessage.reply(error: nil), failure: away), payload: [:])
        }
        await #expect(throws: WatchSettingsFailure.phoneAway) {
            _ = try await WatchLinkTransport.settings(session: FakeSession.make(reply: ["ok": true], failure: away), payload: [:])
        }
    }

    @Test func aMessageNobodyAnswersEndsAtTheTimeLimitAsUnconfirmedNotAsNotSent() async {
        // The message did go to the iPhone, which may still be sending it: not "phone away".
        await #expect(throws: WatchRelayError.unconfirmed) {
            try await WatchLinkTransport.send(session: FakeSession.make(), payload: [:], limit: .milliseconds(50))
        }
        await #expect(throws: WatchSettingsFailure.unconfirmed) {
            _ = try await WatchLinkTransport.settings(session: FakeSession.make(), payload: [:], limit: .milliseconds(50))
        }
        #expect(WatchRelayError.unconfirmed.message == "Not confirmed. Check the chat.")
        #expect(WatchRelayError.unconfirmed != .phoneAway)
    }

    @Test func theLimitsAreLongerThanTheIPhonesSlowestPath() {
        // ShareSender: session.resume 60 s + prompt.submit 60 s (and the iPhone's own limit, 160 s); chatSettings 45 to 60 s a step.
        #expect(WatchLinkTransport.sendLimit > .seconds(160))
        #expect(WatchLinkTransport.settingsLimit > .seconds(60))
        #expect(WatchLinkTransport.settingsLimit < WatchLinkTransport.sendLimit)
    }

    @Test func aLostAnswerIsUnconfirmedButAnUnreachablePhoneIsNotSent() async {
        func error(_ code: WCError.Code) -> Error { NSError(domain: WCErrorDomain, code: code.rawValue) }
        await #expect(throws: WatchRelayError.unconfirmed) {
            try await WatchLinkTransport.send(session: FakeSession.make(failure: error(.messageReplyTimedOut)), payload: [:])
        }
        await #expect(throws: WatchRelayError.unconfirmed) {
            try await WatchLinkTransport.send(session: FakeSession.make(failure: error(.messageReplyFailed)), payload: [:])
        }
        await #expect(throws: WatchRelayError.phoneAway) {
            try await WatchLinkTransport.send(session: FakeSession.make(failure: error(.notReachable)), payload: [:])
        }
        await #expect(throws: WatchSettingsFailure.unconfirmed) {
            _ = try await WatchLinkTransport.settings(session: FakeSession.make(failure: error(.messageReplyTimedOut)), payload: [:])
        }
        await #expect(throws: WatchSettingsFailure.phoneAway) {
            _ = try await WatchLinkTransport.settings(session: FakeSession.make(failure: error(.notReachable)), payload: [:])
        }
    }

    @Test func aTaskCancelledBeforeItStartsSendsNothing() async {
        let session = FakeSession.make(reply: WatchRelayMessage.reply(error: nil))
        let task = Task {
            while !Task.isCancelled { await Task.yield() }          // starts the send only once it is cancelled
            try await WatchLinkTransport.send(session: session, payload: ["text": "hi"])
        }
        task.cancel()
        let result = await task.result
        #expect({ if case .failure(let error) = result { return error is CancellationError } else { return false } }())
        #expect(session.sent.isEmpty)
        let settingsSession = FakeSession.make(reply: WatchRelaySettings.reply(model: "m", provider: "p", reasoning: "low"))
        let settingsTask = Task {
            while !Task.isCancelled { await Task.yield() }
            return try await WatchLinkTransport.settings(session: settingsSession, payload: [:])
        }
        settingsTask.cancel()
        let settingsResult = await settingsTask.result
        #expect({ if case .failure(let error) = settingsResult { return error is CancellationError } else { return false } }())
        #expect(settingsSession.sent.isEmpty)
    }

    @Test func anAnswerThatComesAfterTheWatchStoppedWaitingChangesNothing() async throws {
        let session = FakeSession.make(hold: true)
        await #expect(throws: WatchRelayError.unconfirmed) {
            try await WatchLinkTransport.send(session: session, payload: ["text": "hi"], limit: .milliseconds(30))
        }
        #expect(session.sent.count == 1)
        session.deliverHeld(reply: WatchRelayMessage.reply(error: nil))      // late: dropped, no second resume
        session.deliverHeld(failure: away)
        // A cancelled wait, answered afterwards, the same.
        let held = FakeSession.make(hold: true)
        let task = Task { try await WatchLinkTransport.send(session: held, payload: [:], limit: .seconds(60)) }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        let result = await task.result
        #expect({ if case .failure(let error) = result { return error is CancellationError } else { return false } }())
        held.deliverHeld(reply: WatchRelayMessage.reply(error: nil))
    }

    @Test func anAnswerBeforeTheCallerWaitsOrAfterItGaveUpIsHandled() async {
        // `asynchronous`: the session answers without the caller waiting for the handlers, and with a limit of nearly
        // nothing the timer and the answer race for the first outcome (the early one, before the continuation is armed).
        var outcomes = 0
        for _ in 0..<150 {
            do {
                try await WatchLinkTransport.send(session: FakeSession.make(reply: WatchRelayMessage.reply(error: nil), asynchronous: true),
                                                  payload: [:], limit: .nanoseconds(1))
                outcomes += 1
            } catch WatchRelayError.unconfirmed { outcomes += 1 } catch { }
        }
        #expect(outcomes == 150)
    }

    @Test func manyOutcomesAtOnceAnswerExactlyOnce() async {
        var answered = 0
        for round in 0..<100 {
            let result = await Task { try await WatchReplyOnce<Int>.request(limit: round % 2 == 0 ? .milliseconds(1) : .seconds(30), onTimeout: Burst.timeout) { once in
                Burst.hammer(once)
            } }.result
            switch result {
            case .success(let value): #expect((0..<32).contains(value)); answered += 1
            case .failure(let error): #expect(error is Burst); answered += 1
            }
        }
        #expect(answered == 100)
    }

    @Test func aCancelledTaskAndAFinishRaceWithoutATrap() async {
        for _ in 0..<100 {
            let task = Task { try await WatchReplyOnce<Int>.request(limit: .seconds(30), onTimeout: Burst.timeout) { once in Burst.hammer(once) } }
            task.cancel()
            let result = await task.result
            if case .failure(let error) = result { #expect(error is Burst || error is CancellationError) }
        }
    }

    @Test func aCancelledSendEndsAtOnce() async {
        let task = Task { try await WatchLinkTransport.send(session: FakeSession.make(), payload: [:], limit: .seconds(60)) }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        let result = await task.result
        #expect({ if case .failure(let error) = result { return error is CancellationError } else { return false } }())
    }

    @Test func aSettingsAnswerIsRead() async throws {
        let reply = WatchRelaySettings.reply(model: "model-a", provider: "prov", reasoning: "high")
        let state = try await WatchLinkTransport.settings(session: FakeSession.make(reply: reply), payload: [:])
        #expect(state == WatchRelaySettingsState(model: "model-a", provider: "prov", reasoning: "high"))
    }

    @Test func anOldPhonesAnswerToASettingsRequestIsSaidSo() async {
        await #expect(throws: WatchSettingsFailure.oldPhone) {
            _ = try await WatchLinkTransport.settings(session: FakeSession.make(reply: ["ok": true]), payload: [:])
        }
    }

    @Test func aSettingsRequestThatFailsToReachTheIPhoneThrowsPhoneAway() async {
        await #expect(throws: WatchSettingsFailure.phoneAway) {
            _ = try await WatchLinkTransport.settings(session: FakeSession.make(failure: away), payload: [:])
        }
    }
}
