import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) struct AllGatewaysReadSyncTests {
    private func client(_ id: String) -> BotsFakeGatewayClient {
        let account = GatewayAccount(id: id, baseURL: URL(string: "http://127.0.0.1:9715")!,
                                     kind: .password, username: "fixture", label: id)
        let client = BotsFakeGatewayClient(account: account)
        client.onREST { _, _, _, _ in try JSONValue.object(["ok": true]).encoded() }
        return client
    }

    private func target(_ client: BotsFakeGatewayClient, profile: String = "default") -> ChatReadReporter.Target {
        .init(chat: .init(session: "same-session", profile: profile), client: client)
    }

    @Test func readUsesTheDisplayedGatewayAndRealProfile() async throws {
        let a = client("gateway-a"), b = client("gateway-b")
        let reporter = ChatReadReporter()
        for (gateway, profile) in [(a, "default"), (b, "sam")] {
            await reporter.update(target(gateway, profile: profile))
            let put = try #require(gateway.restCalls.last { $0.method == "PUT" })
            let body = try JSONValue.parse(try #require(put.body))
            #expect(put.path == PushPolicy.route + "/viewing/" + PushRegistrar.deviceID)
            #expect(put.query.isEmpty)
            #expect(body["session"]?.string == "same-session")
            #expect(body["profile"]?.string == profile)
        }
        #expect(a.restCalls.map(\.method) == ["PUT", "DELETE"])
        #expect(b.restCalls.map(\.method) == ["PUT"])
    }

    @Test func identicalProfileAndSessionStillSwitchGateway() async {
        let a = client("gateway-a"), b = client("gateway-b")
        let reporter = ChatReadReporter()
        await reporter.update(target(a))
        await reporter.update(target(b))
        await reporter.update(nil)
        #expect(a.restCalls.map(\.method) == ["PUT", "DELETE"])
        #expect(b.restCalls.map(\.method) == ["PUT", "DELETE"])
        #expect(reporter.reported == nil)
    }

    @Test func heartbeatAndProfileSwitchStayOnTheirGateway() async throws {
        let b = client("gateway-b")
        let reporter = ChatReadReporter()
        await reporter.update(target(b))
        await reporter.update(target(b))
        await reporter.update(target(b, profile: "sam"))
        #expect(b.restCalls.map(\.method) == ["PUT", "PUT", "PUT"])
        #expect(try b.restCalls.map { try JSONValue.parse($0.body!)["profile"]?.string } == ["default", "default", "sam"])
    }

    @Test func MissingRouteOnADoesNotDisableB() async {
        let a = client("gateway-a"), b = client("gateway-b")
        a.onREST { _, _, _, _ in throw HTTPError(status: 404, body: nil) }
        let reporter = ChatReadReporter()
        await reporter.update(target(a))
        await reporter.update(target(a))
        await reporter.update(target(b))
        #expect(a.restCalls.count == PushPolicy.routes(preferring: nil).count)
        #expect(b.restCalls.count == 1)
        #expect(reporter.reported?.client === b)
    }

    @Test func failedReadIsRetried() async {
        let b = client("gateway-b")
        b.onREST { _, _, _, _ in throw HTTPError(status: 503, body: nil) }
        let reporter = ChatReadReporter()
        await reporter.update(target(b))
        b.onREST { _, _, _, _ in try JSONValue.object(["ok": true]).encoded() }
        await reporter.update(target(b))
        #expect(b.restCalls.map(\.method) == ["PUT", "PUT"])
        #expect(reporter.reported?.client === b)
    }

    @Test(arguments: ["all", "*"])
    func pseudoProfilesNeverLeaveTheApp(profile: String) async {
        let b = client("gateway-b")
        await ChatReadReporter().update(target(b, profile: profile))
        #expect(b.restCalls.isEmpty)
    }

    @Test(arguments: [true, false])
    func unreadRequestsAreGatewayScopedWithoutPseudoProfile(allBots: Bool) async throws {
        let a = client("gateway-a"), b = client("gateway-b")
        var stores: [SessionStore] = []
        defer { stores.forEach { $0.stop() } }
        for (gateway, profile) in [(a, "default"), (b, "sam")] {
            gateway.onREST { _, path, query, _ in
                if path.hasSuffix("/status") { return try JSONValue.object(["sessionUnread": true]).encoded() }
                if path.hasSuffix("/sessions/unread") {
                    if query.contains(where: { $0.name == "profile" && $0.value == "all" }) {
                        throw HTTPError(status: 404, body: "Profile 'all' does not exist.")
                    }
                    return try JSONValue.object(["sessions": [], "count": 0, "has_more": false]).encoded()
                }
                return try JSONValue.object(["recents": ["sessions": []], "cron": ["sessions": []], "messaging": ["sessions": []]]).encoded()
            }
            var timing = SessionStoreTiming.fast
            timing.readsLatest = false
            timing.readsUnreadMembership = true
            let store = SessionStore(client: gateway, account: gateway.account, cacheDirectory: BotsTest.tempDirectory(),
                                     routingProfile: profile, timing: timing)
            stores.append(store)
            store.allBots = allBots
            await store.refreshUnreadMembership()
            let calls = gateway.restCalls.filter { $0.path.hasSuffix("/sessions/unread") }
            #expect(!calls.isEmpty)
            for call in calls {
                #expect(call.query.first { $0.name == "profile" }?.value == (allBots ? nil : profile))
                #expect(call.query.first { $0.name == "limit" }?.value == "200")
            }
        }
    }
}
