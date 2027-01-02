import Foundation

/// A legacy response frame has no receipt. Hermes removes the transport ID
/// before resolving the queue entry. Check both, in that order, on one socket.
/// Neither a turn end nor an unsolicited replay can prove closure.
@MainActor struct LegacyApprovalProbe {
    typealias Entry = ServerRequestCenter.Entry
    let route: ApprovalSocket.Route
    let context: ApprovalSocket.Context
    let candidates: [Entry]

    init?(route: ApprovalSocket.Route, socket: ApprovalSocket?, entries: [Entry]) {
        guard let socket, socket.dialect == .rawOnly else { return nil }
        let context = socket.context(route.session, profile: route.profile)
        let candidates = entries.filter {
            $0.kind == .approval && $0.srqOpen && $0.sessionId == route.session && $0.approvalContext == context
                && $0.immutableRequestId?.isEmpty == false && ($0.state == .open || $0.state == .unconfirmed)
        }
        guard !candidates.isEmpty else { return nil }
        self.route = route
        self.context = context
        self.candidates = candidates
    }

    private func scoped(_ value: JSONValue) -> Bool {
        value.object != nil && (value["profile"] == nil || value["profile"]?.string == (route.profile ?? "default"))
            && (value["execution_generation"] == nil || value["execution_generation"]?.int != nil)
            && (value["session_id"] == nil || value["session_id"]?.string == route.session)
            && (value["truncated"] == nil || value["truncated"] == false)
            && (value["partial_requests"] == nil || value["partial_requests"] == false)
    }

    /// nil means incomplete, not empty. A live alias also protects the queue ID.
    func closed(after result: JSONValue?, client: any GatewayClient) async -> [Entry]? {
        guard let result, scoped(result), result["truncated"] == false, result["events"]?.array?.isEmpty == true,
              let rows = result["open_requests"]?.array,
              let socket = client.approvalSocket, socket.context(route.session, profile: route.profile) == context else { return nil }
        if let epoch = client.latestReady?["replay_epoch"]?.string, result["epoch"]?.string != epoch { return nil }
        var transports = Set<String>(), requests = Set<String>()
        for row in rows {
            guard let id = row["id"]?.string, !id.isEmpty, transports.insert(id).inserted,
                  let method = row["method"]?.string, !method.isEmpty,
                  let params = row["params"], scoped(params) else { return nil }
            if method == "approval" {
                guard let request = params["request_id"]?.string, !request.isEmpty else { return nil }
                requests.insert(request)
            }
        }
        let absent = candidates.filter { !transports.contains($0.id) && !requests.contains($0.immutableRequestId ?? "") }
        guard !absent.isEmpty else { return [] }
        var params: [String: JSONValue] = ["session_id": .string(route.session)]
        params["profile"] = route.profile.map(JSONValue.string)
        guard let queue = try? await client.call("approval.pending", .object(params), timeout: .seconds(10)),
              scoped(queue), let pending = queue["approvals"]?.array else { return nil }
        for item in pending {
            guard scoped(item), let request = item["request_id"]?.string, !request.isEmpty else { return nil }
            requests.insert(request)
        }
        return absent.filter { !requests.contains($0.immutableRequestId ?? "") }
    }
}
