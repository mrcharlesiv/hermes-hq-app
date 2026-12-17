import Foundation
import Testing
@testable import HermesHQNative

// Pure reporter tests intentionally keep their supplied screen fixed. Production
// always supplies ViewingBeat's live visibility/target sampler.
extension ChatReadReporter {
    func update(_ target: Target?) async { await update(target, latest: { target }) }
}

extension AllGatewaysReadSyncTests {
    private func round2Client(_ id: String) -> BotsFakeGatewayClient {
        let c = BotsFakeGatewayClient(account: GatewayAccount(id: id,
            baseURL: URL(string: "http://127.0.0.1:9715")!, kind: .password, username: "fixture", label: id))
        c.onREST { _, _, _, _ in Data("{}".utf8) }
        return c
    }

    private func round2Chat(_ client: BotsFakeGatewayClient, profile: String = "default") -> LiveChatSession {
        let chat = LiveChatSession(client: client, account: client.account, profile: profile,
                                   storedSessionId: "same-session", title: "Fixture", head: nil,
                                   cache: makeTempCache(), resolveSessionId: nil)
        chat.observing = true
        return chat
    }

    @Test func delayedDeleteReturningToADropsB() async throws {
        let a = round2Client("a"), b = round2Client("b")
        let model = AppModel()
        let ca = round2Chat(a), cb = round2Chat(b)
        let beat = model.viewingBeat
        beat.active = { true }
        model.focusedChat = ca
        beat.poke(); await beat.settle()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        a.onREST { method, _, _, _ in
            if method == "DELETE" { for await _ in gate.stream {} }
            return Data("{}".utf8)
        }
        model.focusedChat = cb
        beat.poke()
        try #require(await BotsTest.waitUntil { a.restCalls.contains { $0.method == "DELETE" } })
        model.focusedChat = ca
        beat.poke()
        gate.continuation.finish()
        await beat.settle()
        #expect(b.restCalls.isEmpty)
        #expect(a.restCalls.map(\.method) == ["PUT", "DELETE", "PUT"])
        model.focusedChat = nil
        beat.poke(); await beat.settle()
    }

    @Test func backgroundDuringDeleteDropsB() async throws {
        let a = round2Client("a"), b = round2Client("b")
        let model = AppModel()
        let ca = round2Chat(a), cb = round2Chat(b)
        let beat = model.viewingBeat
        var active = true
        beat.active = { active }
        model.focusedChat = ca
        beat.poke(); await beat.settle()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        a.onREST { method, _, _, _ in
            if method == "DELETE" { for await _ in gate.stream {} }
            return Data("{}".utf8)
        }
        model.focusedChat = cb
        beat.poke()
        try #require(await BotsTest.waitUntil { a.restCalls.contains { $0.method == "DELETE" } })
        active = false
        beat.poke()
        gate.continuation.finish()
        await beat.settle()
        #expect(b.restCalls.isEmpty)
        #expect(a.restCalls.map(\.method) == ["PUT", "DELETE"])
        model.focusedChat = nil
    }

