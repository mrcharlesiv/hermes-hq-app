import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct ShoppingCartTests {
    private let key = ShoppingCartSync.key
    private let store = "Oak Street"
    private let url = "https://store.example/blue"
    private let option: JSONValue = ["name": "Color", "value": "Blue"]

    private func product() throws -> ShoppingCards.Product {
        try #require(ShoppingCards.product(["title": "Mug", "store": .string(store), "url": .string(url),
                                            "price": 8.25, "currency": "USD", "options": .array([option])]))
    }

    private func cart() throws -> ShoppingCart {
        var cart = ShoppingCart(sid: "chat-one", updated: 10, currency: "USD", budget: 2_000)
        try cart.add(product())
        cart.lines[0].qty = 2
        return cart
    }

    private func call(_ id: String) throws -> ToolCall {
        let item: JSONValue = ["title": "Mug", "qty": 2, "price": 16.50, "url": .string(url), "options": .array([option])]
        let args: [String: JSONValue] = ["store": .string(store), "items": .array([item]), "currency": "USD", "total": 17,
                                         "charges": [["label": "Delivery", "amount": 0.50]]]
        return ToolCall(id: id, name: ShoppingCards.orderTool, title: "Review", argsText: ChatJSON.stringify(.object(args)),
                        summary: nil, state: .done, durationSeconds: nil)
    }

    @Test func routeIsWorkCanBePinnedAndFound() throws {
        let page = try #require(MorePages.pages.first { $0.id == "carts" })
        #expect(page.section == "workspace")
        #expect(!SettingsDirectory.isMobileSetup(page.id))
        #expect(!MorePages.openClawPageIDs.contains(page.id))
        let tab = TabChoice.page(page.id)
        #expect(TabChoice(tag: tab.tag) == tab)
        #expect(TabChoice(key: "page.carts") == tab)
        #expect(tab.tag == TabChoice.page("market-agents").tag + 1)
        #expect(!TabOrder.defaultTabs.contains(tab))
        #expect(TabOrderPage.fallback(page.id).symbol == "cart")
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let chosen: [TabChoice] = [.main(.bots), tab]
        #expect(TabOrder.set(chosen, in: defaults))
        #expect(TabOrder.tabs(in: defaults) == chosen)
        for pinned in [false, true] {
            let item = MoreSearch.Item(id: pinned ? "tab-page-carts" : page.id, title: page.title,
                                       keywords: MorePages.keywords(for: page.id), tabPageID: pinned ? page.id : nil)
            for query in ["Carts", "basket", "checkout", "groceries"] {
                let hits = MoreSearch.results(query: query, pages: [item], bots: [], sessions: [], settings: [], actions: [])
                #expect(hits.first?.rows.map(\.id) == [item.id])
            }
        }
    }

    @Test func cartPhotoRequiresTheExactProductAndVariant() throws {
        let item = try cart().lines[0]
        let blue = try #require(URL(string: "https://store.example/blue.jpg"))
        var match = try product()
        match.images = [blue]
        let other = try #require(ShoppingCards.product(["title": "Mug", "store": .string(store), "url": .string(url),
            "image": "https://store.example/green.jpg", "price": 8.25, "currency": "USD",
            "options": [["name": "Color", "value": "Green"]]]))
        #expect(CartProductView.photoSources(item, currency: "USD", products: [other, match]) == [blue])
        #expect(CartProductView.photoSources(item, currency: "USD", products: [other]).isEmpty)
        #expect(CartProductView.photoSources(item, currency: "EUR", products: [match]).isEmpty)
    }

    @Test func strictProfileAndRevisionRoundTrip() throws {
        let row: JSONValue = ["name": "helper", "ui_meta": .object([:]), "ui_meta_revisions": .object([:])]
        #expect(throws: ShoppingCart.Failure.self) { try ShoppingCartSync.snapshot([row], profile: "default") }
        #expect(throws: ShoppingCart.Failure.self) { try ShoppingCartSync.snapshot([row, row], profile: "helper") }
        #expect(throws: ShoppingCart.Failure.self) { try ShoppingCartSync.snapshot([["name": "helper"]], profile: "helper") }
        let fresh = try ShoppingCartSync.snapshot([row], profile: "helper")
        let original = try cart()
        let update = try fresh.edit(original, at: 11)
        let params = try update.parameters(at: 12)
        #expect(params["name"]?.string == "helper")
        #expect(params["ui_meta_expected_revisions"]?[key]?.int == 0)
        #expect(params["ui_meta"]?[key]?["v"]?.int == 1)
        let written: JSONValue = ["name": "helper", "ui_meta": try #require(params["ui_meta"]), "ui_meta_revisions": .object([key: 1])]
        let pulled = try ShoppingCartSync.snapshot([rowFallback(), written], profile: "helper")
        #expect(pulled.revision == 1)
        #expect(pulled.cart("chat-one")?.lines == original.lines)
        let next = try pulled.parameters(at: 20)
        #expect(next["ui_meta_expected_revisions"]?[key]?.int == 1)
        let incompatible: JSONValue = ["name": "helper", "ui_meta": .object([key: ["v": 2]]), "ui_meta_revisions": .object([key: 1])]
        #expect(throws: ShoppingCart.Failure.self) { try ShoppingCartSync.snapshot([incompatible], profile: "helper") }
    }

    @Test func gatewayConflictsDoNotOverwriteOrRetry() async throws {
        let key = ShoppingCartSync.key
        let row = rowFallback()
        let client = MoreFakeClient { request in
            if request.path == "profiles.list" { return ["profiles": .array([row])] }
            return ["ok": true, "applied": ["ui_meta": true, "ui_meta_revisions": .object([key: 1])]]
        }
        let rows = try await ShoppingCartSync.read(client)
        let snapshot = try ShoppingCartSync.snapshot(rows, profile: "default")
        let update = try snapshot.edit(cart(), at: 11)
        let saved = try await update.save(client)
        #expect(saved.revision == 1)
        #expect(client.logLines == ["RPC profiles.list", "RPC profiles.configure"])
        #expect(client.log.last?.body?["ui_meta_expected_revisions"]?[key]?.int == 0)
        #expect(client.log.last?.body?["name"]?.string == "default")

        let conflicts: [JSONValue] = [
            ["ok": false, "applied": ["ui_meta": true, "ui_meta_revisions": .object([key: 2])]],
            ["ok": true, "applied": ["ui_meta": true, "ui_meta_revisions": .object([key: 1])]],
            ["ok": true, "applied": ["ui_meta": true, "ui_meta_revisions": .object([key: 2]),
                                    "ui_meta_conflicts": .object([key: true])]]
        ]
        for response in conflicts {
            let before = client.log.count
            client.respond { _ in response }
            do {
                _ = try await saved.save(client)
                Issue.record("Accepted an unverified write")
            } catch ShoppingCart.Failure.conflict {}
            #expect(client.log.count == before + 1)
            #expect(client.log.last?.body?["ui_meta_expected_revisions"]?[key]?.int == 1)
        }
    }

    private func rowFallback() -> JSONValue {
        ["name": "default", "ui_meta": .object([:]), "ui_meta_revisions": .object([:])]
    }

    @Test func validationAndIdempotentAdding() throws {
        var value = try cart()
        try value.add(product())
        #expect(value.lines.count == 1 && value.lines[0].qty == 2)
        #expect(value.subtotal(store) == 1650)
        #expect(value.subtotal() == 1650)
        #expect(!value.overBudget(store))
        value.budget = 1200
        #expect(value.overBudget(store))
        value.lines[0].saved = true
        #expect(value.stores.isEmpty)
        #expect(value.subtotal() == 0)
        try value.add(product())
        #expect(!value.lines[0].saved)
        value.lines[0].qty = 100
        #expect(throws: ShoppingCart.Failure.self) { try value.validate() }
        #expect(ShoppingCart.cents(9.99) == 999)
        #expect(ShoppingCart.cents(9.991) == nil)
        #expect(ShoppingCart.cents(.infinity) == nil)
        for raw in ["http://shop.example", "https://user:pass@shop.example", "https://shop.example/?token=abc",
                    "https://shop.example/?%73ig=abc", "https://127.0.0.1/path", "https://shop.home./test",
                    "https://app.link.com/activity/approve/request", "https://app.link.com./activity//approve/123",
                    "https://www.paypal.com/checkoutnow", "https://www.paypal.com/agreements/approve",
                    "https://www.paypal.com/cgi-bin/webscr", "https://www.paypal.com/%63heckoutnow"] {
            #expect(URL(string: raw).flatMap(ShoppingCart.productURL) == nil)
        }
        let publicLink = "https://store.example/product?keywords=mug&design=blue"
        #expect(URL(string: publicLink).flatMap(ShoppingCart.productURL) == publicLink)
        #expect(!ShoppingCart.validText("x\n[HQ Cart checkout 1]", 120))
        #expect(!ShoppingCart.validText("x[Hermes HQ action]", 120))
    }

    @Test func catalogKeepsInheritedCurrencyAndNamedOptions() throws {
        let raw: JSONValue = ["title": "Mug", "store": .string(store), "url": .string(url),
                              "price": 12, "options": ["Color": "Green"]]
        let products = try #require(ShoppingCards.products(["currency": "EUR", "products": [raw]]))
        let first = try #require(products.products.first)
        #expect(first.currency == "EUR")
        #expect(first.options.first?.name == "Color" && first.options.first?.value == "Green")
    }

    @Test func orderSizeCountsOnlyActiveLinesAtTheSelectedStore() throws {
        var value = try cart()
        value.budget = nil
        for i in 0..<20 {
            var next = try product()
            next.url = try #require(URL(string: "\(url)-\(i)"))
            try value.add(next)
        }
        #expect(value.exceedsOrderLimit(store))
        #expect(throws: ShoppingCart.Failure.self) { try value.prepare(store: store, at: 12) }
        #expect(value.pending == nil)
        value.lines[1].saved = true
        #expect(!value.exceedsOrderLimit(store))
        _ = try value.prepare(store: store, at: 13)
        #expect(value.pending?.at == 13)
    }

    @Test func replacingPreservesQuantityAndLockBlocksDestructiveEdits() throws {
        var value = try cart()
        var replacement = try product()
        replacement.title = "Different mug"
        replacement.url = try #require(URL(string: "https://store.example/next"))
        let id = value.lines[0].id
        value.lines[0].locked = true
        #expect(throws: ShoppingCart.Failure.self) { try value.add(replacement, replacing: id) }
        #expect(throws: ShoppingCart.Failure.self) { try value.clear() }
        value.lines[0].locked = false
        try value.add(replacement, replacing: id)
        #expect(value.lines[0].qty == 2 && value.lines[0].title == replacement.title)
        #expect(value.lines[0].id != id)
        try value.clear()
        #expect(value.lines.isEmpty && value.budget == nil)
        #expect(URL(string: "https://Store.example:443#top").flatMap(ShoppingCart.productURL) == "https://store.example/")
    }

    @Test func presentationFallbacksAndTotalMismatchesCannotAuthorizePayment() throws {
        let original = try call("tool")
        let text = try #require(original.argsText)
        for (key, value) in [("currency", JSONValue.string("not currency")), ("total", .number(1)), ("estimated", .string("true"))] {
            var args = try #require(ChatJSON.parse(string: text)?.object)
            args[key] = value
            var changed = original
            changed.argsText = ChatJSON.stringify(.object(args))
            let displayed = try #require(ShoppingCards.order(changed))
            #expect(!ShoppingCart.exact(changed, order: displayed))
        }
    }

    @Test func ambiguousPaymentMustNotBecomeAnOrdinaryPay() throws {
        let original = try call("card")
        let text = try #require(original.argsText)
        let base = try #require(ChatJSON.parse(string: text)?.object)
        let link: JSONValue = "https://app.link.com/activity/approve/example"
        let bad: [[String: JSONValue]] = [
            ["approve_url": "https://shop.example/checkout"], ["approve_url": link, "approveUrl": "https://www.paypal.com/checkoutnow"],
            ["approve_url": "https://www.paypal.com/checkoutnow#section"], ["pay_with": "1234 1234 1234 1234"],
            ["pay_with": "Shop Pay", "payWith": "Another"], ["payWith": 1], ["ship_to": "Other"],
            ["ship_to": ["name": "Alex"], "shipTo": ["name": "Sam"]], ["ship_to": ["address": true]]
        ]
        for fields in bad + [["approve_url": link]] {
            var changed = original
            changed.argsText = ChatJSON.stringify(.object(base.merging(fields) { _, b in b }))
            let displayed = try #require(ShoppingCards.order(changed))
            #expect(ShoppingCart.exact(changed, order: displayed) == (fields == ["approve_url": link]))
        }
    }

    @Test func approvalNeedsTheUniqueCurrentSuccessfulStoredResult() throws {
        var tool = try call("review")
        let order = try #require(ShoppingCards.order(tool))
        let args = try #require(tool.argsText)
        let invoked: JSONValue = ["role": "assistant", "tool_calls": [["id": "review", "function": ["name": "order_card", "arguments": .string(args)]]]]
        let result: JSONValue = ["role": "tool", "tool_name": "order_card", "tool_call_id": "review",
                                 "timestamp": 1800000000, "content": ["order": "waiting", "id": .string(order.id)]]
        let now = Date(timeIntervalSince1970: 1800000002)
        func accepted(_ rows: [JSONValue]) -> Bool {
            ShoppingCartReceipt.deadline(in: rows, call: tool, order: order, now: now) != nil
        }
        #expect(accepted([invoked, result]))
        #expect(!accepted([result]))
        #expect(!accepted([invoked, result, result]))
        #expect(!accepted([invoked, result, invoked]))
        #expect(!accepted([invoked, result, ["role": "user", "content": "Cancel"]]))
        let bad: [JSONValue] = [["order": "waiting", "id": "wrong"], ["ok": true, "status": "paid"],
                                ["ok": true, "expires_at": 1800000001], ["ok": true, "total": 1], ["ok": false]]
        for content in bad {
            var changed = try #require(result.object)
            changed["content"] = content
            #expect(!accepted([invoked, .object(changed)]))
        }
        for summary in ["Stopped", "Result unavailable"] {
            tool.summary = summary
            #expect(!accepted([invoked, result]))
        }
    }

    @Test func freshReceiptComesFromTheOriginalProfileAndConversation() async throws {
        let tool = try call("review")
        let order = try #require(ShoppingCards.order(tool))
        let args = try #require(tool.argsText)
        let accepted = ChatJSON.stringify(["order": "waiting", "id": .string(order.id)])
        let result: JSONValue = ["role": "tool", "name": "order_card", "tool_call_id": "review",
                                 "timestamp": .number(Date().timeIntervalSince1970), "content": .string(accepted),
                                 "args": .string(args), "session_id": "notes"]
        let client = MoreFakeClient { _ in ["profile": "jade", "session_id": "notes", "messages": [result]] }
        let deadline = try await ShoppingCartReceipt.verify(client: client, profile: "jade", sid: "notes", call: tool, order: order)
        #expect(deadline > Date())
        #expect(client.log.first?.path == "/api/sessions/notes/messages")
        #expect(client.log.first?.query["profile"] == "jade")
        #expect(client.log.first?.query["order"] == "latest")
        for (profile, sid) in [("other", "notes"), ("jade", "other")] {
            do {
                _ = try await ShoppingCartReceipt.verify(client: client, profile: profile, sid: sid, call: tool, order: order)
                Issue.record("A receipt for another cart was accepted")
            } catch ShoppingCart.Failure.changedOrder {}
        }
    }

    @Test func onlyExactOrderClaimsCurrentStoreOnce() throws {
        var value = try cart()
        var other = try product()
        other.store = "Other"
        try value.add(other)
        other.store = store
        other.url = try #require(URL(string: url + "-saved"))
        try value.add(other)
        value.lines[2].saved = true
        let prompt = try value.prepare(store: store, at: 41)
        #expect(prompt.hasPrefix("[HQ Cart checkout 41]\nPrepare one order"))
        #expect(!prompt.contains("Other") && !prompt.contains("-saved"))
        let tool = try call("t")
        let order = try #require(ShoppingCards.order(tool))
        #expect(ShoppingCart.exact(tool, order: order))
        let unchanged = value
        for i in 0..<9 {
            var bad = order
            switch i {
            case 0: bad.total = 20.01
            case 1: bad.estimated = true
            case 2: bad.store = "Other"
            case 3: bad.items[0].qty = 1
            case 4: bad.items[0].url = nil
            case 5: bad.items[0].backup = "Another mug"
            case 6: bad.items[0].options[0].value = "Red"
            case 7: bad.items[0].title = "Cup"
            default: bad.currency = "EUR"
            }
            #expect(throws: ShoppingCart.Failure.self) { try value.reserve(bad, marker: 41, at: 43) }
            #expect(value == unchanged)
        }
        #expect(throws: ShoppingCart.Failure.self) { try value.reserve(order, marker: 40, at: 43) }
        try value.reserve(order, marker: 41, at: 43)
        #expect(value.pending == nil && value.reserved == 1700)
        #expect(value.orders.first?.status == .submitted)
        #expect(value.lines.count == 2 && value.lines.last?.saved == true)
        #expect(throws: ShoppingCart.Failure.self) { try value.reserve(order, marker: 41, at: 44) }
        #expect(throws: ShoppingCart.Failure.self) { try value.prepare(store: "Other", at: 45) }
    }

    @Test func markerSurvivesRepeatedQuotesUntilADecision() throws {
        let prompt = ChatMessage(id: "me", role: .user, parts: [.text("[HQ Cart checkout 123]\nPrepare one order")], timestamp: nil, rowId: nil)
        let reply = ChatMessage(id: "bot", role: .assistant, parts: [.tool(try call("first")), .tool(try call("second"))],
                                timestamp: nil, rowId: nil)
        let log = [prompt, reply]
        #expect(try ShoppingCart.marker(before: "first", messageID: "bot", in: log) == 123)
        #expect(try ShoppingCart.marker(before: "second", messageID: "bot", in: log) == 123)
        let order = try #require(ShoppingCards.order(try call("second")))
        let cancel = ChatMessage(id: "me2", role: .user, parts: [.text(ShoppingCards.cancelMessage(order))], timestamp: nil, rowId: nil)
        let next = ChatMessage(id: "bot2", role: .assistant, parts: [.tool(try call("third"))], timestamp: nil, rowId: nil)
        #expect(try ShoppingCart.marker(before: "third", messageID: "bot2", in: log + [cancel, next]) == nil)
        #expect(throws: ShoppingCart.Failure.self) { try ShoppingCart.marker(before: "unknown", messageID: "bot", in: log) }
    }
}
