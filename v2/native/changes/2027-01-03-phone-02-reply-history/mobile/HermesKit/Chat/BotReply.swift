// [bot-reply] A turn another bot starts runs in this bot's chat, and its answer goes back to the bot that asked. Hermes
// stores that answer as "[SILENT]" flagged `bot_reply_withheld`, before it sends `message.complete`, which still
// carries the whole text. So such a turn is only a candidate until its stored row is read: nothing of its words is
// drawn, previewed, counted unread or alerted before that. Decided by ids and stored fields, never by wording.

import Foundation

nonisolated enum BotReply {
    /// What names a candidate turn's rows. At least one of the three is set.
    struct Identity: Sendable, Equatable {
        var finalRow: Int?
        var admission: String?
        var submission: String?
    }

    enum Verdict: Sendable, Equatable {
        /// Written to the other bot: never shown.
        case withheld
        /// Meant for the person (a cron report delivered through `bot:`, or a server that didn't withhold it).
        case visible(row: Int?, text: String)
        /// The row couldn't be read.
        case unknown
    }

    /// Waits before each try: the row is stored before `message.complete`, so the first read normally decides.
    static let retryDelays: [Duration] = [.zero, .seconds(1), .seconds(3)]
    /// Rows read per try.
    static let tail = 24
    /// Admissions remembered.
    static let kept = 256

    /// `bot:<delivery id>`. Some deliveries with no bot behind them use it too, so it only makes a candidate.
    static func isBotSubmission(_ id: String?) -> Bool { id?.hasPrefix("bot:") == true }

    static func admission(_ event: GatewayEvent) -> String? {
        event.admissionId.flatMap { $0.isEmpty ? nil : $0 } ?? event.payload["admission_id"]?.nonEmptyString
    }

    /// All readers of one connection can see its pending turns. Another account
    /// may use the same admission ID; never suppress that account’s reply.
    private struct Key: Hashable {
        let owner: ObjectIdentifier
        let admission: String
    }

    private struct Entry {
        weak var client: (any GatewayClient)?
        let submission: String
    }

    @MainActor private static var pendingByID: [Key: Entry] = [:]

    @MainActor static func known(_ id: String, client: (any GatewayClient)?) -> String? {
        guard let client, let entry = pendingByID[Key(owner: ObjectIdentifier(client), admission: id)],
              entry.client === client else { return nil }
        return entry.submission
    }

    /// Records the bot turns `pending` names (`session.info`, a resume or activate snapshot).
    @MainActor static func note(client: (any GatewayClient)?, pending: JSONValue?) {
        guard let client else { return }
        for item in PendingAdmissions.parse(pending) where isBotSubmission(item.inputId) {
            let input = item.inputId
            if pendingByID.count >= kept { pendingByID.removeAll() }
            let key = Key(owner: ObjectIdentifier(client), admission: item.admissionId)
            pendingByID[key] = Entry(client: client, submission: input)
        }
    }

    /// The candidate a turn's end is, or nil for every other turn (which is not delayed). A failed turn has no reply.
    @MainActor static func candidate(_ event: GatewayEvent, client: (any GatewayClient)?) -> Identity? {
        guard event.type == "message.complete" else { return nil }
        let p = event.payload
        let admission = admission(event)
        let named = p["persisted_turn"]?["submission_id"]?.nonEmptyString
        let submission = named ?? admission.flatMap { known($0, client: client) }
        guard isBotSubmission(submission) else { return nil }
        return Identity(finalRow: p["persisted_turn"]?["final_assistant_row_id"]?.positiveInt ?? p["row_id"]?.positiveInt,
                        admission: admission, submission: submission)
    }

    static func isWithheld(_ row: JSONValue) -> Bool {
        row["role"]?.string == "assistant" && row["display_metadata"]?.looseObject?["bot_reply_withheld"] == .bool(true)
    }

    static func projected(_ event: GatewayEvent, text: String) -> GatewayEvent {
        var copy = event
        var payload = event.payload.object ?? [:]
        payload["text"] = .string(text)
        copy.payload = .object(payload)
        return copy
    }

    /// What the stored rows (oldest first) say about the turn `identity` names.
    static func verdict(rows: [JSONValue], identity: Identity) -> Verdict {
        func silenced(_ row: JSONValue) -> Bool {
            isWithheld(row) && row["display_metadata"]?.looseObject?["silence_admission_id"]?.nonEmptyString == identity.admission
        }
        if identity.admission != nil, rows.contains(where: silenced) { return .withheld }
        func words(_ row: JSONValue) -> String {
            Hydration.text(from: Hydration.displayOverride(row) ?? row["content"])
        }
        func shown(_ row: JSONValue) -> Verdict {
            if isWithheld(row) { return .withheld }
            let text = words(row)
            return .visible(row: HistoryPage.rowId(row), text: row["display_kind"]?.string == "hidden" ? "" : text)
        }
        // A step that calls tools, or a row without words, is not the turn's answer and proves nothing about it.
        func answers(_ row: JSONValue) -> Bool {
            row["role"]?.string == "assistant" && ((row["tool_calls"]?.array ?? []).isEmpty)
                && (isWithheld(row) || !words(row).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        if let final = identity.finalRow {
            guard let row = rows.first(where: { HistoryPage.rowId($0) == final && answers($0) }) else {
                return .unknown
            }
            return shown(row)
        }
        // No row id: the turn is the rows under the incoming message stored with this submission.
        guard let submission = identity.submission,
              let start = rows.lastIndex(where: { $0["role"]?.string == "user" && $0["platform_message_id"]?.string == submission })
        else { return .unknown }
        let turn = rows[(start + 1)...].prefix { $0["role"]?.string != "user" }
        guard let last = turn.last(where: answers) else {
            return .unknown
        }
        return shown(last)
    }

    /// Reads the chat's newest rows until they decide, at most `delays.count` times.
    static func read(client: any GatewayClient, profile: String?, storedId: String, identity: Identity,
                     delays: [Duration] = retryDelays) async -> Verdict {
        var query = [URLQueryItem(name: "limit", value: String(tail)), URLQueryItem(name: "order", value: "latest"),
                     URLQueryItem(name: "inline_images", value: "false")]
        if let profile, !profile.isEmpty { query.insert(URLQueryItem(name: "profile", value: profile), at: 0) }
        let path = "/api/sessions/\(HistoryRequest.encodePathSegment(storedId))/messages"
        for delay in delays {
            if delay > .zero { try? await Task.sleep(for: delay) }
            if Task.isCancelled { break }
            guard let data = try? await client.get(path, query), let root = try? JSONValue.parseFast(data),
                  let rows = root["messages"]?.array else { continue }
            let verdict = verdict(rows: rows, identity: identity)
            if verdict != .unknown { return verdict }
        }
        return .unknown
    }
}
