// [watch] #1149: a message the watch relays carries an id; the iPhone sends one id once, however often it arrives, and
// answers every arrival with the one outcome. Made-up data.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("A relayed message is sent once per id") struct WatchRelayLedgerTests {
    private let t0 = Date(timeIntervalSince1970: 50_000)

    @Test func theLedgerSendsAnIdOnceAndRemembersItsOutcome() {
        var ledger = WatchRelayLedger()
        #expect(ledger.begin(id: "a", now: t0) == .send)
        #expect(ledger.begin(id: "a", now: t0.addingTimeInterval(1)) == .wait)
        ledger.finish(id: "a", outcome: .sent, now: t0.addingTimeInterval(2))
        #expect(ledger.begin(id: "a", now: t0.addingTimeInterval(3)) == .answered(error: nil))
        #expect(ledger.begin(id: "b", now: t0.addingTimeInterval(3)) == .send)
    }

    @Test func aFailureThatSentNothingIsForgottenSoTheNextTryIsSent() {
        var ledger = WatchRelayLedger()
        #expect(ledger.begin(id: "a", now: t0) == .send)
        ledger.finish(id: "a", outcome: .failed("Not sent."), now: t0)
        #expect(ledger.begin(id: "a", now: t0.addingTimeInterval(1)) == .send)
    }

    @Test func anUnconfirmedSendIsKeptSoTheSameIdIsNotSentAgain() {
        var ledger = WatchRelayLedger()
        #expect(ledger.begin(id: "a", now: t0) == .send)
        ledger.finish(id: "a", outcome: .unconfirmed(WatchRelayMessage.unconfirmed), now: t0)
        #expect(ledger.begin(id: "a", now: t0.addingTimeInterval(1)) == .answered(error: WatchRelayMessage.unconfirmed))
    }

    @Test func aMessageWithoutAnIdIsAlwaysSent() {
        var ledger = WatchRelayLedger()
        #expect(ledger.begin(id: nil, now: t0) == .send)
        ledger.finish(id: nil, outcome: .sent, now: t0)
        #expect(ledger.begin(id: nil, now: t0) == .send)
    }

    @Test func anOutcomeIsKeptForFiveMinutes() {
        var ledger = WatchRelayLedger()
        _ = ledger.begin(id: "a", now: t0)
        ledger.finish(id: "a", outcome: .sent, now: t0)
        #expect(ledger.begin(id: "a", now: t0.addingTimeInterval(WatchRelayLedger.keep - 1)) == .answered(error: nil))
        #expect(ledger.begin(id: "a", now: t0.addingTimeInterval(WatchRelayLedger.keep + 1)) == .send)
    }

    @Test func theLimitDropsTheOldestOutcomeAndKeepsTheFreshOnes() {
        var ledger = WatchRelayLedger()
        for index in 0..<WatchRelayLedger.maxEntries {
            let at = t0.addingTimeInterval(Double(index))
            #expect(ledger.begin(id: "m\(index)", now: at) == .send)
            ledger.finish(id: "m\(index)", outcome: .sent, now: at)
        }
        // One more: the oldest (m0) makes room; the newest is still answered from the ledger.
        let at = t0.addingTimeInterval(Double(WatchRelayLedger.maxEntries))
        #expect(ledger.begin(id: "fresh", now: at) == .send)
        ledger.finish(id: "fresh", outcome: .sent, now: at)
        #expect(ledger.begin(id: "m0", now: at) == .send)
        #expect(ledger.begin(id: "fresh", now: at) == .answered(error: nil))
        #expect(ledger.begin(id: "m\(WatchRelayLedger.maxEntries - 1)", now: at) == .answered(error: nil))
    }

    @Test func theLimitNeverDropsASendInProgress() {
        var ledger = WatchRelayLedger()
        _ = ledger.begin(id: "slow", now: t0)                       // the oldest entry, still being sent
        for index in 0..<(WatchRelayLedger.maxEntries * 2) {
            let at = t0.addingTimeInterval(Double(index + 1))
            _ = ledger.begin(id: "m\(index)", now: at)
            ledger.finish(id: "m\(index)", outcome: .sent, now: at)
        }
        let now = t0.addingTimeInterval(Double(WatchRelayLedger.maxEntries * 2 + 1))
        #expect(ledger.begin(id: "slow", now: now) == .wait)
        #expect(ledger.takeLapsed().isEmpty)
        #expect(ledger.count <= WatchRelayLedger.maxEntries)
    }

    @Test func theLedgerNeverHoldsMoreThanTheLimitOfOutcomes() {
        var ledger = WatchRelayLedger()
        for index in 0..<(WatchRelayLedger.maxEntries * 3) {
            let at = t0.addingTimeInterval(Double(index) / 10)
            _ = ledger.begin(id: "m\(index)", now: at)
            ledger.finish(id: "m\(index)", outcome: .sent, now: at)
            #expect(ledger.count <= WatchRelayLedger.maxEntries)
        }
    }

    @Test func aSendThatOutlastsTheLedgerIsReportedAsLapsed() {
        var ledger = WatchRelayLedger()
        _ = ledger.begin(id: "slow", now: t0)
        #expect(ledger.begin(id: "other", now: t0.addingTimeInterval(WatchRelayLedger.keep + 1)) == .send)
        #expect(ledger.takeLapsed() == ["slow"])
        #expect(ledger.takeLapsed().isEmpty)                         // told once
    }

    @Test func theIdOfAMessageIsKeptForTheSameWordsUntilAnAnswerSettlesIt() {
        var ids = WatchRelayIDs()
        var made = 0
        func make() -> String { made += 1; return "id\(made)" }
        #expect(ids.id(for: "Hi", in: "otto", now: t0, make: make) == "id1")
        #expect(ids.id(for: "Hi", in: "otto", now: t0.addingTimeInterval(30), make: make) == "id1")      // the try ended unanswered
        #expect(ids.id(for: "Hello", in: "otto", now: t0.addingTimeInterval(31), make: make) == "id2")    // other words
        #expect(ids.id(for: "Hello", in: "ivy", now: t0.addingTimeInterval(32), make: make) == "id3")     // another chat
        ids.settle(in: "ivy")
        #expect(ids.id(for: "Hello", in: "ivy", now: t0.addingTimeInterval(33), make: make) == "id4")     // answered: a new message
        #expect(ids.id(for: "Hello", in: "otto", now: t0.addingTimeInterval(33 + WatchRelayLedger.keep), make: make) == "id5")   // too old
    }

    @Test func immutableAdmissionSurvivesWireRoundTrip() {
        let original = WatchRelayMessage(profile: "otto", name: "Otto", text: "A draft", gateway: "demo-owner", id: "send-a",
                                         ownerBinding: "demo-login-handle", session: "demo-exact-chat")
        #expect(WatchRelayMessage(original.dictionary) == original)
        #expect(!WatchRelaySend.validates(original), "unknown login must fail closed")
    }

    @Test func theIdTravelsWithTheMessage() {
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: "id-1")
        #expect(WatchRelayMessage(message.dictionary)?.id == "id-1")
        #expect(WatchRelayMessage(WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi").dictionary)?.id == nil)
        #expect(WatchRelayMessage(["watchRelay": "send", "profile": "otto", "text": "Hi", "id": ""])?.id == nil)
    }
}

