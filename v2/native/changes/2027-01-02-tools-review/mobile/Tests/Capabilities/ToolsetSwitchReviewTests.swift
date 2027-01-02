import Foundation
import Testing
@testable import HermesHQNative

@MainActor struct ToolsetSwitchReviewTests {
    @Test func reviewAndWriteUseTheSameToolsetsWithoutChangingServers() async throws {
        let client = BotsFakeGatewayClient()
        client.onREST { _, _, _, _ in
            Data(#"[{"name":"web","label":"Use web","enabled":true},{"name":"discord","label":"Use discord","enabled":true},{"name":"moa","enabled":false}]"#.utf8)
        }
        client.on("mcp.servers.list") { _ in ["servers": [["name": "studio-notes"], ["name": "unused", "enabled": false]]] }
        let store = CapabilitiesStore(client: client)
        let review = try await ToolsetSwitchReview.read(store, profile: "ivy")
        #expect(review.turningOff.map(\.name) == ["web"])
        #expect(review.stayingOn == ["Use discord", "studio-notes"])
        #expect(review.message.contains("Use web") && review.message.contains("Use discord") && review.message.contains("studio-notes"))
        #expect(!review.message.contains("unused"))
        #expect(client.restCalls.map(\.method) == ["GET"])
        #expect(client.calls.map(\.method) == ["mcp.servers.list"])
        #expect(client.calls.first?.params["profile"]?.string == "ivy")
        let rows = try await store.toolsets("ivy")
        #expect(ToolsetSwitchReview.changes(rows, to: false) == review.turningOff)
        #expect(ToolsetSwitchReview.changes(rows, to: true).isEmpty)
        #expect(review.matches(profile: "ivy", rows: review.turningOff))
        #expect(!review.matches(profile: "otto", rows: review.turningOff))
        var changed = rows
        changed[0].enabled = false
        #expect(!review.matches(profile: "ivy", rows: changed))
        #expect(ToolsetSwitchReview.changes(changed, to: true).map(\.name) == ["web"])
    }

    @Test func unavailableServersAreNeverDescribedAsOff() async throws {
        let client = BotsFakeGatewayClient()
        client.onREST { _, _, _, _ in Data(#"[{"name":"web","enabled":true}]"#.utf8) }
        let store = CapabilitiesStore(client: client)
        let offline = try await ToolsetSwitchReview.read(store, profile: "ivy")
        #expect(!offline.serversKnown)
        #expect(offline.message.contains(hqText("MCP servers are unchanged. Their status is unavailable.")))
        client.on("mcp.servers.list") { _ in ["servers": []] }
        let empty = try await ToolsetSwitchReview.read(store, profile: "ivy")
        #expect(empty.serversKnown)
        #expect(empty.message.contains(hqText("No other toolsets or MCP servers are on.")))
    }
}
