import Testing
@testable import HermesHQNative

@MainActor
struct GroceryChangeIdentityTests {
    @Test func literalNumberedTitlesTriggerNumberingAcrossTheCart() throws {
        for group in ["", "Pancakes"] {
            let recipe = group.isEmpty ? "" : " [Pancakes]"
            let titles = ["Milk", "Milk", "Item 1 — Milk" + recipe, "Bread"]
            let items = titles.map { JSONValue.object(["title": .string($0), "group": .string(group), "qty": .number(1)]) }
            let order = try #require(ShoppingCards.order([
                "store": .string("Example Market"), "total": .number(16), "estimated": .bool(true), "items": .array(items)
            ]))
            for (index, title) in titles.enumerated() {
                let name = "Item \(index + 1) — \(title)\(recipe)"
                let edit = try #require(ShoppingCards.changeMessage(order, quantities: [index: 2]))
                let removal = try #require(ShoppingCards.changeMessage(order, quantities: [index: 0]))
                #expect(edit.hasSuffix("\n- \(name): 2 instead of 1"))
                #expect(removal.hasSuffix("\n- Remove \(name)"))
            }
        }
    }

    @Test func editsAndRemovalsKeepTheOriginalCartPosition() throws {
        func milk(_ group: String, size: String = "1 gallon") -> JSONValue {
            .object(["title": .string("Milk"), "group": .string(group), "detail": .string(size)])
        }
        let order = try #require(ShoppingCards.order([
            "store": .string("Example Market"), "total": .number(20),
            "items": .array([milk("Pancakes"), milk("Pudding"), milk("Pancakes"), milk(""), milk("Pudding", size: "1 quart")])
        ]))
        #expect(ShoppingCards.groceryGroups(order).map(\.items) == [[0, 2], [1, 4], [3]])
        let names = [
            "Item 1 — Milk (1 gallon) [Pancakes]", "Item 2 — Milk (1 gallon) [Pudding]",
            "Item 3 — Milk (1 gallon) [Pancakes]", "Item 4 — Milk (1 gallon)", "Milk (1 quart)"
        ]
        for (index, name) in names.enumerated() {
            let sheet = CartQuantitiesSheet(order: order) { _ in }
            sheet.set(index, to: 2)
            let edit = try #require(ShoppingCards.changeMessage(order, quantities: sheet.changes))
            #expect(edit.hasSuffix("\n- \(name): 2 instead of 1"))
            sheet.set(index, to: 0)
            let removal = try #require(ShoppingCards.changeMessage(order, quantities: sheet.changes))
            #expect(removal.hasSuffix("\n- Remove \(name)"))
            #expect(ShoppingCards.orderAnswer(in: removal)?.answer == .change)
        }
    }
}
