import Foundation
import Testing
@testable import HermesHQNative

/// The alert of a reply in a chat that was deleted leaves the phone at the next wake, and the app stops asking for that
/// chat. Only Hermes's own words for a missing chat count.
@MainActor @Suite struct DeletedChatAlertsTests {
    private let stored = StoredAccount(url: "https://example.com", username: "demo", cookies: [SavedCookie(name: "session", value: "sample", domain: "example.com")])
    private static let deleted = #"{"detail":"Session not found"}"#

    private func alert(_ id: String, _ session: String, sent: Int64? = 1_000_000) throws -> ReplyAlert {
        ReplyAlert(id: id, chat: try #require(ReplyChat(ReplyCatchUp.owner(stored), "wren", session)), sent: sent)
    }

    @Test func aDeletedChatsReplyAlertsLeave() async throws {
        let alerts = try [alert("first", "trip"), alert("second", "trip", sent: 3_000_000), alert("undated", "trip", sent: nil)]
        var asked: [String] = []
        let gone = await ReplyCatchUp.confirmed(alerts, accounts: { [stored] }) { _, path in
            asked.append(path)
            return (404, Data(Self.deleted.utf8))
        }
        #expect(gone.map(\.id) == ["first", "second"], "an undated alert waits for a visit, as before")
        #expect(asked == ["/api/sessions/trip?profile=wren"])
    }

    @Test func theOtherChatsAreStillJudgedByTheirRead() async throws {
        let alerts = try [alert("deleted", "trip"), alert("read", "recipes"), alert("newer", "recipes", sent: 3_000_000),
                          alert("unread", "garden")]
        let gone = await ReplyCatchUp.confirmed(alerts, accounts: { [stored] }) { _, path in
            if path.contains("trip") { return (404, Data(Self.deleted.utf8)) }
            if path.contains("recipes") { return (200, Data(#"{"id":"recipes","profile":"wren","last_read_at":2}"#.utf8)) }
            return (200, Data(#"{"id":"garden","profile":"wren","last_read_at":null}"#.utf8))
        }
        #expect(Set(gone.map(\.id)) == ["deleted", "read"])
    }

    @Test func everyOtherAnswerKeepsTheAlert() async throws {
        let alerts = try [alert("reply", "trip")]
        for (status, body) in [
            (0, nil),                                                    // no network
            (404, nil), (404, ""), (404, "<h1>404 Not Found</h1>"),      // a proxy in front of the gateway
            (404, #"{"detail":"Not Found"}"#),                           // no such route
            (404, #"{"detail":"Profile 'wren' does not exist."}"#),
            (404, #"{"detail":"Session not found or expired"}"#), (404, #"{"detail":[{"msg":"Session not found"}]}"#),
            (503, #"{"detail":"Session store is not initialized."}"#),
            (401, Self.deleted), (500, Self.deleted), (502, Self.deleted), (200, Self.deleted),
        ] as [(Int, String?)] {
            let gone = await ReplyCatchUp.confirmed(alerts, accounts: { [stored] }) { _, _ in (status, body.map { Data($0.utf8) }) }
            #expect(gone.isEmpty, "\(status) \(body ?? "no body")")
        }
    }

    @Test func signingOutWhileItAsksKeepsTheAlert() async throws {
        let alerts = try [alert("reply", "trip")]
        var accounts = [stored]
        let gone = await ReplyCatchUp.confirmed(alerts, accounts: { accounts }) { _, _ in
            accounts = []
            return (404, Data(Self.deleted.utf8))
        }
        #expect(gone.isEmpty)
    }
}
