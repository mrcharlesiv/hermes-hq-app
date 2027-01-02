import Testing
import UIKit
@testable import HermesHQNative

@MainActor
struct GoalReceiptTests {
    private let objective = "Plan the **garden**.\nList the seeds and when to plant them."
    private let help = """
    I'll keep working until the goal is done, you pause/clear it, or the budget is exhausted.
    Controls: /goal status · /goal pause · /goal resume · /goal clear
    After each turn, a judge model checks if the goal is done. Hermes keeps working until it is, you pause/clear it, or the budget is exhausted. Use /goal status, /goal show, /goal pause, /goal resume, /goal clear.
    """

    private func notice(_ output: String) -> ChatMessage {
        let text = SlashOutputRow.text(command: "/goal", output: output)
        return ChatMessage(id: "local-slash-1", role: .system, parts: [.text(text)], timestamp: nil, rowId: nil)
    }

    private func user(_ text: String) -> ChatMessage {
        ChatMessage(id: "sent", role: .user, parts: [.text(text)], timestamp: nil, rowId: 1)
    }

    private func rows(_ messages: [ChatMessage], openClaw: Bool = false, expanded: Set<String> = []) -> [ChatRow] {
        ChatRowBuilder.build(.init(messages: messages, isRunning: false, botName: "Ivy", expanded: expanded, openClaw: openClaw))
    }

