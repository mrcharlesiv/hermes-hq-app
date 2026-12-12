// Authority rewind matches Desktop's canonical-protocol and slash-session-commands adapters.
// The target user row AND every active row after it are archived, not filesystem changes.
// The receipt returns target_message.content (the typed ask), rewound_count, revision and execution_generation.
import Foundation

@MainActor enum RewindMutation {
    enum Intent: Equatable {
        case undo(Int), retry, submit(Int, String)
    }
    struct Pending {
        var intent: Intent
        var params: JSONValue
        var receipt: JSONValue?
    }
    private static var pending: [String: Pending] = [:]
    static func resetPending() { pending.removeAll() }
    private static func key(_ client: any GatewayClient, _ profile: String?, _ session: String) -> String {
        [client.account.id, profile ?? "", session].joined(separator: "\u{1f}")
    }

    /// Only plain, unannotated text can be replayed losslessly. Match Desktop's retryText.
    static func text(_ content: JSONValue?) -> String? {
        if let string = content?.string { return string }
        guard let parts = content?.array else { return nil }
        var result = ""
        for part in parts {
            if let string = part.string { result += string; continue }
            guard let object = part.object, Set(object.keys) == ["type", "text"],
                  ["text", "input_text", "output_text"].contains(part["type"]?.string ?? ""),
                  let string = part["text"]?.string else { return nil }
            result += string
        }
        return result
    }

    static func isUserTurn(_ row: JSONValue) -> Bool {
        guard row["role"]?.string == "user", let id = row["row_id"]?.positiveInt, id > 0,
              row["archived"]?.bool != true else { return false }
        let kind = row["display_kind"]?.string ?? ""
        guard kind.isEmpty || kind == "steer" else { return false }
        let content = row["content"]?.string ?? ""
        return !["[CONTEXT COMPACTION", "[CONTEXT SUMMARY]:", "[END OF PRIOR CONTEXT"].contains(where: content.contains)
    }

    static func resume(_ client: any GatewayClient, session: String, profile: String?) async throws -> JSONValue {
        var scope: [String: JSONValue] = ["session_id": .string(session)]
        if let profile { scope["profile"] = .string(profile) }
        let snapshot = try await client.call("session.resume", .object(scope), timeout: .seconds(30))
        guard snapshot["messages"]?.array != nil, snapshot["messages_omitted"]?.bool != true else {
            throw MenusError("Hermes didn’t return the full chat history.")
        }
        return snapshot
    }

    /// Resolve uncertain requests BEFORE reading history: the first cut may already have removed the target.
    /// A different intent cannot silently spend the unresolved cut. Explicit refusals never auto-rebase a cut.
    static func send(_ client: any GatewayClient, session: String, profile: String?, intent: Intent) async throws -> JSONValue {
        let key = key(client, profile, session)
        if let kept = pending[key] {
            guard kept.intent == intent else { throw MenusError("Try the previous rewind again first; its outcome isn’t confirmed yet.") }
            if let receipt = kept.receipt { return receipt }
        } else {
            let snapshot = try await resume(client, session: session, profile: profile)
            guard let owner = snapshot["session_id"]?.nonEmptyString else { throw MenusError.loading }
            let rows = (snapshot["messages"]?.array ?? []).filter(isUserTurn)
            let target: JSONValue?
            switch intent {
            case .undo(let n): target = n > 0 && rows.count >= n ? rows[rows.count - n] : nil
            case .retry: target = rows.last
            case .submit(let row, _): target = rows.first { $0["row_id"]?.positiveInt == row }
            }
            guard let target, let row = target["row_id"]?.positiveInt else { throw MenusError("No saved user turn to rewind.") }
            // Fail before destructive mutation for media or annotated inputs, including message actions.
            guard let text = text(target["content"]), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  VoiceMemo.parse(text) == nil,
                  !text.contains("@image:"), !text.contains("@file:") else {
                throw MenusError("This turn contains media or annotated input and can’t be replayed as plain text.")
            }
            var revision = whole(snapshot["revision"])
            var generation = whole(snapshot["execution_generation"])
            if revision == nil || generation == nil,
               case .identity(let fences) = try await SessionWrite.snapshot(client, id: owner, profile: profile) {
                revision = revision ?? fences.revision
                generation = generation ?? fences.generation
            }
            guard let revision, let generation else { throw MenusError("This chat isn’t ready to rewind yet.") }
            var params: [String: JSONValue] = [
                "session_id": .string(owner), "request_id": .string(UUID().uuidString.lowercased()),
                "expected_revision": .number(Double(revision)), "expected_generation": .number(Double(generation)),
                "operation": "rewind", "payload": ["target_message_id": .number(Double(row))],
            ]
            if let profile { params["profile"] = .string(profile) }
            pending[key] = Pending(intent: intent, params: .object(params))
        }
        guard let request = pending[key] else { throw MenusError.loading }
        let answer: JSONValue
        do {
            answer = try await client.call("session.mutate", request.params, timeout: .seconds(60))
        } catch let error as RPCError where !error.isTimeout && !error.isConnectionLost {
            pending[key] = nil
            throw error
        } catch {
            // Includes cancellation/transport errors: an unanswered write must retain its exact identity.
            throw error
        }
        guard answer["operation"]?.string == "rewind", answer["session_id"] == request.params["session_id"],
              answer["rewound_count"]?.positiveInt != nil,
              answer["target_message"]?["id"] == request.params["payload"]?["target_message_id"],
              text(answer["target_message"]?["content"]) != nil else {
            throw MenusError("The rewind wasn’t confirmed. Try the same action again to check its receipt.")
        }
        pending[key]?.receipt = answer
        return answer
    }

    static func acknowledge(_ client: any GatewayClient, session: String, profile: String?) {
        pending[key(client, profile, session)] = nil
    }
    private static func whole(_ value: JSONValue?) -> Int? {
        guard case .number(let n)? = value, n >= 0, n.rounded() == n, n < 9.007e15 else { return nil }
        return Int(n)
    }
}
