import Foundation
import Testing
@testable import HermesHQNative

@MainActor struct HQWorkflowReplyTests {
    private typealias Flow = HQWorkflows

    private func detail() throws -> Flow.Detail {
        let draft: JSONValue = [
            "name": "Orchard", "trigger": "slack", "cron": "", "channel": "garden", "sender": "ivy", "delivery": "reply",
            "steps": [["botId": "otto", "prompt": "Describe", "contains": "", "approval": false]]
        ]
        let wire: JSONValue = [
            "item": ["id": "orchard", "agentId": "otto", "revision": 4, "enabled": true, "name": "Orchard",
                     "waiting": 1, "busy": true, "locked": false],
            "definition": draft, "runs": [],
            "run": ["id": "pear", "version": 9, "status": "approval", "step": 1, "definition": draft, "input": "When?",
                    "route": ["platform": "slack", "eventId": "fruit", "channel": "garden", "thread": "trees", "sender": "ivy"],
                    "history": [["step": 0, "state": "done", "text": "On Friday"]]],
            "reply": ["text": "On Friday", "fixed": false, "edited": false]
        ]
        return try JSONDecoder().decode(Flow.Detail.self, from: wire.encoded())
    }

    @Test func onlyTheVisibleFinalDecisionCarriesExactText() throws {
        let current = try detail()
        let review = try #require(Flow.ReplyReview(current))
        #expect(review.route.thread == "trees")
        #expect(review.run.history.first?.text == "On Friday")
        let text = "  Apples 🍎\n\nOn Saturday.  "
        let params = try #require(review.approval(text, current: current))
        #expect(params["op"]?.string == "approveReply")
        #expect(params["id"]?.string == "orchard" && params["agentId"]?.string == "otto")
        #expect(params["version"]?.int == 9 && params["revision"]?.int == 4 && params["runId"]?.string == "pear")
        #expect(params["replyText"]?.string == text)
        #expect(params["route"] == nil && params["definition"] == nil)
        #expect(Flow.Reply.valid(String(repeating: "🍎", count: 8_000)))
        for bad in ["", " \n ", "A\0B", String(repeating: "🍎", count: 8_001)] {
            #expect(review.approval(bad, current: current) == nil)
        }
    }

    @Test func staleLockedAndUnsupportedDecisionsCannotBeEdited() throws {
        let current = try detail()
        let review = try #require(Flow.ReplyReview(current))
        var changed = current
        changed.item.revision += 1
        #expect(review.approval("New", current: changed) == nil)
        changed = current
        changed.run?.version += 1
        #expect(review.approval("New", current: changed) == nil)
        changed = current
        changed.run?.id = "other"
        #expect(!review.matches(changed))
        changed = current
        changed.run?.route?.thread = "elsewhere"
        #expect(!review.matches(changed))
        changed = current
        changed.item.locked = true
        #expect(!review.matches(changed))
        changed = current
        changed.run?.step = 0
        #expect(Flow.ReplyReview(changed) == nil)
        changed = current
        changed.reply = nil
        #expect(Flow.ReplyReview(changed) == nil)
        #expect(!review.matches(changed))
        changed.reply = .init(text: "café", fixed: true, edited: true)
        let retry = try #require(Flow.ReplyReview(changed))
        #expect(retry.approval("cafe\u{301}", current: changed) == nil)
        #expect(retry.approval("café", current: changed)?["replyText"]?.string == "café")
    }
}
