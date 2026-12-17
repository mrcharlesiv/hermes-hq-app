// Answers to server→client requests (spec 1x §2.3): a JSON-RPC response with the request's string id and `result` or
// `error`, never a `method` key. Plus the `open_requests` interception of resume/activate/events.since results (§2.4).

import Foundation

nonisolated extension RPCFrame {
    /// `{"jsonrpc":"2.0","id":"srq-…","result":<result>}`.
    static func response(id: String, result: JSONValue) -> String {
        encodeAnswer(["jsonrpc": "2.0", "id": .string(id), "result": result])
    }

    /// `{"jsonrpc":"2.0","id":"srq-…","error":{"code":<code>,"message":<message>}}`.
    static func errorResponse(id: String, code: Int, message: String) -> String {
        encodeAnswer(["jsonrpc": "2.0", "id": .string(id),
                      "error": ["code": .number(Double(code)), "message": .string(message)]])
    }

    private static func encodeAnswer(_ value: JSONValue) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

/// `open_requests` re-delivery (spec 1x §2.4): what the connection yields, in order, before the caller of a
/// `session.resume` / `session.activate` / `session.events.since` sees its result. Pure, so it is unit-tested.
nonisolated enum OpenRequestsIntercept {
    static let methods: Set<String> = ["session.resume", "session.activate", "session.events.since"]

    /// One replayed `hq.server_request` per `open_requests` entry, then one `hq.open_requests`. `epoch` is the socket's.
    /// A result that isn't an object (an error answer never reaches here) yields nothing.
    static func events(method: String, params: JSONValue, result: JSONValue, epoch: Int, includeApprovals: Bool = true) -> [GatewayEvent] {
        guard methods.contains(method) || (method == "session.create" && result["prompts"] != nil), result.object != nil else { return [] }
        let session = result["session_id"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? params["session_id"]?.string ?? ""
        guard !session.isEmpty else { return [] }
        var out: [GatewayEvent] = []
        var ids: [JSONValue] = []
        for item in result["open_requests"]?.array ?? [] {
            guard let id = item["id"]?.string, let requestMethod = item["method"]?.string else { continue }
            let requestParams = item["params"] ?? .object([:])
            let owner = requestParams["session_id"]?.string ?? session
            if requestMethod == "approval", !includeApprovals || owner != session { continue }
            ids.append(.string(id))
            out.append(GatewayEvent(type: LocalEvent.serverRequest, sessionId: owner, seq: nil,
                                    payload: ["id": .string(id), "method": .string(requestMethod), "params": requestParams,
                                              "replayed": true, "epoch": .number(Double(epoch))]))
        }
        // Resume carries the exact pending prompts. approval.pending lacks their generation,
        // edit and timeout. Never turn a session generation into prompt evidence.
        var promptIds: [JSONValue]?
        var approvals: [JSONValue] = []
        if let prompts = result["prompts"]?.array {
            promptIds = []
            for prompt in prompts {
                guard let id = prompt["prompt_id"]?.string, !id.isEmpty else { continue }
                if prompt["kind"] == "approval" {
                    guard includeApprovals, let generation = prompt["execution_generation"]?.int,
                          result["execution_generation"]?.int.map({ $0 == generation }) ?? true else { continue }
                    approvals.append(.string(id))
                    out.append(GatewayEvent(type: "approval.request", sessionId: session, seq: nil, payload: prompt,
                                            generation: generation))
                    continue
                }
                guard prompt["kind"] == "clarify" else { continue }
                promptIds?.append(.string(id))
                out.append(GatewayEvent(type: "clarify.request", sessionId: session, seq: nil, payload: prompt))
            }
        }
        let pending = includeApprovals ? result["pending_approval"].flatMap { $0.object != nil ? $0 : nil } ?? .null : .null
        var payload: JSONValue = ["session_id": .string(session), "ids": .array(ids), "pending_approval": pending,
                                  "method": .string(method), "epoch": .number(Double(epoch))]
        if let promptIds, case .object(var o) = payload {
            o["prompt_ids"] = .array(promptIds)
            if includeApprovals { o["approval_ids"] = .array(approvals) }
            payload = .object(o)
        }
        out.append(GatewayEvent(type: LocalEvent.openRequests, sessionId: session, seq: nil, payload: payload))
        for i in out.indices {
            out[i].socketEpoch = epoch
            // An unscoped probe is not an attachment to the default profile. Preserve
            // nil so the raw request needs its own profile or a unique binding.
            if method != "session.events.since" || params["profile"]?.string != nil {
                out[i].route = ApprovalSocket.Route(session: out[i].sessionId, profile: params["profile"]?.string)
            }
        }
        return out
    }
}

/// [questions] The live client answers server requests on its current socket (LiveGatewayClient.swift).
extension LiveGatewayClient: ServerRequestAnswering {}
