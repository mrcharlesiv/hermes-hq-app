// List activity and server unread flags include tool steps and folded background updates. Judge their contents
// with the same presentation rule as Bots before publishing the Sessions dot, tab count and icon badge.
import Foundation

nonisolated struct SessionUnreadContent: Equatable, Sendable {
    var row: SidebarSessionRow
    var seen: Int?
    var forYou: Bool
}

extension SessionStore {
    func contentUnread(_ row: SidebarSessionRow, candidate: Bool) -> Bool {
        guard candidate else { return false }
        // Explicit Mark as Unread remains an intentional override, including marks shared by another device.
        if row.lastReadAt == 0 || device.unread.markers[row.profile]?.contains(row.id) == true { return true }
        guard timing.readsLatest, !account.isOpenClaw else { return true }
        let key = Self.writeKey(id: row.id, profile: row.profile)
        let seen = device.unread.seen[row.profile]?[row.id]
        if let result = unreadContent[key], result.row == row, result.seen == seen { return result.forYou }
        // No transient dot while the history read is pending. A failed read keeps the legacy conservative dot.
        if unreadContentReads.count < 3, unreadContentReads.insert(key).inserted {
            let client = self.client
            let seats = DeliveryRoster.seats
            let own = seats.first { $0.profile == row.profile }
                ?? DeliveryMessages.Seat(profile: row.profile, name: row.profile, head: nil)
            unreadContentTasks[key] = Task { [weak self] in
                let result = await Self.readUnreadContent(client: client, row: row, seen: seen, own: own, seats: seats)
                guard !Task.isCancelled, let self else { return }
                self.unreadContentReads.remove(key)
                self.unreadContentTasks[key] = nil
                guard !self.stopped else { return }
                self.unreadContent[key] = SessionUnreadContent(row: row, seen: seen, forYou: result ?? true)
                self.rebuild()
            }
        }
        return false
    }

    @concurrent
    private static func readUnreadContent(client: any GatewayClient, row: SidebarSessionRow, seen: Int?,
                                          own: DeliveryMessages.Seat, seats: [DeliveryMessages.Seat]) async -> Bool? {
        guard let rows = await UnreadHistory.read(client: client, session: row.id, profile: row.profile) else { return nil }
        let ordered = rows.sorted { (HistoryPage.rowId($0) ?? 0) < (HistoryPage.rowId($1) ?? 0) }
        let since: Double
        if let read = row.lastReadAt, read > 0 {
            since = read
        } else if let seen, let count = row.messageCount, count > seen {
            let boundary = ordered.count - (count - seen) - 1
            guard boundary >= 0, let time = ordered[boundary]["timestamp"]?.double else { return nil }
            since = time
        } else {
            // A server flag without a timestamp cannot identify which old messages were already read.
            return nil
        }
        return BotSaidRules.newsForYou(rows: ordered, since: since, own: own, seats: seats, whole: true)
    }
}
