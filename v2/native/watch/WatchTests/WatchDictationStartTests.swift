import Foundation
import Observation
import Testing
@testable import HermesWatch

// The start of a take (#1149 perf C): the recording does not wait for the gateway's answer, and the chat does not
// watch the microphone's levels. Made-up data only.

/// A recorder the test drives by hand: events on demand, a check that answers when the test says so.
@MainActor private final class HandEngine: WatchDictationEngine {
    var log: [String] = []
    private let stream: AsyncStream<WatchDictationEvent>
    let input: AsyncStream<WatchDictationEvent>.Continuation
    private var verdict: CheckedContinuation<Void, Error>?
    var answer: Result<Void, WatchDictationFailure>?

    init() { (stream, input) = AsyncStream.makeStream() }

    func prepare() async throws { log.append("prepare") }
    func verify() async throws {
        log.append("verify asked")
        if let answer { try answer.get(); return }
        try await withCheckedThrowingContinuation { verdict = $0 }
    }
    func events() -> AsyncStream<WatchDictationEvent> { stream }
    func transcribe() async throws -> String { "Hello" }
    func stop() { log.append("stop") }

    func reply(_ result: Result<Void, WatchDictationFailure>) {
        switch result {
        case .success: verdict?.resume()
        case .failure(let failure): verdict?.resume(throwing: failure)
        }
        verdict = nil
    }
}

private nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

@Suite("Watch dictation start") @MainActor struct WatchDictationStartTests {
    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func theTakeListensWhileTheGatewaysAnswerIsStillOnItsWay() async throws {
        let dictation = WatchDictation()
        let engine = HandEngine()                     // the check never answers in this test
        dictation.start(engine: engine) { _ in }
        engine.input.yield(.speech(0.7))
        try await until { dictation.level > 0 }
        // The first words are on the waveform although the answer has not come.
        #expect(dictation.level == 0.7)
        #expect(dictation.phase == .listening)
        #expect(engine.log.contains("prepare"))
        #expect(dictation.failure == nil)
        dictation.cancel()
    }

    @Test func aNoFromTheGatewayStopsTheTakeAndSaysWhy() async throws {
        let dictation = WatchDictation()
        let engine = HandEngine()
        dictation.start(engine: engine) { _ in Issue.record("sent") }
        engine.input.yield(.speech(0.5))
        try await until { engine.log.contains("verify asked") && dictation.level > 0 }
        engine.reply(.failure(.speechToTextOff))
        try await until { dictation.failure != nil }
        #expect(dictation.failure == .speechToTextOff)
        #expect(dictation.phase == .cancelled)
        #expect(engine.log.contains("stop"))
    }

    @Test func aYesLeavesTheTakeAlone() async throws {
        let dictation = WatchDictation()
        let engine = HandEngine()
        dictation.start(engine: engine) { _ in }
        try await until { engine.log.contains("verify asked") }
        engine.reply(.success(()))
        engine.input.yield(.speech(0.4))
        try await until { dictation.level > 0 }
        #expect(dictation.phase == .listening)
        #expect(dictation.failure == nil)
        #expect(!engine.log.contains("stop"))
        dictation.cancel()
    }

    @Test func aLateNoAfterTheWordsWereSentChangesNothing() async throws {
        let dictation = WatchDictation()
        let engine = HandEngine()
        var sent: [String] = []
        dictation.start(engine: engine) { sent.append($0) }
        engine.input.yield(.speech(0.6))
        try await until { dictation.level > 0 }
        dictation.finish()
        try await until { dictation.phase == .sent }
        #expect(sent == ["Hello"])
        engine.reply(.failure(.speechToTextOff))      // the answer comes after everything
        try await Task.sleep(for: .milliseconds(50))
        #expect(dictation.failure == nil)
        #expect(dictation.phase == .sent)
    }

    /// The chat view reads `phase` (and `failure`), never the levels: the levels changing must not call it again.
    @Test func theMicrophonesLevelsDoNotInvalidateWhatReadsOnlyThePhase() async throws {
        let dictation = WatchDictation()
        let engine = HandEngine()
        engine.answer = .success(())
        let phaseObserversCalled = Counter(), levelObserversCalled = Counter()
        dictation.start(engine: engine) { _ in }
        try await until { dictation.phase == .listening }
        withObservationTracking { _ = dictation.phase; _ = dictation.failure } onChange: { phaseObserversCalled.add() }
        withObservationTracking { _ = dictation.levels } onChange: { levelObserversCalled.add() }
        for level in [0.3, 0.6, 0.9] { engine.input.yield(.speech(level)) }
        try await until { dictation.level == 0.9 }
        #expect(levelObserversCalled.value == 1)            // the bubble, which reads them, is called
        #expect(phaseObserversCalled.value == 0)            // the chat, which reads the phase, is not
        dictation.cancel()
    }
}
