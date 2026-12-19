// [botsaid] What a Bots row previews is decided by the chat's own rows, not by a second set of rules. The row used to
// take the newest assistant message that wasn't a job's report or a delivery; the chat meanwhile learned to fold a
// reply written to another bot into its "With Otto · 4 messages" line (`UpdateGroups`), and the row never did
// (owner, 2026-11-12: a bot's answer to another bot's request sat on the Bots page while its chat showed it folded:
// "this bug we cannot squash"). The tail read for the row is now built the way the chat
// builds it (`Hydration.fold`, the delivery resolvers, `ChatRowBuilder`'s rows), and the preview is the newest reply
// the chat's own rule leaves a bubble (`UpdateGroups.Rows.interim`). Whatever the chat folds, hides or draws as a
// note can't be a preview, now or after the next folding rule.

import Foundation

nonisolated extension BotSaidRules {
    struct Shown: Equatable, Sendable {
        /// The newest reply the chat draws as the bot's bubble, on one line; nil when the messages hold none.
        var text: String?
        /// Something other than the bot's own turns came before that reply in these messages, so what it answers was
        /// read with it. False for a reply whose turn began before the first of them (a long turn in a short tail):
        /// whether it was written to another bot can't be told yet.
        var settled: Bool
    }

    /// The bot's newest words to you among `raw` (oldest first), as its chat draws them.
    static func shown(_ raw: [ChatMessage], own: DeliveryMessages.Seat, seats: [DeliveryMessages.Seat]) -> Shown {
        let (messages, rows) = chatRows(raw, own: own, seats: seats)
        for at in messages.indices.reversed() where messages[at].role == .assistant || messages[at].job != nil {
            for (r, row) in rows.at(at).enumerated().reversed() {
                guard case .bubble(let bubble) = row.kind, !bubble.mine, !bubble.text.isEmpty else { continue }
                if bubble.job != nil {
                    let line = bubble.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                    return Shown(text: line.count > 200 ? String(line.prefix(200)) : line, settled: true)
                }
                guard UpdateGroups.isBotsReply(row), isOwnWords(bubble.text),
                      !rows.interim(UpdateGroups.Member(message: at, row: r)) else { continue }
                let line = bubble.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                return Shown(text: line.count > 200 ? String(line.prefix(200)) : line,
                             settled: messages[..<at].contains { $0.role != .assistant })
            }
        }
        return Shown(text: nil, settled: false)
    }

    /// The same for a tail of stored rows, in any order.
    static func shown(rows: [JSONValue], own: DeliveryMessages.Seat, seats: [DeliveryMessages.Seat]) -> Shown {
        let ordered = rows.enumerated().sorted { a, b in
            let ia = HistoryPage.rowId(a.element), ib = HistoryPage.rowId(b.element)
            if let ia, let ib, ia != ib { return ia < ib }
            return a.offset < b.offset
        }.map(\.element)
        return shown(Hydration.fold(ordered).messages, own: own, seats: seats)
    }

    /// The messages as the bot's chat draws them, and the chat's own word on each of their rows.
    private static func chatRows(_ raw: [ChatMessage], own: DeliveryMessages.Seat,
                                 seats: [DeliveryMessages.Seat], meta: [String: MessageMeta] = [:]) -> (messages: [ChatMessage], rows: UpdateGroups.Rows) {
        var messages = DeliveryMessages.resolve(raw, roster: seats).messages
        messages = BotDMs.resolve(messages, roster: seats).messages
        messages = CronDeliveries.resolve(messages, roster: seats, own: own).messages
        messages = TurnErrors.withoutDuplicateTurnErrors(TimelineNotes.resolve(messages))
        var input = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: own.name, expanded: [], scope: "botsaid")
        input.bots = seats
        // Async completion metadata is part of the chat's presentation, not a normal user bubble.
        for (id, meta) in meta {
            if let report = meta.asyncResult { input.backgroundResults[id] = BackgroundResults.readable(report) }
        }
        input.ownFace = ChatSender(key: own.profile, name: input.speakerName, head: own.head, profile: own.profile, colorHex: nil)
        input.activity.style = .bottom   // whatever Tool Call Style is set: the row doesn't change with it
        // The chat's own word on each reply: one inside a talk with another bot, or written to one, folds (`interim`).
        return (messages, UpdateGroups.Rows(input))
    }

    // MARK: [botunread] Is anything new in the chat for you?

    /// A stored tail (any order) holds something for you newer than `since` (gateway seconds): a reply the chat draws
    /// as the bot's bubble, a delivered routine report with readable owner-facing content (not one the bot was woken by and answered
    /// with `[SILENT]`), your own message from
    /// another device, a question or an error. Another bot's message, this bot's messages to it, a reply the chat folds
    /// into their talk and the work
    /// lines around them are not: a chat that only moved because two bots talked earns no unread dot (a tester,
    /// 2026-11-14). True whenever it can't be told (no times on the rows, or every row read is newer than `since`
    /// and there may be more behind them): a dot too many beats a missed reply.
    static func newsForYou(rows: [JSONValue], since: Double, own: DeliveryMessages.Seat, seats: [DeliveryMessages.Seat],
                           whole: Bool = false) -> Bool {
        let ordered = rows.enumerated().sorted { a, b in
            let ia = HistoryPage.rowId(a.element), ib = HistoryPage.rowId(b.element)
            if let ia, let ib, ia != ib { return ia < ib }
            return a.offset < b.offset
        }.map(\.element)
        let timed = ordered.compactMap { row -> (id: Int?, at: Double)? in
            guard let at = row["timestamp"]?.double, at.isFinite, at > 0 else { return nil }
            return (HistoryPage.rowId(row), at)
        }
        if !timed.isEmpty {
            guard timed.contains(where: { $0.at > since }) else { return false }
            // Every row is new: older new ones may sit behind this tail, unless it is the whole chat.
            if !whole, !timed.contains(where: { $0.at <= since }) { return true }
        }
        // A message is as new as the newest stored row folded into it (its own time is its first row's).
        let page = Hydration.fold(ordered)
        var fresh = Set<String>()
        for message in page.messages {
            let meta = page.meta[message.id]
            guard let first = meta?.firstRowId ?? message.rowId else { continue }
            let last = max(first, meta?.lastRowId ?? message.rowId ?? first)
            if timed.isEmpty || timed.contains(where: { row in row.id.map { first...last ~= $0 } ?? false && row.at > since }) { fresh.insert(message.id) }
        }
        let (messages, drawn) = chatRows(page.messages, own: own, seats: seats, meta: page.meta)
        var carried = false     // a message with no stored row of its own (a resolver's) is as new as the one before it
        for at in messages.indices {
            let message = messages[at]
            if timed.isEmpty { carried = true }
            else if message.rowId != nil || page.meta[message.id]?.firstRowId != nil { carried = fresh.contains(message.id) }
            guard carried else { continue }
            for (r, row) in drawn.at(at).enumerated() where countsAsUnread(row, UpdateGroups.Member(message: at, row: r), in: drawn) {
                // A scheduled job's report that woke the bot, which then said nothing (`[SILENT]`), told you nothing.
                if case .backgroundResult = row.kind, let last = page.meta[message.id]?.lastRowId ?? message.rowId,
                   answeredSilently(after: last, in: ordered) { continue }
                return true
            }
        }
        return false
    }

    /// The newest stored turn may produce a local reply alert while the app is away. Its badge must use the same
    /// row classification as the lists, including the bot-talk context before that turn.
    static func latestCountsAsUnread(rows: [JSONValue], own: DeliveryMessages.Seat,
                                    seats: [DeliveryMessages.Seat]) -> Bool {
        let newest = HistoryPage.newestTimestamp(rows)
        return newsForYou(rows: rows, since: newest?.nextDown ?? 0, own: own, seats: seats, whole: true)
    }

    /// The bot's turn right after the stored row `id` (up to the next message from outside the bot) has a reply and every
    /// reply is silent: `[SILENT]`, `NO_REPLY`, the silent-run line or nothing at all. Work lines (tool calls and their
    /// results) don't speak either way. False when no bot turn follows (a report delivered straight to you) or when any
    /// reply is visible (that reply counts by itself).
    private static func answeredSilently(after id: Int, in ordered: [JSONValue]) -> Bool {
        guard let start = ordered.firstIndex(where: { HistoryPage.rowId($0) == id }) else { return false }
        var silent = false
        for row in ordered[(start + 1)...] {
            switch row["role"]?.string {
            case "user": return silent
            case "assistant":
                if case .array(let calls)? = row["tool_calls"], !calls.isEmpty { continue }
                guard let content = row["content"], content != .null else { silent = true; continue }
                guard case .string(let text) = content else { return false }
                let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard words.isEmpty || Hydration.isSilentWords(words) || words == Hydration.silentRunText else { return false }
                silent = true
            default: continue
            }
        }
        return silent
    }

    /// One drawn row is something you'd open the chat for.
    static func countsAsUnread(_ row: ChatRow, _ member: UpdateGroups.Member, in rows: UpdateGroups.Rows) -> Bool {
        switch row.kind {
        case .bubble(let bubble):
            // The bot's reply, unless the chat folds it into a talk with another bot; yours and anyone else's count.
            if UpdateGroups.isBotsReply(row) {
                let words = bubble.text.trimmingCharacters(in: .whitespacesAndNewlines)
                return !rows.interim(member) && !words.isEmpty && !Hydration.isSilentWords(words) && words != Hydration.silentRunText
            }
            return true
        case .backgroundResult(let result):
            // A clock line can hold a real message for the owner. Work/trigger notes and bot traffic cannot.
            guard result.cron, !result.delivery, !result.process, !result.aside, !result.note,
                  !result.voice, !result.scheduledWake else { return false }
            var text = Hydration.strippingOrigin(result.result)
            let parsed = CronDeliveries.parse(text)
            if let parsed { text = parsed.body }
            text = BackgroundResults.readable(text).trimmingCharacters(in: .whitespacesAndNewlines)
            if let job = parsed?.job ?? result.cronJob {
                // withoutJobLead deliberately retains an empty title for rendering; unread needs content instead.
                let letters = { (s: String) in s.lowercased().filter { $0.isLetter || $0.isNumber } }
                if letters(text) == letters(job) { return false }
                text = CronDeliveries.withoutJobLead(text, job: job)
            }
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return !text.isEmpty && !Hydration.isSilentWords(text) && text != Hydration.silentRunText
                && BackgroundResults.fromBot(text) == nil && !TimelineNotes.isScheduledWake(text)
        case .phoneResult:
            return true
        case .error, .prompt, .slashOutput:
            return true
        case .toolRun, .thought, .day, .notice, .modelFallback, .caption, .stoppedEarly, .waiting, .sendState, .actions,
             .activity, .reactions, .thread,   // [threads] a thread speaks for itself (its own chat's row)
             .contextLine:
            return false
        }
    }

}
