// Authority rename is metadata-only: a revision fence, not a legacy session.title call.
import Foundation

nonisolated enum TitleMutation {
    private static let pending = Locked<[String: SessionWrite.Identity]>([:])

    static func send(_ client: any GatewayClient, session: String, profile: String?, title: String) async throws -> JSONValue {
        var scope: [String: JSONValue] = ["session_id": .string(session), "omit_messages": true]
        if let profile { scope["profile"] = .string(profile) }
        let resumed = try await client.call("session.resume", .object(scope), timeout: .seconds(20))
        let owner = resumed["session_id"]?.nonEmptyString ?? session
        let key = [client.account.id, profile ?? "", owner, title].joined(separator: "\u{1F}")
        let identity: SessionWrite.Identity
        if let kept = pending.value[key] {
            identity = kept
        } else if let revision = whole(resumed["revision"]) {
            identity = SessionWrite.Identity(requestId: UUID().uuidString.lowercased(), revision: revision, generation: nil)
        } else if case .identity(let snapshot) = try await SessionWrite.snapshot(client, id: owner, profile: profile) {
            identity = snapshot
        } else {
            throw MenusError("This chat isn’t ready to rename yet. Try again in a moment.")
        }
        pending.mutate { $0[key] = identity }
        var params: [String: JSONValue] = [
            "session_id": .string(owner), "request_id": .string(identity.requestId),
            "expected_revision": .number(Double(identity.revision)), "operation": "rename",
            "payload": ["title": .string(title)],
        ]
        if let profile { params["profile"] = .string(profile) }
        do {
            let receipt = try await client.call("session.mutate", .object(params), timeout: .seconds(30))
            pending.mutate { $0[key] = nil }
            return receipt
        } catch let error as RPCError where error.isTimeout || error.isConnectionLost {
            // Retry the same intent and fence after an uncertain outcome, never apply it a second time.
            throw error
        } catch {
            pending.mutate { $0[key] = nil }
            throw error
        }
    }

    private static func whole(_ value: JSONValue?) -> Int? {
        guard case .number(let n)? = value, n >= 0, n.rounded() == n, n < 9.007e15 else { return nil }
        return Int(n)
    }
}
