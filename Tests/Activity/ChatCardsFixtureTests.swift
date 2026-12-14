// The plugin's own answers (captured from the Kanban plugin's `/board` and `/boards` handlers on a scratch board: one
// card made by a chat, one blocked, one made on the board) decode into the chat-cards store's world.

import Foundation
import Testing
@testable import HermesHQNative

struct ChatCardsFixtureTests {
    private func fixture(_ name: String) throws -> JSONValue {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/kanban/\(name)")
        return try JSONValue.parse(try Data(contentsOf: url))
    }

    @Test func theRealBoardAnswerCarriesTheChatThatMadeEachCard() throws {
        let board = KanbanBoard(json: try fixture("plugin-board.json"))
        #expect(board.serverNow != nil)
        let stamped = board.allTasks.filter { $0.sessionId == "local-demo0001" }
        #expect(stamped.count == 2)
        #expect(board.allTasks.filter { $0.sessionId == nil }.count == 1, "a card made on the board has no chat")
        let blocked = try #require(stamped.first { $0.status == "blocked" })
        #expect(blocked.title == "Pick the price layout")
        let cards = board.allTasks.filter { ChatCardRules.tracked($0) }
        #expect(cards.map(\.status) == ["ready"], "the blocked card is not shown; the board-made one has no chat")
        #expect(board.allTasks.allSatisfy { $0.parentCount == 0 }, "the real answer carries link_counts")
    }

    @Test func theRealBoardsAnswerCarriesCounts() throws {
        let boards = KanbanBoards(json: try fixture("plugin-boards.json"))
        let meta = try #require(boards.boards.first)
        #expect(meta.counts == ["blocked": 1, "ready": 2])
        #expect(meta.total == 3)
    }
}
