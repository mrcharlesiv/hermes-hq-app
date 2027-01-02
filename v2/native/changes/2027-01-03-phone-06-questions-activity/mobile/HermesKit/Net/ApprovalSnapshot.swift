import Foundation

/// Validated once, in reply order on the socket. Only local events carry this proof.
nonisolated struct ApprovalSnapshot: Sendable {
    let subscription: String?
    let confirmed: Set<String>
    let complete: Bool
    var preserved = Set<String>()
    // Local to the calling task and copied to its pending RPC. Never put this flag on the wire.
    @TaskLocal static var refreshing = false
    var approvalsOnly = false

    static func matches(_ result: JSONValue, profile: String?) -> Bool {
        (result["session_id"] == nil || result["session_id"]?.string?.isEmpty == false)
            && (result["profile"] == nil || result["profile"]?.string == (profile ?? "default"))
            && (result["execution_generation"] == nil || result["execution_generation"]?.int != nil)
    }

    static func admits(_ prompt: JSONValue, session: String, profile: String?, generation: Int?) -> Bool {
        guard let id = prompt["prompt_id"]?.string, !id.isEmpty,
              let stamp = prompt["execution_generation"]?.int, generation == nil || generation == stamp,
              prompt["session_id"] == nil || prompt["session_id"]?.string == session,
              prompt["profile"] == nil || prompt["profile"]?.string == (profile ?? "default") else { return false }
        if prompt["kind"] == "clarify" {
            let question: JSONValue = ["qid": .string(id), "question": prompt["question"] ?? .null,
                                       "choices": prompt["choices"] ?? []]
            guard let normalized = ClarifyText.normalize([question]).first,
                  prompt["multi_select"] == nil || prompt["multi_select"]?.bool != nil else { return false }
            return prompt["choices"] == nil || prompt["choices"]?.array?.count == (normalized.choices?.count ?? 0)
        }
        guard let choices = prompt["choices"]?.array, choices.allSatisfy({ $0.string?.isEmpty == false }),
              !ServerRequestCenter.offeredApprovalChoices(prompt).isEmpty else { return false }
        return true
    }
}
