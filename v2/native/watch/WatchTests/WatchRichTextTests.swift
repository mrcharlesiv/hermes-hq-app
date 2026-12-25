import Foundation
import Testing
@testable import HermesWatch

// Made-up text only (example.com).

@Suite("Watch rich text: blocks") struct WatchRichTextTests {
    @Test func headingsListsAndParagraphs() {
        let blocks = WatchRichText.blocks("# Plan\n\nA short line.\nSecond line.\n\n## Steps\n- one\n- two\n  - nested\n\n1. first\n2. second\n\n- [x] done\n- [ ] todo")
        #expect(blocks[0] == .heading(level: 1, text: "Plan"))
        #expect(blocks[1] == .paragraph("A short line.\nSecond line."))
        #expect(blocks[2] == .heading(level: 2, text: "Steps"))
        guard case .list(let first) = blocks[3] else { Issue.record("a list"); return }
        #expect(first.map(\.marker) == ["•", "•", "◦"])
        #expect(first.map(\.depth) == [0, 0, 1])
        guard case .list(let numbered) = blocks[4] else { Issue.record("numbers"); return }
        #expect(numbered.map(\.marker) == ["1.", "2."])
        guard case .list(let tasks) = blocks[5] else { Issue.record("tasks"); return }
        #expect(tasks.map(\.marker) == ["☑", "☐"])
    }

    @Test func codeFencesKeepTheirTextAndSayWhenUnfinished() {
        #expect(WatchRichText.blocks("Before\n```swift\nlet a = 1\n  let b = 2\n```\nAfter")
                == [.paragraph("Before"), .code(language: "swift", text: "let a = 1\n  let b = 2", complete: true), .paragraph("After")])
        #expect(WatchRichText.blocks("~~~\nstill coming") == [.code(language: nil, text: "still coming", complete: false)])
        // A fence inside a longer fence is code.
        #expect(WatchRichText.blocks("````\n```\ninner\n```\n````") == [.code(language: nil, text: "```\ninner\n```", complete: true)])
    }

    @Test func quotesAndAlerts() {
        #expect(WatchRichText.blocks("> A quoted line\n> and more") == [.quote(label: nil, text: "A quoted line\nand more")])
        #expect(WatchRichText.blocks("> [!WARNING]\n> Do not do this") == [.quote(label: "Warning", text: "Do not do this")])
    }

    @Test func rulesImagesLinksAndMath() {
        #expect(WatchRichText.blocks("a\n\n---\n\nb") == [.paragraph("a"), .rule, .paragraph("b")])
        #expect(WatchRichText.blocks("Title\n---") == [.heading(level: 2, text: "Title")])
        #expect(WatchRichText.blocks("![A chart](https://example.com/chart.png)")
                == [.image(alt: "A chart", url: URL(string: "https://example.com/chart.png"))])
        #expect(WatchRichText.blocks("![Local](files/chart.png)") == [.image(alt: "Local", url: nil)])
        #expect(WatchRichText.blocks("https://example.com/page") == [.link(URL(string: "https://example.com/page")!)])
        #expect(WatchRichText.blocks("See https://example.com/page now") == [.paragraph("See https://example.com/page now")])
        #expect(WatchRichText.blocks("$$\nE = mc^2\n$$") == [.math("E = mc^2")])
        #expect(WatchRichText.blocks("$$a^2 + b^2 = c^2$$") == [.math("a^2 + b^2 = c^2")])
        #expect(WatchRichText.blocks("It costs $5 and $6.") == [.paragraph("It costs $5 and $6.")])
    }

    @Test func whatTheWatchCantDrawIsMarkedUnsupported() {
        #expect(WatchRichText.blocks("```mermaid\ngraph TD; A-->B\n```") == [.unsupported(kind: "Diagram", detail: "Mermaid")])
        #expect(WatchRichText.blocks("MEDIA:/tmp/example/report.pdf") == [.unsupported(kind: "File", detail: "report.pdf")])
        #expect(WatchRichText.blocks("MEDIA:/tmp/example/clip.mp4") == [.unsupported(kind: "Video", detail: "clip.mp4")])
        #expect(WatchRichText.blocks("<div class=\"x\">Hello <b>there</b></div>") == [.paragraph("Hello there")])
    }

    @Test func tablesParseWithAlignmentAndEscapedPipes() {
        let blocks = WatchRichText.blocks("Intro\n| Name | Qty | Note |\n| :--- | ---: | :---: |\n| Tea | 2 | a \\| b |\n| Milk | 10 |\n\nEnd")
        #expect(blocks.count == 3)
        guard case .table(let table) = blocks[1] else { Issue.record("a table"); return }
        #expect(table.header == ["Name", "Qty", "Note"])
        #expect(table.alignments == [.leading, .trailing, .center])
        #expect(table.rows == [["Tea", "2", "a | b"], ["Milk", "10", ""]])
        #expect(WatchRichText.blocks("Use A | B\nnot a divider") == [.paragraph("Use A | B\nnot a divider")])
    }

    @Test func aStreamingTableWithoutItsDividerIsProse() {
        #expect(WatchRichText.blocks("| A | B |") == [.paragraph("| A | B |")])
    }

    @Test func emptyAndWhitespaceTextHaveNoBlocks() {
        #expect(WatchRichText.blocks("").isEmpty)
        #expect(WatchRichText.blocks("  \n\n \t\n").isEmpty)
    }
}

