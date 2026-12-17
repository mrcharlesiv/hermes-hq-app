import Foundation

/// A socket may be ready for RPCs without this actor having attached to a session.
/// The snapshot is published as a unit; never infer authority again from latestReady.
nonisolated struct ApprovalSocket: Sendable {
    enum Dialect: String, Codable, Sendable { case authority, exactSidecar, rawOnly, openClaw }
    struct Route: Hashable, Sendable {
        let session: String
        let profile: String?
    }
    struct Context: Codable, Hashable, Sendable {
        let epoch: Int
        let dialect: Dialect
        let profile: String?
        let subscription: String?
    }
    let epoch: Int
    let dialect: Dialect
    var subscriptions: [Route: String] = [:]
    // Shared by copies of this socket snapshot only. Unqualified live srqs can be
    // adopted by one bound route, never guessed from the last focused profile.
    let bindings = Locked<Set<Route>>([])

    func uniqueRoute(_ session: String) -> Route? {
        let owners = bindings.value.union(subscriptions.keys).filter { $0.session == session }
        return owners.count == 1 ? owners.first : nil
    }

    static func negotiated(_ ready: JSONValue, epoch: Int) -> Self {
        // No pinned sidecar advertises exact request_id matching. Handshake resumption
        // is unrelated; never send an answer to find out whether a peer uses FIFO.
        let dialect: Dialect = ready["session_authority"]?.bool == true ? .authority : .rawOnly
        return Self(epoch: epoch, dialect: dialect)
    }

    func context(_ session: String, profile: String?) -> Context {
        Context(epoch: epoch, dialect: dialect, profile: profile,
                subscription: subscriptions[Route(session: session, profile: profile)])
    }
}

/// The decision owns its transport and its receipt contract. No generic RPC parameter
/// dictionary is converted between dialects. Only a proven non-send releases a reservation.
nonisolated struct ApprovalDecision: Sendable {
    enum Path: Sendable {
        case authority(generation: Int)
        case exactSidecar(reason: String?)
        case raw(id: String, reason: String?)
        case hosted(room: String, member: String, task: String, generation: Int)
        case openClaw(kind: String, incarnation: String)
    }
    let account: String
    let socket: ApprovalSocket.Context
    let session: String
    let request: String
    let choice: ApprovalChoice
    let path: Path
    var rawGeneration: Int?
    var deadline: Date?
    var digest: String?
    /// Revoked synchronously when the displayed incarnation changes while crossing actors.
    let valid = Locked(true)

    func permits(_ current: ApprovalSocket?) -> Bool {
        guard valid.value, !Task.isCancelled, !request.isEmpty, !session.isEmpty,
              deadline.map({ $0 > Date() }) ?? true, let current,
              socket == current.context(session, profile: socket.profile) else { return false }
        switch path {
        case .authority: return socket.dialect == .authority && socket.subscription != nil
        case .exactSidecar: return socket.dialect == .exactSidecar
        case .raw(let id, _):
            return socket.dialect != .openClaw && !id.isEmpty && (socket.dialect != .authority || (socket.subscription != nil && rawGeneration != nil))
        case .hosted(let room, let member, let task, _):
            return socket.profile != nil && !room.isEmpty && !member.isEmpty && !task.isEmpty
                && (choice == .once || choice == .deny) && socket.dialect != .openClaw
        case .openClaw: return false // Review only, including decisions captured by older UI.
        }
    }

    enum Frame {
        case response(String, JSONValue)
        case rpc(String, JSONValue)
    }
    var frame: Frame {
        var p: [String: JSONValue] = ["choice": .string(choice.rawValue)]
        switch path {
        case .raw(let id, let reason):
            if let reason { p["reason"] = .string(reason) }
            return .response(id, .object(p))
        case .openClaw(let kind, _):
            return .rpc("approval.resolve", ["id": .string(request), "kind": .string(kind),
                                              "decision": .string(openClawDecision)])
        case .hosted(let room, let member, let task, let generation):
            p["profile"] = socket.profile.map(JSONValue.string)
            p["room_id"] = .string(room)
            p["member_id"] = .string(member)
            p["task_id"] = .string(task)
            p["execution_generation"] = .number(Double(generation))
            p["request_id"] = .string(request)
            return .rpc("groups.approve", .object(p))
        case .authority(let generation):
            p["prompt_id"] = .string(request)
            p["execution_generation"] = .number(Double(generation))
        case .exactSidecar(let reason):
            p["request_id"] = .string(request)
            p["all"] = false
            if let reason { p["reason"] = .string(reason) }
        }
        p["session_id"] = .string(session)
        p["profile"] = socket.profile.map(JSONValue.string)
        return .rpc("approval.respond", .object(p))
    }

    var openClawDecision: String {
        switch choice { case .once, .session: "allow-once"; case .always: "allow-always"; case .deny: "deny" }
    }

    func outcome(_ result: JSONValue) -> ServerRequestCenter.AnswerOutcome {
        switch path {
        case .authority: return canonical(result)
        case .raw: return .unconfirmed
        case .exactSidecar: return legacy(result)
        case .hosted:
            guard result["approved"]?.bool == true, let receipt = result["result"] else { return .unconfirmed }
            return receipt["status"] == nil ? legacy(receipt) : canonical(receipt)
        case .openClaw(let kind, _):
            guard let terminal = result["approval"], terminal["id"]?.string == request,
                  terminal["presentation"] != nil, OpenClawTranslation.approvalKind(terminal) == kind else { return .unconfirmed }
            if terminal["status"] == "expired" { return .expired }
            if terminal["status"] == "cancelled" || result["applied"]?.bool == false { return .gone }
            guard result["applied"]?.bool == true,
                  terminal["decision"]?.string == openClawDecision,
                  terminal["status"]?.string == (choice == .deny ? "denied" : "allowed") else { return .unconfirmed }
            return .accepted
        }
    }

    private func canonical(_ receipt: JSONValue) -> ServerRequestCenter.AnswerOutcome {
        guard receipt["prompt_id"]?.string == request else { return .unconfirmed }
        switch receipt["status"]?.string {
        case "resolved": return .accepted
        case "already_resolved", "not_found": return .gone
        case "expired": return .expired
        default: return .unconfirmed
        }
    }

    private func legacy(_ receipt: JSONValue) -> ServerRequestCenter.AnswerOutcome {
        if let id = receipt["request_id"]?.string, id != request { return .unconfirmed }
        if receipt["status"] == "expired" { return .expired }
        if receipt["resolved"] == 0 || receipt["status"] == "not_found" { return .gone }
        return receipt["resolved"] == 1 ? .accepted : .unconfirmed
    }
}
