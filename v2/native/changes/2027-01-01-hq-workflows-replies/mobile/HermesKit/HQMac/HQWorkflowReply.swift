import Foundation

extension HQWorkflows {
    /// Older Macs omit this field. Never send edited text with the old approval operation.
    nonisolated struct Reply: Decodable, Sendable {
        static let limit = 16_000
        static let warning = "Check the conversation first. Some or all of this reply may have arrived. Retries use the same text."
        let text: String
        let fixed: Bool
        let edited: Bool

        static func valid(_ text: String) -> Bool {
            text.utf16.count <= limit && !text.utf8.contains(0) &&
                !text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}"))).isEmpty
        }
    }

    /// The local draft belongs to the exact decision that opened it. Never rebase onto a poll.
    nonisolated struct ReplyReview: Identifiable, Sendable {
        let item: Item
        let run: Run
        let reply: Reply
        let route: Route
        var id: String { run.id }

        init?(_ detail: Detail) {
            guard let run = detail.run, run.status == "approval", run.step == run.definition.steps.count,
                  run.definition.delivery == "reply", let route = run.route, let reply = detail.reply else { return nil }
            self.item = detail.item
            self.run = run
            self.reply = reply
            self.route = route
        }

        func matches(_ current: Detail?) -> Bool {
            guard let current, !item.locked, !current.item.locked, let latest = ReplyReview(current) else { return false }
            return item.id == latest.item.id && item.agentId == latest.item.agentId && item.revision == latest.item.revision &&
                run.id == latest.run.id && run.version == latest.run.version && reply.fixed == latest.reply.fixed &&
                route == latest.route && run.input.utf8.elementsEqual(latest.run.input.utf8) && reply.text.utf8.elementsEqual(latest.reply.text.utf8)
        }

        func approval(_ text: String, current: Detail?) -> [String: JSONValue]? {
            guard matches(current), Reply.valid(text), !reply.fixed || text.utf8.elementsEqual(reply.text.utf8) else { return nil }
            var params = HQWorkflows.request("approveReply", item: item, run: run)
            params["replyText"] = .string(text)
            return params
        }
    }
}
