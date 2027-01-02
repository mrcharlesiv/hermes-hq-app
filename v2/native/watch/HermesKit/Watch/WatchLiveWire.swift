import Foundation

// The gateway's HTTP answers as the watch reads them. Over HTTP only: a normal watchOS app can't open a WebSocket on a
// real watch (TN3135: URLSessionWebSocketTask is low-level networking there), and the dashboard gateway the iPhone
// signs in to sends prompts and streams replies only over its WebSocket (`/api/ws`, hermes_cli/web_routers/chat_ws.py).
// Reads used here (hermes-agent v0.23.1):
//   GET /api/auth/me                                   — is the session still good (hermes_cli/dashboard_auth)
//   GET /api/sessions/{id}/messages?profile=&order=latest&limit=&offset=
//                                                      — a page of a chat, newest first by offset, oldest-first rows
//                                                        (hermes_cli/web_routers/sessions.py `get_session_messages`)
//   GET /api/plugins/hermes-hq-push/sessions/working, /serve/working
//                                                      — chats with a turn running (hermes-hq-push plugin, optional)
// Foundation only, no transport: the watch app's `LiveWatchConversationSource` makes the requests.

nonisolated enum WatchFailure: Error, Equatable, Sendable {
    /// No answer at all (offline, DNS, timeout, refused): the unreachable screen.
    case unreachable
    /// Hermes itself refused the saved session (401/403 with Hermes's JSON), or a Nous token expired: the iPhone has to
    /// sign in or renew, then hand the watch the new session.
    case signInExpired
    /// The gateway answered with something else.
    case gateway(Int)
    /// The answer wasn't what this build reads.
    case unreadable
}

