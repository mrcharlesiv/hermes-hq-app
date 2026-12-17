// Read-only projection. Stores own fetching, paging and writes; this value never moves a row between stores.
import Foundation

nonisolated enum AllGatewaysSessions {
    struct Source: Sendable {
        var accountId: String
        var gatewayTitle: String
        var sessions: [SessionSummary]
    }

    struct Row: Hashable, Sendable, Identifiable {
        var accountId: String
        var gatewayTitle: String
        var session: SessionSummary
        var owner: ScopedBotKey { .init(accountId: accountId, profile: session.profile) }
        var id: String { owner.wireKey + "\u{1F}" + session.id }
    }

    struct Section: Sendable {
        var id: String
        var title: String
        var rows: [Row]
    }

    /// Each source is its store's complete settled snapshot (including independently fetched deeper pages).
    /// Rebuild, rather than appending a global page: deletions/sign-out disappear and overlaps never duplicate rows.
    static func rows(_ sources: [Source], bot: ScopedBotKey? = nil, query: String = "") -> [Row] {
        var byId: [String: Row] = [:]
        for source in sources {
            for session in source.sessions {
                let row = Row(accountId: source.accountId, gatewayTitle: source.gatewayTitle, session: session)
                guard bot == nil || row.owner == bot else { continue }
                if let previous = byId[row.id], (previous.session.lastActive ?? .distantPast) >= (session.lastActive ?? .distantPast) { continue }
                byId[row.id] = row
            }
        }
        return byId.values.filter { row in
            query.isEmpty || [row.session.title, row.session.preview ?? "", row.session.profile, row.gatewayTitle]
                .contains { $0.localizedStandardContains(query) }
        }.sorted {
            let a = $0.session.lastActive ?? .distantPast, b = $1.session.lastActive ?? .distantPast
            return a == b ? $0.id < $1.id : a > b
        }
    }

    static func sections(_ rows: [Row], now: Date = Date(), calendar: Calendar = .current) -> [Section] {
        var result: [Section] = []
        for row in rows {
            let bucket: (id: String, title: String)
            if row.session.isRunning { bucket = ("active", "Active") }
            else if row.session.pinned { bucket = ("pinned", "Pinned") }
            else { bucket = SessionGrouping.label(row.session.lastActive, now: now, calendar: calendar) }
            if let index = result.firstIndex(where: { $0.id == bucket.id }) { result[index].rows.append(row) }
            else { result.append(.init(id: bucket.id, title: bucket.title, rows: [row])) }
        }
        // Priority sections precede chronological date buckets without changing recency within a section.
        return result.filter { $0.id == "active" } + result.filter { $0.id == "pinned" }
            + result.filter { $0.id != "active" && $0.id != "pinned" }
    }
}
