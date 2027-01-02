import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

/// HQ may send an unconfirmed message again by itself for an hour, also when the app was closed in between. Then only Send Again does.
@Suite(.serialized) @MainActor struct ResendLimitTests {
    typealias Authority = StuckSendingTests.Authority

    private func open(_ wire: Authority, _ disk: URL, login: String = "login-a") async throws -> ChatHarness {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        let sid = h.stored
        h.setPage("24", rows: [])
        h.client.onCall { method, p in try await wire.answer(method, p, session: sid, tip: sid) }
        let s = h.make()
        s.lostSends = LostSends(base: disk)
        s.deliveryLogin = { login }
        s.deliveryTimes = [.seconds(30)]
        s.queueStash = QueueStash(base: BotsTest.tempDirectory())
        s.keepQueue()
        try #require(await h.open())
        return h
    }

    private func close(_ h: ChatHarness) {
        h.session.lostSends?.flush()
        h.session.stopObserving()
        h.session.releaseStashedQueue()
    }

    /// Sends, loses the answer, closes the app, and opens the chat again `age` seconds after the send.
    private func reopen(_ wire: Authority, after age: TimeInterval, login: String = "login-a") async throws -> ChatHarness {
        let disk = BotsTest.tempDirectory(), h = try await open(wire, disk), s = h.session!
        s.send("Blue kite")
        try #require(await waitUntil { wire.submits.count == 1 })
        wire.gate.continuation.finish()
        try #require(await waitUntil { h.lastUser?.delivery == .awaitingProof && !s.deliveryWatches.isEmpty })
        let id = try #require(h.lastUser?.id)
        var entry = try #require(s.lostSendEntry(id))
        entry.at = Date().addingTimeInterval(-age)
        s.lostSends?.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored, entry: entry)
        close(h)
        return try await open(wire, disk, login: login)
    }

    @Test(arguments: [3_000, 3_600, 7 * 3_600, 3 * 86_400] as [TimeInterval]) func onlyInsideTheHour(age: TimeInterval) async throws {
        let wire = Authority(), h = try await reopen(wire, after: age)
        defer { close(h) }
        let s = h.session!, account = h.client.account.id
        for _ in 0..<3 {
            s.reconcileUnconfirmedSends(reconnectEnd: true)
            try await Task.sleep(for: .milliseconds(80))
        }
        if age < 3_600 {
            #expect(wire.submits.count == 2 && wire.submits.first == wire.submits.last)
            #expect(s.lostSends?.count(accountId: account) == 0)
            return
        }
        #expect(wire.submits.count == 1 && !s.deliveryHeld)
        let bubble = try #require(h.lastUser)
        #expect(bubble.delivery == .unknown && bubble.sendsAgain)
        let row = try #require(ChatRowBuilder.build(.init(messages: [bubble], isRunning: false, botName: "Otto", expanded: [])).last)
        guard case .sendState(let state) = row.kind else { Issue.record("Missing delivery line"); return }
        #expect(state.retryActions == [.again, .dismiss])
        s.retryAction(.again, id: bubble.id)
        try #require(await waitUntil { s.lostSends?.count(accountId: account) == 0 })
        // The same request under the same ID: the gateway already had it and runs it once.
        #expect(wire.submits.count == 2 && wire.submits.first == wire.submits.last && wire.stored == 1)
    }

    @Test func withoutAnAnswerSendAgainIsOfferedOnceMore() async throws {
        let wire = Authority(), h = try await reopen(wire, after: 7_200)
        defer { close(h) }
        let s = h.session!, id = try #require(h.lastUser?.id)
        wire.unanswered.withLock { $0 = true }
        s.sendAgain(id)
        #expect(h.lastUser?.delivery == .awaitingProof)
        try #require(await waitUntil { h.lastUser?.delivery == .unknown })
        s.reconcileUnconfirmedSends(reconnectEnd: true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(wire.submits.count == 2 && h.lastUser?.sendsAgain == true)
    }

    @Test func aNewSignInSendsOnlyOnThePress() async throws {
        let wire = Authority(), h = try await reopen(wire, after: 7_200, login: "login-b")
        defer { close(h) }
        let s = h.session!, id = try #require(h.lastUser?.id)
        #expect(wire.submits.count == 1 && h.lastUser?.sendsAgain == true)
        s.sendAgain(id)
        try #require(await waitUntil { wire.submits.count == 2 })
        #expect(wire.submits.first?["submission_id"] != wire.submits.last?["submission_id"])
        #expect(s.indexById[id] == nil)
    }

    @Test func filesAreNeverLeftOut() async throws {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make(), lost = LostSends(base: BotsTest.tempDirectory())
        s.lostSends = lost
        s.deliveryLogin = { "login-a" }
        lost.note(accountId: h.client.account.id, profile: h.profile, chatId: h.stored,
                  entry: .init(id: "local-user-kite", text: "Blue kite", at: Date().addingTimeInterval(-7_200), ordinary: true, files: true))
        try #require(await h.open())
        let bubble = try #require(h.lastUser)
        #expect(bubble.delivery == .unknown && !bubble.sendsAgain)
        s.sendAgain(bubble.id)
        s.sendAnyway(bubble.id)
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.client.calls("prompt.submit").isEmpty)
    }

    @Test func aRetryThatSleptPastTheHourWaitsForThePress() async throws {
        let h = try ChatHarness(ready: ["session_authority": true, "heartbeat": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.lostSends = LostSends(base: BotsTest.tempDirectory())
        s.retryTimes = [.seconds(30)]
        try #require(await h.open())
        h.client.onCall { method, _ in
            if method == "prompt.submit" { throw RPCError.notSent(.offline) }
            return [:]
        }
        s.send("Blue kite")
        try #require(await waitUntil { h.lastUser?.delivery == .notSubmitted })
        let claim = try #require(s.sendRetries.values.first)
        claim.start = .now - .seconds(3_601)
        s.scheduleDeliveryChecks(wake: true)
        try await Task.sleep(for: .milliseconds(150))
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(claim.phase == .exhausted && h.lastUser?.isPending == false)
    }
}
