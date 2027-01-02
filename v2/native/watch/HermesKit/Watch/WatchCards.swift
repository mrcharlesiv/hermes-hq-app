import Foundation

// The cards a bot's tool calls draw in the iPhone's chat, as small cards on the watch (#1149 v4).
//
// The iPhone draws a card from the call's own arguments (`MessageAlertCards`, `DraftCards`, `ShoppingCards`,
// `TravelCards`: the call is the card, a stored row holds it). The watch reads the same stored rows
// (`GET /api/sessions/{id}/messages`), so it reads the same arguments, leniently and only the few lines a card shows:
// a title, a second line, a price or a time, and a small picture when the call has one. A card the watch doesn't draw
// yet (an order, a task deck, a plugin's card) becomes a small "Open on iPhone" card. Ask cards (a question for you
// to answer) are the watch's approval-and-question cards' job, not this file's.

nonisolated struct WatchCard: Hashable, Sendable, Codable {
    enum Kind: String, Hashable, Sendable, Codable {
        case alert, draft, product, flight, hotel
        /// Something the iPhone draws that the watch doesn't: tap leads to the iPhone.
        case unsupported
    }

    /// Redacted identity; never a private preview or tool arguments.
    var locator: WatchCardLocator? = nil
    var kind: Kind
    /// The headline: a subject, a product, a route, a hotel.
    var title: String
    /// The line under it: who or where it came from (a sender, a store, an airline, a neighbourhood).
    var subtitle = ""
    /// What the card says (an alert's quote, a draft's start) or when it is (a flight's times).
    var detail = ""
    /// A price or a short badge shown at the trailing edge.
    var trailing = ""
    /// The source or kind in a small label above the title ("Slack", "Draft · Email", "Flight").
    var label = ""
    /// A small picture, only when the call carried an https address.
    var image: URL? = nil

    var symbol: String {
        switch kind {
        case .alert: "bell.badge"
        case .draft: "square.and.pencil"
        case .product: "bag"
        case .flight: "airplane"
        case .hotel: "bed.double"
        case .unsupported: "iphone"
        }
    }

    static func unsupported(_ name: String) -> WatchCard {
        WatchCard(kind: .unsupported, title: name, label: "Card")
    }
}

