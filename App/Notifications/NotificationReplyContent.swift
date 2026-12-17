import Foundation

/// Local replies and unread lists must ask the same owner-facing presentation question. Gateway history retains
/// `display_kind` and the user-role wake-up that turn.end's plain assistant text cannot describe on its own.
nonisolated enum NotificationReplyContent {
    static func fallbackRows(text: String) -> [JSONValue] {
        let words = Hydration.strippingOrigin(text).trimmingCharacters(in: .whitespacesAndNewlines)
        // Older socket events carry only text. Reuse the gateway-marker parsers, never arbitrary substrings such
        // as "background" or an embedded INTERNAL NOTIFICATION example in an ordinary assistant answer.
        let internalPrompt = CronDeliveries.processNote(words) != nil || DeliverySender.parse(words) != nil
        return [["id": 1, "role": .string(internalPrompt ? "user" : "assistant"), "content": .string(words)]]
    }

    static func counts(text: String, own: DeliveryMessages.Seat, seats: [DeliveryMessages.Seat]) -> Bool {
        BotSaidRules.latestCountsAsUnread(rows: fallbackRows(text: text), own: own, seats: seats)
    }

    static func counts(text: String, client: (any GatewayClient)?, stored: String?,
                       own: DeliveryMessages.Seat, seats: [DeliveryMessages.Seat]) async -> Bool {
        guard counts(text: text, own: own, seats: seats) else { return false }
        let rows: [JSONValue]?
        if let client, let stored {
            rows = await UnreadHistory.read(client: client, session: stored, profile: own.profile)
        } else { rows = nil }
        // Keep ordinary replies alerting on legacy/unavailable history. Known internal markers never need a read.
        let context = rows.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackRows(text: text)
        return BotSaidRules.latestCountsAsUnread(rows: context, own: own, seats: seats)
    }
}