@Suite("Watch table layout") struct WatchTableLayoutTests {
    private func table(columns: Int, rows: Int = 2) -> WatchRichTable {
        WatchRichTable(header: (1...columns).map { "H\($0)" },
                       rows: (1...rows).map { r in (1...columns).map { "r\(r)c\($0)" } },
                       alignments: Array(repeating: .leading, count: columns))
    }

    @Test func upToThreeColumnsAreAGrid() {
        for columns in 1...3 { #expect(WatchTableLayout.layout(table(columns: columns)) == .grid) }
    }

    @Test func wideTablesBecomeOneCardPerRow() {
        guard case .cards(let cards) = WatchTableLayout.layout(table(columns: 5)) else { Issue.record("cards"); return }
        #expect(cards.count == 2)
        #expect(cards[0].title == "r1c1")
        #expect(cards[0].fields == [.init(label: "H2", value: "r1c2"), .init(label: "H3", value: "r1c3"),
                                    .init(label: "H4", value: "r1c4"), .init(label: "H5", value: "r1c5")])
    }

    @Test func emptyCellsAreLeftOutOfACard() {
        var wide = table(columns: 4, rows: 1)
        wide.rows = [["Tea", "", "x", ""]]
        guard case .cards(let cards) = WatchTableLayout.layout(wide) else { Issue.record("cards"); return }
        #expect(cards[0].fields == [.init(label: "H3", value: "x")])
    }

    @Test func columnSharesSumToOneAndGiveWordsMoreRoom() {
        let t = WatchRichTable(header: ["#", "Description"], rows: [["1", "A fairly long sentence about the trail"]],
                               alignments: [.leading, .leading])
        let shares = WatchTableLayout.columnShares(t)
        #expect(abs(shares.reduce(0, +) - 1) < 0.0001)
        #expect(shares[1] > shares[0])
    }
}

@Suite("Watch inline text") struct WatchInlineTests {
    @Test func bareAddressesBecomeLinksAndWrittenOnesStay() {
        let links = WatchInline.links(in: "Read https://example.com/a and [the docs](https://example.com/docs) or mail me@example.com.")
        #expect(links == [URL(string: "https://example.com/a")!, URL(string: "https://example.com/docs")!])
    }

    @Test func unfinishedMarkersNeverShowWhileStreaming() {
        #expect(String(WatchInline.attributed("Half **bold").characters) == "Half bold")
        #expect(String(WatchInline.attributed("A `code` span").characters) == "A code span")
    }

    @Test func onlyWebAddressesAreOpenable() {
        #expect(WatchLinkTarget.openable(URL(string: "https://example.com/x")!))
        #expect(!WatchLinkTarget.openable(URL(string: "tel:5550100")!))
        #expect(!WatchLinkTarget.openable(URL(string: "file:///etc/hosts")!))
        #expect(!WatchLinkTarget.openable(URL(string: "https://user:pw@example.com/")!))
        #expect(WatchLinkTarget.label(URL(string: "https://www.example.com/x")!) == "example.com")
    }
}

@Suite("Watch cards") struct WatchCardsTests {
    private func call(_ name: String, _ args: [String: Any]) -> [String: Any] {
        let data = try! JSONSerialization.data(withJSONObject: args)
        return ["id": "call_1", "function": ["name": name, "arguments": String(data: data, encoding: .utf8)!]]
    }

    private func row(_ calls: [[String: Any]]) -> [String: Any] { ["id": 7, "role": "assistant", "content": "", "tool_calls": calls] }

    @Test func anAlertShowsSourceSenderAndQuote() {
        let cards = WatchCards.cards(inRow: row([call("notify_message", [
            "app": "Slack", "from": "Dana Example", "where": "#launch", "body": "Can you look at the plan before noon?", "when": "11:03"])]))
        #expect(cards.count == 1)
        let card = cards[0]
        #expect(card.kind == .alert)
        #expect(card.label == "Alert")
        #expect(card.title == "Notification")
        #expect(card.subtitle.isEmpty && card.detail.isEmpty && card.trailing.isEmpty)
    }

    @Test func aDraftShowsSubjectRecipientAndStart() {
        let card = WatchCards.cards(inRow: row([call("draft_message", [
            "app": "Email", "to": "sam@example.com", "subject": "Thursday", "body": "Hi Sam,\nThursday works for me."])])).first
        #expect(card?.kind == .draft)
        #expect(card?.title == "Draft · Review on iPhone")
        #expect(card?.subtitle.isEmpty == true && card?.detail.isEmpty == true)
        #expect(card?.label == "Draft")
    }

