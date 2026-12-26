import Foundation
import Testing
@testable import HermesHQNative

@Suite("Every gateway's face payload") struct WatchGatewayFacePayloadTests {
    @Test func photoVersionsForEveryGatewaySurviveConnectivityEncoding() throws {
        let accounts = ["a", "b"].map { id in
            WatchAccount(id: id, label: "Gateway \(id)", url: "https://\(id).example.com",
                         bots: [WatchRosterBot(profile: "default", name: "Demo", session: "demo", faceKey: "head")])
        }
        let original = WatchHandoff(current: "a", accounts: accounts)
        let payload = WatchSync.faceVersions(original) { gateway, profile in "\(gateway)-\(profile)-v2" }
        let decoded = try #require(WatchHandoff.decode(try payload.encoded()))
        #expect(decoded.accounts.map { $0.bots[0].faceKey } == ["head|a-default-v2", "head|b-default-v2"])
        #expect(original.accounts.allSatisfy { $0.bots[0].faceKey == "head" })
        let changed = WatchSync.faceVersions(original) { gateway, _ in gateway == "b" ? "new" : "a-default-v2" }
        #expect(changed.accounts[0].bots[0].faceKey == payload.accounts[0].bots[0].faceKey)
        #expect(changed.accounts[1].bots[0].faceKey != payload.accounts[1].bots[0].faceKey)
    }
}