nonisolated enum WatchWire {
    static let pageSize = 30

    /// A transport error as one of the screens the watch has.
    static func failure(_ error: Error) -> WatchFailure {
        (error as? WatchFailure) ?? .unreachable
    }

    /// nil for a success. A 401/403 is about the session only when Hermes wrote it (`GatewayRefusal`): a proxy's or
    /// Cloudflare's refusal means the gateway is out of reach, not signed out.
    static func failure(status: Int, body: Data) -> WatchFailure? {
        if (200..<300).contains(status) { return nil }
        if [401, 403].contains(status) { return GatewayRefusal.isHermes(body) ? .signInExpired : .unreachable }
        if (300..<400).contains(status) { return .unreachable }   // a Cloudflare Access sign-in page and the like
        if [502, 503, 504].contains(status) { return .unreachable }
        return .gateway(status)
    }

    static func messagesQuery(profile: String, offset: Int, limit: Int = pageSize) -> [URLQueryItem] {
        [URLQueryItem(name: "profile", value: profile), URLQueryItem(name: "order", value: "latest"),
         URLQueryItem(name: "limit", value: String(limit)), URLQueryItem(name: "offset", value: String(offset)),
         URLQueryItem(name: "inline_images", value: "false")]
    }

    /// One page of `GET /api/sessions/{id}/messages`.
    static func page(_ data: Data) throws -> WatchHistoryPage {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = object["messages"] as? [[String: Any]] else { throw WatchFailure.unreadable }
        let pagination = object["pagination"] as? [String: Any]
        let returned = (pagination?["returned"] as? Int) ?? rows.count
        return WatchHistoryPage(messages: messages(rows), rows: returned, session: object["session_id"] as? String,
                                rowIDs: rows.compactMap(rowID))
    }

    /// A fingerprint of the newest `last` rows of a page (their ids, roles and words): the same for the same rows however
    /// the gateway words the rest of the answer (counts, times), different when a row is added or its words grow. Cheap:
    /// no `VisibleText`, no cards, no `WatchMessage`. nil when the answer is not a page.
    static func signature(_ data: Data, last: Int = 1) -> Int? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = object["messages"] as? [[String: Any]] else { return nil }
        var hasher = Hasher()
        for row in rows.suffix(last) {
            hasher.combine(rowID(row))
            hasher.combine(row["role"] as? String)
            hasher.combine(rowText(row))
            hasher.combine(WatchCards.cards(inRow: row))
            // Include even unrendered call state/revision changes; this hash never leaves memory.
            if let calls = row["tool_calls"], JSONSerialization.isValidJSONObject(calls),
               let data = try? JSONSerialization.data(withJSONObject: calls, options: [.sortedKeys]) { hasher.combine(data) }
        }
        hasher.combine(rows.count >= last)
        return hasher.finalize()
    }

    /// A page and the fingerprint of its newest row, read together (one parse of the JSON for the fingerprint, one for the
    /// page). Meant for a background task.
    static func read(_ data: Data) throws -> (page: WatchHistoryPage, signature: Int?) {
        (try page(data), signature(data))
    }

    /// The bubbles of a page of stored rows (oldest first): what the iPhone's chat draws for the same rows, by
    /// `VisibleText` (the iPhone's own rules, shared with it). The bot's words and the person's; tool rows, tool calls,
    /// notes, cards, silent replies and the scaffolding Hermes writes around a message are left out.
    static func messages(_ rows: [[String: Any]]) -> [WatchMessage] {
        let lines = VisibleText.lines(rows.map { VisibleText.Row(role: $0["role"] as? String ?? "", kind: $0["display_kind"] as? String,
                                                                 text: rowText($0)) })
        let results = WatchAsked.results(rows)
        return zip(rows, lines).flatMap { row, line -> [WatchMessage] in
            guard let id = rowID(row) else { return [] }
            var shown: [WatchMessage] = []
            let envelope = row["card"] != nil || row["display"] != nil
                || (row["display_kind"] as? String).map { $0 == "plugin_card" || $0.hasSuffix("_card") } == true
            if let line, !envelope { shown.append(WatchMessage(id: "row-\(id)", isUser: line.mine, text: line.text)) }
            // A question the bot asked in this row: its words, and the answer once it is stored.
            if !envelope { shown += WatchAsked.messages(row: row, id: id, results: results) }
            // The cards the row's tool calls draw on the iPhone (`WatchCards`) follow its words.
            let cards = WatchCards.cards(inRow: row)
            if !cards.isEmpty { shown.append(WatchMessage(id: "row-\(id)-cards", isUser: false, text: "", cards: cards)) }
            return shown
        }
    }

    /// The row's own words, as the iPhone's fold picks them: `display_content`, else the first of `content`, `text`,
    /// `context`, `name` that has any.
    static func rowText(_ row: [String: Any]) -> String {
        if let shown = row["display_content"], !(shown is NSNull) { return text(shown) }
        for key in ["content", "text", "context", "name"] {
            let words = text(row[key])
            if !words.isEmpty { return words }
        }
        return ""
    }

    static func rowID(_ row: [String: Any]) -> Int? {
        if let id = row["id"] as? Int { return id }
        if let id = row["row_id"] as? Int { return id }
        if let id = row["id"] as? String { return Int(id) }
        return nil
    }

    /// `content` is a string, or a list of parts of which the text parts count (joined as the iPhone joins them).
    static func text(_ content: Any?) -> String {
        if let text = content as? String { return text }
        guard let parts = content as? [[String: Any]] else { return "" }
        return parts.compactMap { part in
            guard (part["type"] as? String ?? "text") == "text" else { return nil }
            return part["text"] as? String
        }.joined()
    }

    /// Is a turn running in this chat? nil when the answer doesn't say (no plugin, another shape).
    static func working(_ data: Data, profile: String, sessions: Set<String>) -> Bool? {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = object["sessions"] as? [[String: Any]] else { return nil }
        return rows.contains { row in
            guard let id = row["id"] as? String, sessions.contains(id) else { return false }
            return (row["profile"] as? String).map { $0 == profile } ?? true
        }
    }
}

nonisolated struct WatchHistoryPage: Equatable, Sendable {
    /// Oldest first, display rows only.
    var messages: [WatchMessage]
    /// Stored rows the page covered (tool rows included): the next older page starts this many rows further back.
    var rows: Int
    /// The id the gateway resolved (the compression tip).
    var session: String?
    /// Every stored row's id on the page, tool rows included. Ids grow with time but are shared by all of a bot's chats.
    var rowIDs: [Int] = []
}

