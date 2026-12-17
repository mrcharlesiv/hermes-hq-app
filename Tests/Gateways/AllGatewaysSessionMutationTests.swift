import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) @MainActor struct AllGatewaysSessionMutationTests {
    private func make(_ id: String, directory: URL) async throws -> (SessionStore, BotsFakeGatewayClient) {
        let account = GatewayAccount(id: id, baseURL: URL(string: "https://\(id).example.com")!, kind: .password, username: "demo", label: id)
        let client = BotsFakeGatewayClient(account: account)
        let sidebar: JSONValue = ["recents": ["sessions": [["id": "same-id", "profile": "default", "title": "Example chat", "source": "desktop", "message_count": 4, "last_active": 1_800_000_000]]], "cron": ["sessions": []], "messaging": ["sessions": []]]
        let data = try sidebar.encoded()
        client.onREST { method, path, _, _ in
            if method == "GET", path.hasSuffix("/sidebar") { return data }
            return Data("{}".utf8)
        }
        let store = SessionStore(client: client, account: account, cacheDirectory: directory, timing: .fast, autoStart: false)
        store.start()
        await store.refresh()
        try #require(store.sessions.count == 1)
        return (store, client)
    }

    @Test(arguments: ["pin", "archive", "rename", "delete"])
    func everyMutationUsesTheRowsOwnerClientAndStore(operation: String) async throws {
        let directory = BotsTest.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (a, clientA) = try await make("a", directory: directory)
        let (b, clientB) = try await make("b", directory: directory)
        defer { a.stop(); b.stop() }
        let row = AllGatewaysSessions.Row(accountId: "b", gatewayTitle: "Cloud", session: try #require(b.sessions.first))
        let action: AllGatewaysSessionMutation.Action = switch operation {
        case "pin": .pin(true)
        case "archive": .archive(true)
        case "rename": .rename("Updated example")
        default: .delete
        }
        let beforeA = clientA.restCalls.count
        let beforeB = clientB.restCalls.count
        var resolved: [String] = []
        try await AllGatewaysSessionMutation.apply(action, to: row) { owner in
            resolved.append(owner)
            return owner == "a" ? a : b
        }
        #expect(resolved == ["b"])
        #expect(clientA.restCalls.count == beforeA)
        let writes = Array(clientB.restCalls.dropFirst(beforeB)).filter { $0.method == "PATCH" || $0.method == "DELETE" }
        #expect(writes.count == 1)
        #expect(writes.first?.path.contains("same-id") == true)
        #expect(a.sessions.first?.title == "Example chat")
        #expect(a.sessions.first?.pinned == false)
        switch operation {
        case "pin": #expect(b.sessions.first?.pinned == true)
        case "archive", "delete": #expect(b.sessions.isEmpty)
        case "rename": #expect(b.sessions.first?.title == "Updated example")
        default: break
        }
    }

    @Test func signedOutMissingOrWrongOwnerResolversNeverWriteToTheFocusedTwin() async throws {
        let directory = BotsTest.tempDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (a, clientA) = try await make("a", directory: directory)
        defer { a.stop() }
        let row = AllGatewaysSessions.Row(accountId: "b", gatewayTitle: "Cloud", session: try #require(a.sessions.first))
        let count = clientA.restCalls.count
        await #expect(throws: AllGatewaysSessionMutation.Failure.self) {
            try await AllGatewaysSessionMutation.apply(.pin(true), to: row) { _ in nil }
        }
        await #expect(throws: AllGatewaysSessionMutation.Failure.self) {
            try await AllGatewaysSessionMutation.apply(.pin(true), to: row) { _ in a }
        }
        #expect(clientA.restCalls.count == count)
        #expect(a.sessions.first?.pinned == false)
    }
}