nonisolated enum WatchCards {
    /// One tool's cards at most; more are one "N more" card that leads to the iPhone.
    static let maxPerCall = 3

    private static let alertTools: Set<String> = [
        "notify_message", "slack_notification", "notification_card", "alert_card", "notify_alert", "show_notification",
        "email_notification", "calendar_alert", "event_notification", "github_notification", "incident_alert"]
    /// Cards of kinds the watch doesn't draw: tool name → what the card is called.
    private static let unsupportedTools: [String: String] = [
        "order_card": "Order", "proactive_task_deck": "Task deck", "tasks_offer": "Tasks", "goals_offer": "Goal",
        // Stored ask-to-act is not a shared prompt or a command authorization. Its only action is owner-scoped review.
        "ask_to_act": "Decision · Review on iPhone"]

    private static let ordinary: Set<String> = ["terminal", "read_file", "write_file", "patch", "search_files", "web_search", "web_extract", "execute_code", "delegate_task", "image_generate", "tasks_add", "tasks_update", "tasks_list", "tasks_next_prep", "tasks_ideas", "goals_list", "goals_update", "goals_next_review", "device_request_result", "proactive_loop_resolve", "proactive_cli_read", "proactive_not_this", "proactive_radar_alert", "gbrain_query", "gbrain_get_page", "gbrain_recall", "gbrain_remember", "gbrain_put_page"]
    private static let reviewTools: Set<String> = ["approval", "clarify", "sudo", "secret", "vault.unlock_prompt", "vault.save_login", "vault.code", "browser_vault", "browser_ask_user", "desktop_preview", "drive_preview", "annotate_preview", "plugin.card"]

    /// Only assistant metadata can create a card. Legacy unknown steps coalesce once per row.
    static func cards(inRow row: [String: Any]) -> [WatchCard] {
        guard row["role"] as? String == "assistant" else { return [] }
        if let kind = row["display_kind"] as? String,
           ["hidden", "internal_notification", "async_delegation_complete", "process_complete", "system", "reasoning"].contains(kind) { return [] }
        var found: [WatchCard] = []
        var unknown = false
        for value in row["tool_calls"] as? [Any] ?? [] {
            let call = value as? [String: Any] ?? [:]
            let function = call["function"] as? [String: Any]
            let name = (function?["name"] ?? call["name"]) as? String ?? ""
            let typed = call["display_kind"] != nil || call["card"] != nil || call["display"] != nil
            // A question the bot asked is words in the chat (`WatchAsked`) and, while it waits, the live card.
            // Never a stub beside it, however the row is marked and whether or not its arguments can be read.
            if name == WatchAsked.tool { continue }
            if ordinary.contains(name) && !typed {
                // A close/needs-you proposal is reviewable; an ordinary task update or a device poll is not.
                let raw = function?["arguments"] ?? call["arguments"] ?? call["args"]
                let args: [String: Any]
                if let text = raw as? String, let data = text.data(using: .utf8),
                   let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { args = parsed }
                else { args = raw as? [String: Any] ?? [:] }
                if name == "tasks_update", args["offer_done"] != nil || args["needs_you"] != nil || args["action"] as? String == "offer_done" || args["status"] as? String == "needs_you" {
                    var card = WatchCard.unsupported("Review on iPhone")
                    if let rowID = WatchWire.rowID(row), let callID = call["id"] as? String {
                        card.locator = WatchCardLocator(row: rowID, call: callID, revision: WatchCardLocator.revision(call: call))
                    }
                    found.append(card)
                }
                continue
            }
            let known = alertTools.contains(name) || unsupportedTools[name] != nil || reviewTools.contains(name)
                || ["draft_message", "show_products", "show_flights", "show_hotels"].contains(name) || name.hasPrefix("device_")
            if !known && !typed {
                if !ordinary.contains(name) { unknown = true }
                continue
            }
            var cards = cards(forCall: call)
            if cards.isEmpty { cards = [.unsupported("Card")] }
            let privateRequest = ["sudo", "secret", "browser_vault"].contains(name) || name.hasPrefix("vault.")
            if !privateRequest, let rowID = WatchWire.rowID(row), let callID = call["id"] as? String,
               let locator = WatchCardLocator(row: rowID, call: callID, revision: WatchCardLocator.revision(call: call)) {
                for i in cards.indices { cards[i].locator = locator }
            }
            found += cards
        }
        if unknown { found.append(.unsupported("Card")) }
        if row["card"] != nil || row["display"] != nil {
            found.append(.unsupported("Card"))
        } else if let kind = row["display_kind"] as? String, kind == "plugin_card" || kind.hasSuffix("_card") {
            found.append(.unsupported("Card"))
        }
        return found
    }

    static func cards(forCall call: [String: Any]) -> [WatchCard] {
        let function = call["function"] as? [String: Any]
        guard let name = (function?["name"] ?? call["name"]) as? String else { return [.unsupported("Card")] }
        if name == WatchAsked.tool { return [] }
        if let unsupported = unsupportedTools[name] { return [.unsupported(unsupported)] }
        if ordinary.contains(name) { return [] }
        if ["sudo", "secret", "browser_vault"].contains(name) || name.hasPrefix("vault.") { return [.unsupported("Password or code")] }
        if reviewTools.contains(name) || name.hasPrefix("device_") { return [.unsupported("Review on iPhone")] }
        let raw = function?["arguments"] ?? call["arguments"] ?? call["args"]
        let args: [String: Any]
        if let text = raw as? String, let data = text.data(using: .utf8),
           let parsed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { args = parsed }
        else if let object = raw as? [String: Any] { args = object }
        else { return ordinary.contains(name) ? [] : [.unsupported("Card")] }
        if alertTools.contains(name) { return [WatchCard(kind: .alert, title: "Notification", label: "Alert")] }
        switch name {
        case "draft_message": return [WatchCard(kind: .draft, title: "Draft · Review on iPhone", label: "Draft")]
        case "show_products": return capped(items(args["products"]).compactMap(product), noun: "products")
        case "show_flights": return capped(items(args["flights"]).compactMap(flight), noun: "flights")
        case "show_hotels": return capped(items(args["hotels"]).compactMap(hotel), noun: "hotels")
        default: return ordinary.contains(name) ? [] : [.unsupported("Card")]
        }
    }

    // MARK: Reading arguments

    private static func items(_ value: Any?) -> [[String: Any]] { (value as? [[String: Any]]) ?? [] }

    private static func text(_ o: [String: Any], _ keys: [String], limit: Int = 140) -> String {
        for key in keys {
            let value: String
            if let s = o[key] as? String { value = s }
            else if let n = o[key] as? NSNumber, !isBool(n) { value = n.stringValue }
            else { continue }
            let line = value.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }.joined(separator: " ")
            if !line.isEmpty { return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line }
        }
        return ""
    }

    /// JSON `true`/`false` are NSNumbers too, and `0 is Bool` is true in Swift: only the real booleans are refused.
    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }

    private static func number(_ o: [String: Any], _ keys: [String]) -> Double? {
        for key in keys {
            if let n = o[key] as? NSNumber, !isBool(n), n.doubleValue.isFinite, n.doubleValue >= 0 { return n.doubleValue }
            if let s = o[key] as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)), d >= 0 { return d }
        }
        return nil
    }

    private static func https(_ o: [String: Any], _ keys: [String]) -> URL? {
        for key in keys {
            if let s = o[key] as? String, s.hasPrefix("https://"), let url = URL(string: s), url.host != nil { return url }
            if let first = (o[key] as? [Any])?.compactMap({ $0 as? String }).first(where: { $0.hasPrefix("https://") }),
               let url = URL(string: first) { return url }
        }
        return nil
    }

    private static func capped(_ cards: [WatchCard], noun: String) -> [WatchCard] {
        guard cards.count > maxPerCall else { return cards }
        return Array(cards.prefix(maxPerCall)) + [.unsupported("\(cards.count - maxPerCall) more \(noun)")]
    }

    static func price(_ amount: Double?, currency: String) -> String {
        guard let amount, amount.isFinite, amount >= 0, amount < 1_000_000_000_000 else { return "" }
        let symbols = ["USD": "$", "EUR": "€", "GBP": "£", "PLN": "zł", "JPY": "¥"]
        let code = currency.uppercased()
        let digits = amount == amount.rounded() ? String(Int(amount)) : String(format: "%.2f", amount)
        if let symbol = symbols[code] { return code == "PLN" ? "\(digits) \(symbol)" : "\(symbol)\(digits)" }
        return code.isEmpty ? digits : "\(digits) \(code)"
    }

    // MARK: Each card

    static func alert(_ o: [String: Any], tool: String = "") -> WatchCard? {
        let body = text(o, ["body", "preview", "message_preview", "actual_message", "quote", "excerpt", "snippet", "message", "text", "content", "description"], limit: 240)
        let note = text(o, ["note", "bot_note", "bot_message", "commentary", "summary"], limit: 160)
        let title = text(o, ["title", "subject", "headline", "event"])
        guard !body.isEmpty || !note.isEmpty || !title.isEmpty else { return nil }
        var app = text(o, ["app", "platform", "source", "service", "provider"], limit: 40)
        if app.isEmpty { app = ["slack_notification": "Slack", "email_notification": "Email", "calendar_alert": "Calendar",
                                "event_notification": "Calendar", "github_notification": "GitHub", "incident_alert": "Incident"][tool] ?? "Notification" }
        let from = text(o, ["from", "sender", "author", "user", "person", "organizer", "caller", "customer"], limit: 60)
        let place = text(o, ["where", "channel", "place", "room", "conversation", "repo", "repository", "project", "location"], limit: 60)
        let subtitle = [from, place].filter { !$0.isEmpty }.joined(separator: " · ")
        return WatchCard(kind: .alert, title: title.isEmpty ? (from.isEmpty ? app : from) : title, subtitle: title.isEmpty ? place : subtitle,
                         detail: body.isEmpty ? note : body, trailing: text(o, ["when", "time", "timestamp"], limit: 20),
                         label: app)
    }

    static func draft(_ o: [String: Any]) -> WatchCard? {
        let body = text(o, ["body"], limit: 240), app = text(o, ["app"], limit: 40)
        guard !body.isEmpty, !app.isEmpty else { return nil }
        let to = text(o, ["to"], limit: 60), subject = text(o, ["subject"])
        return WatchCard(kind: .draft, title: subject.isEmpty ? (to.isEmpty ? "Draft" : "To \(to)") : subject,
                         subtitle: subject.isEmpty || to.isEmpty ? "" : "To \(to)", detail: body, label: "Draft · \(app)")
    }

    static func product(_ o: [String: Any]) -> WatchCard? {
        let title = text(o, ["title"])
        guard !title.isEmpty else { return nil }
        let store = text(o, ["store"], limit: 40)
        let rating = number(o, ["rating"]).map { String(format: "%.1f★", min(5, $0)) } ?? ""
        return WatchCard(kind: .product, title: title, subtitle: store, detail: rating,
                         trailing: price(number(o, ["price"]), currency: text(o, ["currency"], limit: 3)), label: "Product",
                         image: https(o, ["image", "images"]))
    }

    static func flight(_ o: [String: Any]) -> WatchCard? {
        let origin = text(o, ["origin", "from"], limit: 8).uppercased(), destination = text(o, ["destination", "to"], limit: 8).uppercased()
        guard !origin.isEmpty, !destination.isEmpty else { return nil }
        let depart = text(o, ["depart_time", "departTime", "depart"], limit: 24), arrive = text(o, ["arrive_time", "arriveTime", "arrive"], limit: 24)
        let times = [depart, arrive].filter { !$0.isEmpty }.joined(separator: " → ")
        let airline = text(o, ["airline"], limit: 30)
        let duration = text(o, ["duration"], limit: 14)
        let stops: String = {
            if let n = number(o, ["stops"]), n <= 99 { return n == 0 ? "Nonstop" : n == 1 ? "1 stop" : "\(Int(n)) stops" }
            return ""
        }()
        return WatchCard(kind: .flight, title: "\(origin) → \(destination)",
                         subtitle: [airline, text(o, ["flight_number", "flightNumber"], limit: 12)].filter { !$0.isEmpty }.joined(separator: " "),
                         detail: [times, duration, stops].filter { !$0.isEmpty }.joined(separator: " · "),
                         trailing: price(number(o, ["price"]), currency: text(o, ["currency"], limit: 3)), label: "Flight")
    }

    static func hotel(_ o: [String: Any]) -> WatchCard? {
        let name = text(o, ["name", "title"])
        guard !name.isEmpty else { return nil }
        let nightly = number(o, ["price_per_night", "pricePerNight", "price"])
        let rating = number(o, ["rating"]).map { String(format: "%.1f★", min(10, $0)) } ?? ""
        let currency = text(o, ["currency"], limit: 3)
        return WatchCard(kind: .hotel, title: name, subtitle: text(o, ["neighborhood", "address"], limit: 50), detail: rating,
                         trailing: nightly.map { price($0, currency: currency) + "/night" } ?? "", label: "Hotel", image: https(o, ["image", "images"]))
    }
}
