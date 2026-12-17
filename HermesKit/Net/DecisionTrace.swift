import Foundation

/// One diagnostic per actual send, including loss of the reply. Never retain or
/// interpolate free text (answer, denial reason, command, peer error or params).
nonisolated struct DecisionTrace: Sendable {
    let fields: String
    let decision: ApprovalDecision?
    let prompt: String

    init(id: String, method: String, epoch: Int, session: String, profile: String, generation: Int?,
         prompt: String, decision: ApprovalDecision?, skip: Bool = false) {
        self.decision = decision
        self.prompt = prompt
        let choice = decision?.choice.rawValue ?? (skip ? "skip" : "answer")
        let generationTag = generation.map(String.init) ?? "-"
        fields = "decision wire rpc_id=\(id) method=\(method) session=\(AppLog.tag(session)) profile=\(AppLog.tag(profile)) generation=\(generationTag) prompt_id=\(AppLog.tag(prompt)) choice=\(choice) epoch=\(epoch)"
    }

    func line(_ result: Result<JSONValue, Error>) -> String {
        switch result {
        case .success(let value):
            let receipt = decision.map { String(describing: $0.outcome(value)) }
                ?? (value["status"] == "resolved" && value["prompt_id"]?.string == prompt ? "accepted" : "unconfirmed")
            return "\(fields) result=ok receipt=\(receipt)"
        case .failure(let error):
            let code = (error as? RPCError).map { String($0.code) } ?? (error is CancellationError ? "cancelled" : "transport")
            return "\(fields) result=\(code) receipt=unconfirmed"
        }
    }

    func record(_ result: Result<JSONValue, Error>) { AppLog.note("rpc", line(result)) }
}
