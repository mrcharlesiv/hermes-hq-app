import Foundation
import Testing
@testable import HermesHQNative

/// An ordinary OpenClaw gateway, not HQ on a Mac, whose link goes silent while the socket still looks open.
@MainActor @Suite(.serialized) struct OpenClawSilentLinkTests {
    private func makeGateway(answersPings: Bool) async throws -> FakeMac {
        try await FakeMac(answersPings: answersPings) { _, _ in .hello(token: "t-1", phone: .null) }
    }

    private func open(_ gateway: FakeMac, _ ready: Locked<Int>, timing: OpenClawConnection.Timing) async -> OpenClawConnection {
        var credentials = OpenClawCredentials(deviceToken: "t-1", devicePrivateKey: OpenClawDeviceIdentity.generatePrivateKey(),
                                              clientId: "openclaw-ios")
        credentials.tlsFingerprint = OpenClawCertificate.normalize(FakeMac.pin)
        #expect(!credentials.isHQ)
        let connection = OpenClawConnection(
            base: URL(string: "https://127.0.0.1:\(gateway.port)")!, credentials: credentials, timing: timing,
            callbacks: .init(onReady: { _ in ready.mutate { $0 += 1 } }, onEvent: { _, _, _ in }, onState: { _ in },
                             onFailure: { _ in }, onRetryDue: { _ in }, onDeviceToken: { _ in }))
        await connection.start()
        return connection
    }

    private func timing(ping: Duration, limit: Duration) -> OpenClawConnection.Timing {
        var timing = OpenClawConnection.Timing()
        timing.pingInterval = ping
        timing.otherPongTimeout = limit
        timing.baseReconnectSeconds = 0.1
        return timing
    }

    @Test func otherGatewaysGetMoreTimeThanAMac() {
        #expect(OpenClawConnection.Timing.standard.pongTimeout == .seconds(10))
        #expect(OpenClawConnection.Timing.standard.otherPongTimeout == .seconds(20))
    }

    @Test func aPingWithoutAnAnswerReconnects() async throws {
        let gateway = try await makeGateway(answersPings: false)
        defer { gateway.stop() }
        let ready = Locked(0)
        let connection = await open(gateway, ready, timing: timing(ping: .milliseconds(200), limit: .milliseconds(300)))
        defer { Task { await connection.shutdown() } }
        #expect(await BotsTest.waitUntil(.seconds(15)) { ready.value >= 2 })
    }

    @Test func returningToTheAppChecksTheLink() async throws {
        let gateway = try await makeGateway(answersPings: false)
        defer { gateway.stop() }
        let ready = Locked(0)
        // No regular ping comes during this test, so only the return can notice.
        let connection = await open(gateway, ready, timing: timing(ping: .seconds(600), limit: .milliseconds(300)))
        defer { Task { await connection.shutdown() } }
        try #require(await BotsTest.waitUntil(.seconds(15)) { ready.value == 1 })
        try await Task.sleep(for: .milliseconds(600))
        #expect(ready.value == 1)
        await connection.becameActive()
        #expect(await BotsTest.waitUntil(.seconds(15)) { ready.value >= 2 })
    }

    @Test func aQuietGatewayThatAnswersStaysConnected() async throws {
        let gateway = try await makeGateway(answersPings: true)
        defer { gateway.stop() }
        let ready = Locked(0)
        let connection = await open(gateway, ready, timing: timing(ping: .milliseconds(200), limit: .seconds(1)))
        defer { Task { await connection.shutdown() } }
        try #require(await BotsTest.waitUntil(.seconds(15)) { ready.value == 1 })
        try await Task.sleep(for: .seconds(3))
        #expect(ready.value == 1 && gateway.socketsOpened == 1)
    }

    /// On a slow link the answer can sit behind a long reply.
    @Test func aReplyStillArrivingCountsAsAnAnswer() async throws {
        let gateway = try await makeGateway(answersPings: false)
        defer { gateway.stop() }
        let ready = Locked(0)
        let connection = await open(gateway, ready, timing: timing(ping: .milliseconds(300), limit: .milliseconds(1500)))
        defer { Task { await connection.shutdown() } }
        try #require(await BotsTest.waitUntil(.seconds(15)) { ready.value == 1 })
        for _ in 0..<30 {
            gateway.event("chat", ["state": "delta"])
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(ready.value == 1 && gateway.socketsOpened == 1)
    }
}