@Suite("The iPhone sends what the watch relays once") @MainActor struct WatchSyncRelayTests {
    private final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [[String: Any]] = []
        func add(_ value: [String: Any]) { lock.withLock { items.append(value) } }
        var errors: [String?] { lock.withLock { items.map { $0["error"] as? String } } }
    }

    private func reply(_ answers: Answers) -> UncheckedReply { UncheckedReply { answers.add($0) } }

    private func sync(sent: @escaping @MainActor (WatchRelayMessage) async throws -> Void) -> WatchSync {
        let sync = WatchSync()
        sync.sendRelayed = sent
        return sync
    }

    @Test func aMessageIsSentAndAnswered() async {
        var sends: [String] = []
        let sync = sync { sends.append($0.text) }
        let answers = Answers()
        await sync.relay(WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: "a"), reply: reply(answers))
        #expect(sends == ["Hi"] && answers.errors.count == 1 && answers.errors[0] == nil)
    }

    @Test func theSameIdArrivingAgainIsAnsweredWithoutASecondSend() async {
        var sends = 0
        let sync = sync { _ in sends += 1 }
        let answers = Answers()
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: "a")
        await sync.relay(message, reply: reply(answers))
        await sync.relay(message, reply: reply(answers))
        #expect(sends == 1 && answers.errors.count == 2 && answers.errors.allSatisfy { $0 == nil })
    }

    @Test func aSecondArrivalWhileTheFirstIsBeingSentWaitsForTheSameOutcome() async {
        var sends = 0
        var release: CheckedContinuation<Void, Never>?
        let sync = sync { _ in sends += 1; await withCheckedContinuation { release = $0 } }
        let answers = Answers()
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: "a")
        let first = Task { await sync.relay(message, reply: reply(answers)) }
        while release == nil { await Task.yield() }
        await sync.relay(message, reply: reply(answers))      // returns at once: it waits in the ledger
        #expect(answers.errors.isEmpty)
        release?.resume()
        await first.value
        #expect(sends == 1 && answers.errors.count == 2 && answers.errors.allSatisfy { $0 == nil })
    }

    @Test func aFailedSendIsAnsweredWithTheWordsAndMayBeTriedAgain() async {
        var fail = true, sends = 0
        let sync = sync { _ in sends += 1; if fail { throw ShareFailure.noRoster } }
        let answers = Answers()
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: "a")
        await sync.relay(message, reply: reply(answers))
        #expect(answers.errors.first??.hasPrefix("Not sent") == true)
        fail = false
        await sync.relay(message, reply: reply(answers))
        #expect(sends == 2 && answers.errors.last! == nil)
    }

    @Test func aMessageWithoutAnIdIsSentEveryTime() async {
        var sends = 0
        let sync = sync { _ in sends += 1 }
        let message = WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi")
        await sync.relay(message, reply: reply(Answers()))
        await sync.relay(message, reply: reply(Answers()))
        #expect(sends == 2)
    }

    private func message(_ id: String? = "a") -> WatchRelayMessage { WatchRelayMessage(profile: "otto", name: "Otto", text: "Hi", id: id) }

    @Test func anUnconfirmedSendIsAnsweredWithTheWordsAndIsNotSentAgain() async {
        var sends = 0
        let sync = sync { _ in sends += 1; throw ShareFailure.unconfirmed }
        let answers = Answers()
        await sync.relay(message(), reply: reply(answers))
        await sync.relay(message(), reply: reply(answers))      // the watch asks again with the same id
        #expect(sends == 1)
        #expect(answers.errors == [WatchRelayMessage.unconfirmed, WatchRelayMessage.unconfirmed])
    }

    @Test func aFailureThatSentNothingMayBeSentAgainWithTheSameId() async {
        for failure in [ShareFailure.signedOut, .noRoster, .otherAccount, .tailscaleOff, .transport("NSURLErrorDomain", -1009), .timedOut] {
            var sends = 0
            let sync = sync { _ in sends += 1; throw failure }
            let answers = Answers()
            await sync.relay(message(), reply: reply(answers))
            await sync.relay(message(), reply: reply(answers))
            #expect(sends == 2 && answers.errors.allSatisfy { $0?.hasPrefix("Not sent") == true }, "\(failure)")
        }
    }

    @Test func anErrorNobodyToldApartCountsAsUnconfirmedSoItIsNotSentTwice() async {
        struct Boom: Error {}
        var sends = 0
        let sync = sync { _ in sends += 1; throw Boom() }
        let answers = Answers()
        await sync.relay(message(), reply: reply(answers))
        await sync.relay(message(), reply: reply(answers))
        #expect(sends == 1 && answers.errors == [WatchRelayMessage.unconfirmed, WatchRelayMessage.unconfirmed])
    }

    @Test func aSendThatTakesTooLongIsAnsweredUnconfirmedToEveryoneOnceAndLaterOutcomesAreSilent() async {
        var release: CheckedContinuation<Void, Never>?
        var sends = 0
        let sync = sync { _ in sends += 1; await withCheckedContinuation { release = $0 } }
        sync.relayLimit = .milliseconds(60)
        let answers = Answers()
        let first = Task { await sync.relay(message(), reply: reply(answers)) }
        while release == nil { await Task.yield() }
        await sync.relay(message(), reply: reply(answers))      // waits for the first one's outcome
        for _ in 0..<200 where answers.errors.count < 2 { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(answers.errors == [WatchRelayMessage.unconfirmed, WatchRelayMessage.unconfirmed])
        release?.resume()                                        // the send ends after all: nobody is answered twice
        await first.value
        #expect(answers.errors.count == 2 && sends == 1)
        await sync.relay(message(), reply: reply(answers))      // and the id stays answered from the ledger
        #expect(answers.errors.count == 3 && sends == 1)
    }

    @Test func theLedgerReadsTheInjectedClockForBeginAndFinish() async {
        var now = Date(timeIntervalSince1970: 90_000)
        var sends = 0
        let sync = sync { _ in sends += 1 }
        sync.clock = { now }
        await sync.relay(message(), reply: reply(Answers()))
        now = now.addingTimeInterval(WatchRelayLedger.keep - 1)
        await sync.relay(message(), reply: reply(Answers()))
        #expect(sends == 1)
        now = now.addingTimeInterval(2)                          // finish was stamped with the injected time: now it is old
        await sync.relay(message(), reply: reply(Answers()))
        #expect(sends == 2)
    }
}