    @Test func productionTargetIgnoresFocusedRegistrar() async throws {
        let a = round2Client("registrar-a"), b = round2Client("displayed-b")
        let model = AppModel()
        let chat = round2Chat(b, profile: "sam")
        let push = PushRegistrar.shared
        let oldCall = push.call
        let oldOwner = push.owner
        defer { push.call = oldCall; push.setOwner(oldOwner) }
        push.setOwner(a.account.id)
        push.call = { path, method, body in await AppModel.pushCall(a, path: path, method: method, body: body) }
        model.viewingBeat.active = { true }
        model.focusedChat = chat
        model.viewingBeat.poke(); await model.viewingBeat.settle()
        chat.covered = true
        model.viewingBeat.poke(); await model.viewingBeat.settle()
        #expect(a.restCalls.isEmpty)
        #expect(b.restCalls.map(\.method) == ["PUT", "DELETE"])
        let put = try #require(b.restCalls.first)
        let body = try JSONValue.parse(try #require(put.body))
        #expect(body["session"]?.string == "same-session")
        #expect(body["profile"]?.string == "sam")
        #expect(body["ttl"]?.double == ViewingRules.ttl)
        for call in b.restCalls {
            #expect(call.path == PushPolicy.route + "/viewing/" + PushRegistrar.deviceID)
            #expect(call.query.isEmpty)
        }
        #expect(b.restCalls.last?.body == nil)
        model.focusedChat = nil
    }

    @Test func legacyRouteIsCachedForHeartbeatAndWithdrawal() async {
        let b = round2Client("legacy")
        let legacy = PushPolicy.routes(preferring: nil).last!
        b.onREST { _, path, _, _ in
            guard path.hasPrefix(legacy + "/") else { throw HTTPError(status: 404, body: nil) }
            return Data("{}".utf8)
        }
        let reporter = ChatReadReporter()
        let target = ChatReadReporter.Target(chat: .init(session: "s", profile: "default"), client: b)
        await reporter.update(target)
        await reporter.update(target)
        await reporter.update(nil)
        #expect(b.restCalls.map(\.method) == ["PUT", "PUT", "PUT", "DELETE"])
        #expect(b.restCalls.dropFirst().allSatisfy { $0.path.hasPrefix(legacy + "/") })
    }

    @Test func retirementFencesPendingPutAndWaitsForDelete() async throws {
        let b = round2Client("retiring")
        let chat = round2Chat(b)
        let model = AppModel()
        model.focusedChat = chat
        let beat = model.viewingBeat
        beat.active = { true }
        beat.poke(); await beat.settle()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        b.onREST { method, _, _, _ in
            if method == "DELETE" { for await _ in gate.stream {} }
            return Data("{}".utf8)
        }
        let retirement = beat.retire(account: b.account.id)
        var finished = false
        let shutdown = Task { await retirement.value; finished = true }
        try #require(await BotsTest.waitUntil { b.restCalls.contains { $0.method == "DELETE" } })
        beat.poke()
        #expect(!finished)
        gate.continuation.finish()
        await shutdown.value
        await beat.settle()
        #expect(finished)
        #expect(b.restCalls.map(\.method) == ["PUT", "DELETE"])
        model.focusedChat = nil
    }

    @Test func retiringPendingOwnerDuringDeleteNeverPutsIt() async throws {
        let a = round2Client("a"), b = round2Client("b")
        let ca = round2Chat(a), cb = round2Chat(b)
        let model = AppModel()
        let beat = model.viewingBeat
        beat.active = { true }
        model.focusedChat = ca
        beat.poke(); await beat.settle()
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        a.onREST { method, _, _, _ in
            if method == "DELETE" { for await _ in gate.stream {} }
            return Data("{}".utf8)
        }
        model.focusedChat = cb
        beat.poke()
        try #require(await BotsTest.waitUntil { a.restCalls.contains { $0.method == "DELETE" } })
        let retirement = beat.retire(account: b.account.id)
        gate.continuation.finish()
        await retirement.value
        await beat.settle()
        #expect(b.restCalls.isEmpty)
        model.focusedChat = nil
    }

    @Test func staleCanonical404DoesNotFallBackToLegacyPut() async throws {
        let b = round2Client("b")
        let chat = round2Chat(b)
        let model = AppModel()
        let beat = model.viewingBeat
        var active = true
        beat.active = { active }
        model.focusedChat = chat
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        b.onREST { _, _, _, _ in
            for await _ in gate.stream {}
            throw HTTPError(status: 404, body: nil)
        }
        beat.poke()
        try #require(await BotsTest.waitUntil { !b.restCalls.isEmpty })
        active = false
        beat.poke()
        gate.continuation.finish()
        await beat.settle()
        #expect(b.restCalls.count == 1)
        model.focusedChat = nil
    }
}
