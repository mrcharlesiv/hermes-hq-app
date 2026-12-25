import Foundation
import Testing
@testable import HermesWatch

// Made-up text only (example.com).

@MainActor @Suite("Watch rich text: parse cache") struct WatchRichCacheTests {
    @Test func aSecondLookOfTheSameMessageDoesNotParse() {
        let cache = WatchRichCache()
        let first = cache.document(id: "m1", text: "# Plan\n\nA **short** note.")
        #expect(first != nil)
        #expect(cache.parses == 1)
        let again = cache.document(id: "m1", text: "# Plan\n\nA **short** note.")
        #expect(again != nil)
        #expect(cache.parses == 1)
        #expect(cache.count == 1)
    }

    @Test func aChangedTextIsParsedAgainAndTheOldCopyGoes() {
        let cache = WatchRichCache()
        _ = cache.document(id: "reply", text: "Hello")
        _ = cache.document(id: "reply", text: "Hello there")
        #expect(cache.parses == 2)
        #expect(cache.count == 1)
        #expect(cache.cached(id: "reply", text: "Hello") == nil)
    }

    @Test func aLongMessageIsParsedOffTheMainThreadOnce() async {
        let cache = WatchRichCache()
        let long = WatchDemoHeavy.answer(4)
        #expect(long.utf8.count > WatchRichCache.inlineLimit)
        #expect(cache.document(id: "long", text: long) == nil)
        #expect(cache.parses == 0)
        let parsed = await cache.parse(id: "long", text: long)
        #expect(parsed.blocks.count > 3)
        #expect(cache.parses == 1)
        #expect(cache.document(id: "long", text: long) != nil)
        _ = await cache.parse(id: "long", text: long)
        #expect(cache.parses == 1)
    }

    @Test func theCacheStaysBoundedAndEmptiesOnClose() {
        let cache = WatchRichCache(maxEntries: 3, maxCharacters: 1_000)
        for n in 1...5 { _ = cache.document(id: "m\(n)", text: "Message \(n)") }
        #expect(cache.count == 3)
        #expect(cache.cached(id: "m1", text: "Message 1") == nil)
        #expect(cache.cached(id: "m5", text: "Message 5") != nil)
        let big = String(repeating: "word ", count: 190)   // 950 characters
        _ = cache.document(id: "big1", text: big)
        _ = cache.document(id: "big2", text: big)
        #expect(cache.characters <= 1_000)
        cache.removeAll()
        #expect(cache.count == 0)
        #expect(cache.characters == 0)
    }

    @Test func aLongMessageShowsItsFirstBlocksAndShowMore() {
        let long = WatchRichDocument(markdown: WatchDemoHeavy.answer(8))
        #expect(long.hasMore)
        #expect(long.shown >= 1 && long.shown < long.blocks.count)
        let short = WatchRichDocument(markdown: "A short answer.\n\n- one\n- two")
        #expect(!short.hasMore)
        #expect(short.shown == 2)
    }

    @Test func theHeavyFixtureIsLongAnswersAndAFewQuestions() {
        let chat = WatchDemoHeavy.chat()
        #expect(chat.count == 30)
        let answers = chat.filter { !$0.isUser }
        #expect(answers.count == 25)
        #expect(answers.allSatisfy { $0.text.utf8.count >= 3_000 && $0.text.utf8.count < 11_000 })
        #expect(Set(chat.map(\.id)).count == 30)
    }
}

@Suite("Watch rich text: previews") struct WatchRichPreviewTests {
    @Test func codeShowsItsFirstLinesCutShort() {
        let code = (1...10).map { "let line\($0) = \($0)" }.joined(separator: "\n") + "\n" + String(repeating: "x", count: 80)
        let preview = WatchRichPreview.codeLines(code)
        #expect(preview.lines.count == WatchRichPreview.codeLineCount)
        #expect(preview.lines.first == "let line1 = 1")
        #expect(preview.more == 5)
        let wide = WatchRichPreview.codeLines(String(repeating: "y", count: 80))
        #expect(wide.lines[0].count == WatchRichPreview.codeColumns)
        #expect(wide.lines[0].hasSuffix("…"))
        #expect(wide.more == 0)
    }

    @Test func aTablePreviewIsTheHeaderAndFirstRowsOfThreeColumns() {
        let table = WatchRichTable(header: ["Site", "Open", "Close", "Fee", "Notes"],
                                   rows: (1...5).map { ["Gate \($0)", "07:00", "19:00", "Free", "Dogs on lead"] },
                                   alignments: Array(repeating: .leading, count: 5))
        let cells = WatchRichPreview.tableCells(table)
        #expect(cells.count == 1 + WatchRichPreview.tableRows)
        #expect(cells.allSatisfy { $0.count == 3 })
        #expect(cells[0] == ["Site", "Open", "Close"])
        #expect(WatchRichPreview.tableSummary(table) == "5 columns · 5 rows")
        let small = WatchRichTable(header: ["Day", "Plan"], rows: [["Sat", "Walk"]], alignments: [.leading, .leading])
        #expect(WatchRichPreview.tableSummary(small) == nil)
    }

    @Test func tablesAndCodeBecomePreviewsInTheDocument() {
        let document = WatchRichDocument(markdown: "| A | B |\n| --- | --- |\n| 1 | 2 |\n\n```swift\nlet a = 1\n```\n\n$$ x = y $$")
        #expect(document.blocks.count == 3)
        guard case .table(let table, let preview) = document.blocks[0] else { Issue.record("a table"); return }
        #expect(table.columns == 2)
        #expect(preview.count == 2)
        guard case .code(let language, let text, _) = document.blocks[1] else { Issue.record("code"); return }
        #expect(language == "swift" && text == "let a = 1")
        guard case .code(let math, _, let symbol) = document.blocks[2] else { Issue.record("math"); return }
        #expect(math == "Math" && symbol == "function")
    }

    @Test func theBudgetKeepsWholeBlocksAndAtLeastOne() {
        let blocks: [WatchRichBlock] = [.paragraph(String(repeating: "a", count: 3_000)), .paragraph("b")]
        #expect(WatchRichPreview.shownCount(blocks) == 1)
        let many = Array(repeating: WatchRichBlock.paragraph("short"), count: 40)
        #expect(WatchRichPreview.shownCount(many) == WatchRichPreview.blocks)
        #expect(WatchRichPreview.shownCount([.rule]) == 1)
    }
}
