import Foundation
import Testing
@testable import HermesWatch

@Suite("Watch card review MVP") struct WatchCardReviewTests {
    private func call(_ name: String, id: String = "call-a", args: Any = [:]) -> [String: Any] {
        ["id": id, "name": name, "arguments": args]
    }
    private func row(_ calls: [[String: Any]], kind: String? = nil, role: String = "assistant") -> [String: Any] {
        var row: [String: Any] = ["id": 8, "role": role, "content": "", "tool_calls": calls]
        if let kind { row["display_kind"] = kind }
        return row
    }

    @Test(arguments: [("Preview", "Preview"), ("Page · Review on iPhone", "Page"), ("Card", "Card"), ("Review on iPhone", "Card")])
    func phoneFallbackNamesTheKindWithoutRepeatingTheAction(_ fixture: (String, String)) {
        #expect(WatchPhoneCardWords.kind(fixture.0) == fixture.1)
    }

    @Test(arguments: ["ask_to_act", "draft_message", "order_card", "tasks_offer", "goals_offer", "proactive_task_deck", "browser_ask_user", "browser_vault", "secret", "sudo", "device_location", "device_draft"])
    func knownFamiliesNeverVanish(_ name: String) {
        let cards = WatchCards.cards(inRow: row([call(name, args: "{")]))
        #expect(cards.count == 1)
        #expect(cards[0].detail.isEmpty)
    }

    @Test func unknownTypedSiblingsAndLegacyCoalescing() {
        var future = call("future-kind", id: "call-b", args: ["secret": "invented private value"])
        future["display_kind"] = "future_card"
        let cards = WatchCards.cards(inRow: row([call("order_card"), future, call("legacy-a"), call("legacy-b")], kind: "plugin_card"))
        #expect(cards.count == 4)
        #expect(cards.map(\.title) == ["Order", "Card", "Card", "Card"])
        #expect(cards[0].locator?.call == "call-a")
        #expect(cards[1].locator?.call == "call-b")
        #expect(cards[2].locator == nil)
        #expect(!String(data: try! JSONEncoder().encode(cards), encoding: .utf8)!.contains("invented private value"))
    }

    @Test(arguments: ["hidden", "internal_notification", "async_delegation_complete", "process_complete"])
    func suppressedRowsCannotResurrectCards(_ kind: String) {
        #expect(WatchCards.cards(inRow: row([call("order_card")], kind: kind)).isEmpty)
    }

    @Test func malformedSiblingsCannotDropKnownCardsOrAsks() {
        var mixed = row([])
        mixed["tool_calls"] = [call("order_card"), "not an object"] as [Any]
        #expect(WatchCards.cards(inRow: mixed).map(\.title) == ["Order", "Card"])
        let body = Data(#"{"asks":[{"id":"known","kind":"question","question":"A"},null,"bad"]}"#.utf8)
        guard case .asks(let asks, _) = WatchAsksWire.listing(status: 200, body: body) else { Issue.record("missing listing"); return }
        #expect(asks.map(\.id) == ["known", "unidentified-1", "unidentified-2"])
        #expect(asks.dropFirst().allSatisfy { $0.text == "Review on iPhone" })
    }

    @Test func malformedNumbersCannotTrapTheReviewProjection() {
        for number in [Double.nan, .infinity, -1, 1e30] { #expect(WatchCards.price(number, currency: "USD").isEmpty) }
        #expect(WatchCards.flight(["origin": "AAA", "destination": "BBB", "stops": 1e30])?.detail.isEmpty == true)
        #expect(WatchCards.flight(["origin": "AAA", "destination": "BBB", "stops": "1e999"])?.detail.isEmpty == true)
    }

    @Test func userProseAndOrdinaryToolsNeverCreateCards() {
        #expect(WatchCards.cards(inRow: row([call("order_card")], role: "user")).isEmpty)
        #expect(WatchCards.cards(inRow: row([call("terminal"), call("tasks_update"), call("gbrain_query")])).isEmpty)
        #expect(WatchWire.messages([row([call("order_card")])]).first?.cards.count == 1)
    }

    @Test func malformedAndFailedAndHeldRemainReviewNotPending() {
        for state in ["failed", "held", "settled"] {
            var c = call("tasks_offer"); c["state"] = state
            let cards = WatchCards.cards(inRow: row([c]))
            #expect(cards.count == 1 && cards[0].kind == .unsupported)
            #expect(cards[0].label == "Card")
        }
        #expect(WatchCards.cards(inRow: row([call("show_products", args: "{")])).first?.title == "Card")
    }

    @Test func sameCountEditsInvalidateAndCanonicalArgumentsMatch() throws {
        let first = row([call("order_card", args: ["state": "new"])])
        let next = row([call("order_card", args: ["state": "done"])])
        let data = try JSONSerialization.data(withJSONObject: ["messages": [first]])
        let edited = try JSONSerialization.data(withJSONObject: ["messages": [next]])
        #expect(WatchWire.signature(data) != WatchWire.signature(edited))
        #expect(WatchCardLocator.revision(name: "sample", arguments: "{\"a\":1,\"b\":2}") == WatchCardLocator.revision(name: "sample", arguments: ["b": 2, "a": 1]))
    }

    @Test(arguments: ["secret", "sudo", "browser_vault", "vault.code", "vault.save_login"])
    func privateRequestsKeepNoValueOrValueDigest(_ name: String) throws {
        let cards = WatchCards.cards(inRow: row([call(name, args: ["value": "invented private value"])]))
        #expect(cards.count == 1 && cards[0].title == "Password or code")
        #expect(cards[0].locator == nil)
        let cache = String(data: try JSONEncoder().encode(cards), encoding: .utf8)!
        #expect(!cache.contains("invented private value"))
    }

    @Test func exactLocatorRoundTripRequiresOwnerAndNeverUsesNearestRow() throws {
        let locator = try #require(WatchCardLocator(row: 8, call: "call-a", revision: String(repeating: "a", count: 64)))
        var card = WatchCard.unsupported("Card"); card.locator = locator
        let target = WatchOpenTarget(gateway: "account-a", profile: "otto", session: "session-a", row: 1,
                                     ownerBinding: "00000000-0000-0000-0000-000000000001").at(card: card)
        #expect(target.row == nil)
        #expect(target.userInfo["v"] as? Int == 3)
        #expect(WatchOpenTarget(userInfo: target.userInfo) == target)
        #expect(target.canHandoff)
        var oldReceiver = target; oldReceiver.receiverVersion = 2
        #expect(!oldReceiver.canHandoff)
        var revoked = target.userInfo; revoked.removeValue(forKey: "ownerBinding")
        #expect(WatchOpenTarget(userInfo: revoked) == nil)
        var old = target.userInfo; old["v"] = 2
        #expect(WatchOpenTarget(userInfo: old) == nil)
        #expect(WatchCardLocator(row: 8, call: "https://example.com", revision: locator.revision) == nil)
    }

    @Test(arguments: [("browser_ask_user", "Check browser on iPhone"), ("browser_vault", "Check iPhone"), ("device_health", "Check iPhone")])
    func handoverLabelsAreFixed(_ fixture: (String, String)) throws {
        #expect(WatchEventsWire.handover(tool: fixture.0) == fixture.1)
        let body = try JSONSerialization.data(withJSONObject: ["ok": true, "working": true, "tool": ["name": fixture.0, "text": "not for display"]])
        #expect(WatchEventsWire.state(status: 200, body: body)?.handover == fixture.1)
        #expect(WatchEventsWire.handover(tool: "device_request_result") == nil)
        #expect(WatchEventsWire.handover(tool: "terminal") == nil)
    }
}