/// The messages of the one chat on screen: the newest page first, older pages on demand, never more than `cap`.
nonisolated struct WatchHistory: Equatable, Sendable {
    static let cap = 200
    static let cappedNote = "Older messages are on your iPhone"

    private(set) var messages: [WatchMessage] = []
    /// Stored rows read so far counted from the newest: the offset of the next older page.
    private(set) var rowsRead = 0
    /// The gateway has nothing older.
    private(set) var reachedStart = false
    /// The cap was reached: older messages stay on the iPhone.
    private(set) var capped = false
    private(set) var newestRow: Int?
    /// The chat's id as the gateway resolved it (the compression tip).
    private(set) var session: String?
    var loaded = false

    init() {}

    /// The chat as `WatchChatCache` kept it: loaded, ready for the newest page to be merged in (`takeLatest`).
    init(restoring snapshot: WatchChatSnapshot) {
        messages = snapshot.messages
        rowsRead = snapshot.rowsRead
        reachedStart = snapshot.reachedStart
        newestRow = snapshot.newestRow
        session = snapshot.session
        loaded = true
    }

    /// `WatchWire.message` ids are "row-" + the stored row's id.
    static func row(_ id: String) -> Int? { id.hasPrefix("row-") ? Int(id.dropFirst(4).prefix { $0.isNumber }) : nil }

    var canLoadOlder: Bool { loaded && !reachedStart && !capped }

    /// Fewer bubbles than this on screen with more history behind them: the next older page is read too. Rows the chat
    /// doesn't draw (tool steps, notes, silent replies) count toward the offset but show nothing, so a page can hold
    /// only a few bubbles, or none.
    static let minVisible = 10
    /// At most this many older pages are read in a row to fill the screen.
    static let fillPages = 6

    /// The chat on screen holds too few bubbles and the gateway has older rows: read another page.
    var wantsMore: Bool { canLoadOlder && messages.count < Self.minVisible }

    /// The newest page (first open, or a refresh while open). New rows since the last read move the older pages' offset.
    /// True when anything changed (what is shown, the offset, the status): a read that found nothing new is no reason to
    /// redraw the chat.
    @discardableResult
    mutating func takeLatest(_ page: WatchHistoryPage, limit: Int = WatchWire.pageSize) -> Bool {
        let before = self
        let newer = newestRow.map { before in page.rowIDs.filter { $0 > before }.count } ?? 0
        if !loaded || (newer >= limit && newer == page.rows) {
            // First read, or more new rows than one page holds: start again from the newest page.
            messages = page.messages
            rowsRead = page.rows
            reachedStart = page.rows < limit
            capped = false
            loaded = true
        } else {
            // The newer rows now sit in front of the old offset.
            rowsRead += newer
            let known = Set(messages.map(\.id))
            let fresh = page.messages.filter { !known.contains($0.id) }
            messages = merge(messages, page.messages, fresh: fresh)
        }
        if let newest = page.rowIDs.max() { newestRow = max(newestRow ?? newest, newest) }
        if let id = page.session { session = id }
        enforceCap()
        return self != before
    }

    /// An older page, put above what is shown. Rows already shown (the offset moved under us) are not repeated; a
    /// message of such a row that is not shown yet goes beside its row, not above the chat.
    mutating func takeOlder(_ page: WatchHistoryPage, limit: Int = WatchWire.pageSize) {
        let known = Set(messages.map(\.id))
        let older = page.messages.filter { !known.contains($0.id) }
        rowsRead += page.rows
        if page.rows < limit { reachedStart = true }
        let oldestShown = messages.lazy.compactMap { Self.row($0.id) }.first
        let overlapping = older.filter { message in oldestShown.map { (Self.row(message.id) ?? .min) >= $0 } ?? false }
        let above = older.filter { message in !overlapping.contains { $0.id == message.id } }
        messages = above + place(overlapping, in: messages)
        enforceCap()
    }

    /// The newest page's rows replace their own earlier copies (an edit) and new ones go at the end. A row already on
    /// screen that shows something new (a question's words beside its text) goes beside its row.
    private func merge(_ current: [WatchMessage], _ latest: [WatchMessage], fresh: [WatchMessage]) -> [WatchMessage] {
        let byID = Dictionary(latest.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        return place(fresh, in: current.map { byID[$0.id] ?? $0 })
    }

    /// `fresh` put into `current` by stored row: after the last message of the same or an earlier row, at the end
    /// when that is the last message (or none is earlier).
    private func place(_ fresh: [WatchMessage], in current: [WatchMessage]) -> [WatchMessage] {
        var merged = current
        for message in fresh {
            if let row = Self.row(message.id), let at = merged.lastIndex(where: { (Self.row($0.id) ?? .max) <= row }),
               at < merged.count - 1 {
                merged.insert(message, at: at + 1)
            } else {
                merged.append(message)
            }
        }
        return merged
    }

    /// Over the cap the oldest go; at the cap with more on the gateway, nothing older is asked for.
    private mutating func enforceCap() {
        if messages.count > Self.cap {
            messages.removeFirst(messages.count - Self.cap)
            capped = true
        } else if messages.count == Self.cap && !reachedStart {
            capped = true
        }
    }
}