    @Test func kickoffKeepsTheSentTextAndShowsOneGoal() async throws {
        let f = MenusFixtureChat()
        let command = "/goal " + objective
        let output = "⊙ Goal set (250-turn budget): \(objective)\n\(help)"
        f.script.on("slash.exec") { _, _ in
            ["type": "send", "notice": .string(output), "message": "Prepared prompt", "display": .string(command)]
        }
        f.script.on("prompt.submit") { _, _ in ["status": "streaming", "user_row_id": 7] }
        await f.session.performSlash(command, recordInput: true)
        try #require(await waitUntil { f.params("prompt.submit").count == 1 })
        #expect(f.params("prompt.submit").first?["text"] == "Prepared prompt")
        #expect(f.session.messages.filter { $0.role == .user }.map(\.plainText) == [command])
        let built = rows(f.session.messages)
        #expect(!built.contains { $0.messageId.hasPrefix(SlashOutputRow.idPrefix) })
        let bubbles = built.filter(\.isBubble)
        try #require(bubbles.count == 1)
        let row = bubbles[0]
        guard case .bubble(let goal) = row.kind else { Issue.record("Expected the goal bubble"); return }
        #expect(goal.goalTitle == "Goal · Up to 250 turns")
        #expect(goal.text == objective)
        for category in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let style = ChatStyle.make(category: category)
            for width: CGFloat in [320, 402, 768] {
                let layout = TextLayout.make(row, width: width, style: style)
                guard case .bubble(let bubble) = layout.content, let first = bubble.blocks.first,
                      case .text(let header) = first.block else { Issue.record("Missing header"); return }
                #expect(header.string.contains("Goal · Up to 250 turns"))
                #expect(bubble.copyText == objective)
                #expect(bubble.frame.minX >= 0 && bubble.frame.maxX <= width)
            }
        }
    }

    @Test func historyAndLegacyLimits() throws {
        let sent = user("/goal " + objective)
        let cases: [([ChatMessage], String)] = [
            ([], "Goal"), ([notice("⊙ Goal set: \(objective)")], "Goal"),
            ([notice("Goal set (1-turn budget): \(objective)")], "Goal · Up to 1 turn"),
        ]
        for (previous, title) in cases {
            let built = rows(previous + [sent])
            try #require(built.count == 1)
            guard case .bubble(let goal) = built[0].kind else { Issue.record("Expected a goal"); return }
            #expect(goal.goalTitle == title)
            #expect(goal.text == objective)
        }
        #expect(sent.plainText == "/goal " + objective)
        #expect(GoalReceipt.objective("/goal -- pause for a break") == "pause for a break")
        #expect(GoalReceipt.objective("/goal help") == nil)
        #expect(GoalReceipt.objective("/goal Help me plan a garden") == "Help me plan a garden")
        let legacy = rows([notice("⊙ Goal set: \(objective)"), user(objective)])
        #expect(legacy.count == 1)
        #expect(GoalReceipt.objective("/goal status") == nil)
    }

    @Test func receiptFoldsWhenTheBubbleArrivesLater() throws {
        let words = String(repeating: "Leave room for flowers. ", count: 40) + "List the tools."
        let receipt = notice("⊙ Goal set (20-turn budget): " + words)
        var input = ChatRowBuilder.Input(messages: [receipt], isRunning: false, botName: "Ivy", expanded: [])
        var model = ChatRowModel()
        model.rebuildAll(input, syncMessages: 10, oldestShown: nil)
        #expect(model.allRows.contains { $0.messageId == receipt.id })
        input.messages.append(user("/goal " + words))
        model.rebuildNewest(input, touching: ["sent"])
        try #require(model.allRows.count == 1)
        let row = try #require(model.allRows.first)
        let layout = TextLayout.make(row, width: 320, style: .make(category: .large))
        guard case .bubble(let bubble) = layout.content else { Issue.record("Expected a bubble"); return }
        #expect(bubble.showMoreFrame != nil && bubble.copyText == words)
        let cell = ChatBubbleCell(style: .default, reuseIdentifier: nil)
        cell.configure(row, layout: layout)
        let element = try #require(cell.contentView.subviews.compactMap { $0 as? SpokenLabelView }.first)
        #expect(element.accessibilityLabel == "Goal · Up to 20 turns. You said: " + words)
        #expect(cell.accessibilityActionNamesByElement.first?.contains("Show More") == true)
        input.expanded = [row.id]
        model.rebuildNewest(input, touching: ["sent"])
        let expanded = try #require(model.allRows.first)
        #expect(TextLayout.make(expanded, width: 320, style: .make(category: .large)).height > layout.height)
    }

    @Test func keepUniqueDetailsAndRespectCommandBoundaries() throws {
        let contract = "⊙ Goal set (12-turn budget): \(objective)\nCompletion contract:\nVerify the calendar."
        for extra in [[], [user("/goal " + objective)], [user("Other message")]] {
            let built = rows([notice(contract)] + extra, expanded: ["local-slash-1|slash"])
            guard case .backgroundResult(let result) = built.first?.kind else { Issue.record("Expected details"); return }
            #expect(result.expanded && result.result.contains("Verify the calendar."))
        }
        for output in ["Goal paused", "Goal resumed", "error: Invalid goal", "warning: read only", SlashResults.queuedLine] {
            let built = rows([notice(output)])
            guard case .slashOutput("/goal", let words, _) = built.first?.kind else { Issue.record("Missing command output"); return }
            #expect(words == output)
        }
        for words in ["/goal", "/goal status", "/goal show", "/goal pause", "/goal resume", "/goal clear",
                      "/goal add a step", "/goal remove 1", "/goal subgoals",
                      "/goal continue building", "/goal gate list", "/goalpost text", "Try /goal today"] {
            #expect(GoalReceipt.objective(words) == nil)
        }
        let literal = rows([user("/goal " + objective)], openClaw: true)
        guard case .bubble(let bubble) = literal.first?.kind else { Issue.record("Missing user text"); return }
        #expect(bubble.goalTitle == nil && bubble.text == "/goal " + objective)
    }

    @Test func onlyFoldWhenTheBubbleCanCarryTheEntireReceipt() throws {
        let sent = user("/goal " + objective)
        let first = "⊙ Goal set (20-turn budget): " + objective
        var input = ChatRowBuilder.Input(messages: [notice(first), sent], isRunning: false, botName: "Ivy", expanded: [])
        input.media.attachments[sent.id] = [.init(kind: .file, source: .gateway(path: "/fixture/garden.txt"), name: "garden.txt")]
        #expect(ChatRowBuilder.build(input).contains { $0.messageId == "local-slash-1" })
        let extra = first + "\n" + help + " Check the connection before continuing."
        let built = rows([notice(extra), sent])
        guard case .backgroundResult(let detail) = built.first?.kind else { Issue.record("Lost warning"); return }
        #expect(detail.result.hasSuffix("Check the connection before continuing."))
    }
}