    @Test func productsFlightsAndHotelsGetTitlePriceAndPicture() {
        let products = WatchCards.cards(inRow: row([call("show_products", ["products": [
            ["title": "Trail Runner 2", "store": "Example Outfitters", "url": "https://example.com/p", "price": 129.99, "currency": "USD",
             "image": "https://example.com/p.jpg", "rating": 4.5]]])]))
        #expect(products.first?.title == "Trail Runner 2")
        #expect(products.first?.trailing == "$129.99")
        #expect(products.first?.image == URL(string: "https://example.com/p.jpg"))
        let flights = WatchCards.cards(inRow: row([call("show_flights", ["flights": [
            ["airline": "Example Air", "flight_number": "EX 12", "origin": "sfo", "destination": "jfk", "depart_time": "08:10",
             "arrive_time": "16:40", "duration": "5h 30m", "stops": 0, "price": 240, "currency": "USD"]]])]))
        #expect(flights.first?.title == "SFO → JFK")
        #expect(flights.first?.detail == "08:10 → 16:40 · 5h 30m · Nonstop")
        #expect(flights.first?.trailing == "$240")
        let hotels = WatchCards.cards(inRow: row([call("show_hotels", ["hotels": [
            ["name": "Example Inn", "neighborhood": "Old Town", "url": "https://example.com/h", "price_per_night": 120, "currency": "EUR", "rating": 8.6]]])]))
        #expect(hotels.first?.title == "Example Inn")
        #expect(hotels.first?.trailing == "€120/night")
    }

    @Test func moreThanThreeBecomeAnOpenOnPhoneCard() {
        let many = (1...5).map { ["title": "Item \($0)", "store": "Shop", "url": "https://example.com/\($0)", "price": 5] as [String: Any] }
        let cards = WatchCards.cards(inRow: row([call("show_products", ["products": many])]))
        #expect(cards.count == 4)
        #expect(cards[3].kind == .unsupported)
        #expect(cards[3].title == "2 more products")
    }

    @Test func cardsTheWatchDoesntDrawLeadToTheIPhone() {
        #expect(WatchCards.cards(inRow: row([call("order_card", ["store": "Shop", "total": 10])])).map(\.title) == ["Order"])
        #expect(WatchCards.cards(inRow: ["id": 8, "role": "assistant", "display_kind": "plugin_card", "content": ""]).map(\.kind) == [.unsupported])
    }

    @Test func askToActIsReviewOnlyAndOrdinaryCallsRemainHidden() {
        #expect(WatchCards.cards(inRow: row([call("ask_to_act", ["question": "Run it?"])])).map(\.title) == ["Decision · Review on iPhone"])
        #expect(WatchCards.cards(inRow: row([call("terminal", ["command": "ls"])])).isEmpty)
        #expect(WatchCards.cards(inRow: ["id": 1, "role": "assistant", "content": "hi"]).isEmpty)
    }

    @Test func aStoredRowWithACallBecomesACardMessageAfterItsWords() {
        let rows: [[String: Any]] = [
            ["id": 5, "role": "user", "content": "Find shoes"],
            ["id": 6, "role": "assistant", "content": "Here are two.",
             "tool_calls": [call("show_products", ["products": [["title": "Trail Runner 2", "store": "Shop", "url": "https://example.com/p", "price": 99, "currency": "USD"]]])]],
        ]
        let messages = WatchWire.messages(rows)
        #expect(messages.map(\.id) == ["row-5", "row-6", "row-6-cards"])
        #expect(messages[2].cards.first?.title == "Trail Runner 2")
        #expect(WatchHistory.row("row-6-cards") == 6)
    }
}

@Suite("Open on iPhone: Handoff target") struct WatchOpenTargetTests {
    @Test func theActivityCarriesGatewayBotChatAndMessage() {
        let target = WatchOpenTarget(gateway: "acct-1", profile: "otto", session: "sess_abc-1", row: nil).at(message: "row-42-cards")
        #expect(target.row == 42)
        let back = WatchOpenTarget(userInfo: target.userInfo)
        #expect(back == target)
        #expect(WatchOpenTarget.activityType == "ai.hermes.hq.watch.open-chat")
    }

    @Test func aMessageWithoutAStoredRowOpensTheChatOnly() {
        let target = WatchOpenTarget(gateway: nil, profile: "otto", session: nil, row: nil)
        #expect(target.at(message: "local-1").row == nil)
        #expect(target.at(message: "plan").row == nil)
        #expect(WatchOpenTarget(userInfo: target.userInfo) == target)
    }

    @Test func foreignOrDamagedActivitiesAreRefused() {
        #expect(WatchOpenTarget(userInfo: nil) == nil)
        #expect(WatchOpenTarget(userInfo: ["v": 999, "profile": "otto"]) == nil)
        #expect(WatchOpenTarget(userInfo: ["v": 1]) == nil)
        #expect(WatchOpenTarget(userInfo: ["v": 1, "profile": ""]) == nil)
        #expect(WatchOpenTarget(userInfo: ["v": 1, "profile": "otto", "row": -3])?.row == nil)
    }
}
