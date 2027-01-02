import Foundation
import Testing
@testable import HermesHQNative

extension HQMacTests { @MainActor @Suite("Skip rate-limited models", .serialized) struct FallbackQuota {
    private func settings(_ proactive: Bool?) -> JSONValue {
        var fields: [String: JSONValue] = [
            "botName": "Otto", "primary": "orchard/apple", "revision": "seen", "supported": true, "requireLocal": false,
            "localOnly": false, "stale": false, "order": ["orchard/pear"],
            "models": [["id": "orchard/pear", "recipient": "Orchard", "stamp": "pear-at-home", "local": true]],
        ]
        if let proactive { fields["proactive"] = .bool(proactive) }
        return .object(fields)
    }

    @Test func oldHostsAndFreshProof() async throws {
        let server = try await TalkingMac(extra: ["hq.fallbacks.get", "hq.fallbacks.save"])
        defer { server.stop() }
        let response = settings(false)
        server.on("hq.fallbacks.get") { _ in .ok(response) }
        server.on("hq.fallbacks.save") { _ in .ok(["saved": true]) }
        let client = server.client()
        defer { client.shutdown() }
        try #require(await BotsTest.waitUntil(.seconds(20)) { client.connectionState == .ready })
        let mac = try #require(HQMacBots(client))
        let current = try await mac.fallbackSettings("otto")
        let old = try #require(HQMacFallbacks(settings(nil)))
        #expect(old.proactive == nil)
        #expect(current.proactive == false)
        #expect(HQMacFallbacks(settings(true))?.proactive == true)

        let unlock = HQMacUnlock(check: { _ in .passed }, center: NotificationCenter())
        let action = HQMacFullProof.Action.fallbacks("otto", "seen", false, ["pear-at-home"], proactive: true)
        guard case .allowed(let plain) = await unlock.proveFull([.fallbacks("otto", "seen", false, ["pear-at-home"])]),
              case .allowed(let optedIn) = await unlock.proveFull([action]) else {
            Issue.record("Missing fixture proof")
            return
        }
        await #expect(throws: HQMacProblem.self) {
            try await mac.saveFallbacks("otto", settings: old, order: old.order, local: false, proactive: true, proof: optedIn)
        }
        await #expect(throws: HQMacProblem.self) {
            try await mac.saveFallbacks("otto", settings: current, order: current.order, local: false, proactive: true, proof: plain)
        }
        #expect(server.seen("hq.fallbacks.save").isEmpty)
        try await mac.saveFallbacks("otto", settings: current, order: current.order, local: false, proactive: true, proof: optedIn)
        #expect(server.seen("hq.fallbacks.save") == [[
            "agentId": "otto", "confirm": true, "revision": "seen", "localOnly": false, "proactive": true,
            "choices": [["id": "orchard/pear", "stamp": "pear-at-home"]],
        ]])
    }
} }
