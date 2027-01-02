import Foundation
import Testing
@testable import HermesHQNative

@Suite struct SilentReportTests {
    @Test @MainActor func storedReportAndPreview() {
        let rows: [JSONValue] = [
            ["id": 1, "role": "assistant", "content": "The gate needs a new hinge."],
            ["id": 2, "role": "user", "display_kind": "scheduled_wake", "content": "Check the garden."],
            ["id": 3, "role": "assistant", "content": "All beds watered.\n\n[SILENT]"],
        ]
        let shown = TranscriptWiringTests.rows(Hydration.fold(rows).messages)
        #expect(TranscriptWiringTests.bubbles(shown).map(\.text) == ["The gate needs a new hinge."])
        #expect(SessionLatestRules.latest(rows) == "The gate needs a new hinge.")
        #expect(RosterPreview.cleanPreviewText("All beds watered.\n\n[SILENT]").isEmpty)
    }

    @Test @MainActor func markedDeliveryHasNoClockRowOrBubble() {
        let delivery = "[Cron delivery: Garden]\nDid the sprinklers run?\n[SILENT]"
        let rows = TranscriptWiringTests.rows([ChatMessage(id: "job", role: .user, parts: [.text(delivery)])])
        #expect(rows.isEmpty)
        #expect(SessionLatestRules.latest([["role": "user", "content": .string(delivery)]]) == nil)
        #expect(SessionLatestRules.latest([["role": "user", "content": "Explain this line.\n[SILENT]"]]) == "Explain this line. [SILENT]")
    }

    @Test @MainActor func storedReportKeepsItsTool() {
        let rows: [JSONValue] = [
            ["id": 1, "role": "user", "content": "Check the garden."],
            ["id": 2, "role": "assistant", "content": "Watered.\n[SILENT]",
             "tool_calls": [["id": "c", "function": ["name": "terminal", "arguments": "{}"]]]],
            ["id": 3, "role": "tool", "tool_call_id": "c", "tool_name": "terminal", "content": "ok"],
        ]
        let shown = TranscriptWiringTests.rows(Hydration.fold(rows).messages)
        #expect(TranscriptWiringTests.bubbles(shown).map(\.text) == ["Check the garden."])
        #expect(shown.contains { if case .toolRun = $0.kind { return true } else { return false } })
    }

    @Test func longLiveReplyKeepsItsToolAndDropsSplitMarker() {
        let tool = ToolCall(id: "c", name: "terminal", title: "Checked", argsText: "{}", summary: "ok", state: .done, durationSeconds: 1)
        let report = String(repeating: "Watered. ", count: 80)
        let reply = ChatMessage(id: "a", role: .assistant, parts: [.tool(tool), .text(report + "\r\n  [sil"), .text("ent] \n")])
        let shown = TimelineNotes.resolve([reply])[0]
        #expect(shown.silentNote)
        #expect(shown.parts.count == 1)
        #expect(shown.plainText.isEmpty)
    }

    @Test func examplesAndRequestsStayVisible() {
        let request = ChatMessage(id: "u", role: .user, parts: [.text("Explain this line.\n[SILENT]")])
        #expect(TimelineNotes.resolve([request]) == [request])
        for text in ["Use [SILENT]", "Example:\n`[SILENT]`", "First\n[SILENT]\nLast", "Report\n[SILENT", "Report\nNO_REPLY"] {
            #expect(!Hydration.isSilentWords(text))
        }
    }
}
