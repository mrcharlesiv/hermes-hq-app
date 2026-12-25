import Foundation

/// Read-only shared prompts from `GET /api/plugins/hermes-hq-push/watch/asks` (plugin 0.9.112+).
/// This is partial coverage, not the phone's Desktop/server-request registry and not an answer capability.
nonisolated struct WatchAsk: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// `options` may be empty (an open question); `allowsCustom`: the person may answer in their own words.
        case question(options: [String], allowsCustom: Bool)
        /// The decisions Hermes offers for this command, in the iPhone's order. Only Reject when the command is too
        /// long to show whole on the watch (`whole` false).
        case approval(command: String, choices: [WatchApprovalChoice], whole: Bool)
    }

    /// The gateway's own id for it (Hermes's prompt id).
    let id: String
    /// The question, or why the command needs approval.
    var text: String
    var kind: Kind
    var generation: Int? = nil
    /// The listing does not include an edit diff; such approvals require the iPhone.
    var edit = false
    /// The person may pick several of the choices (`multi_select`).
    var multiSelect = false
    /// How many jobs a schedule card lists (`jobs`); 0 for every other approval. Allowing such a card means choosing
    /// which jobs to save, which only the iPhone can show.
    var jobs = 0
    /// The listed jobs' names, when the gateway names them (plugin with `jobs`); shown, never chosen from, here.
    var jobNames: [String] = []
    /// Hermes's own word for a card that is not a command (`approval_kind`: `schedule`, `schedule_edit`…).
    var approvalKind: String? = nil
    /// One question of a card that asks several (`batch`): which one this is, and of how many.
    var batch: WatchAskBatch? = nil
    /// Local provenance. Only a successful HTTP listing can mark a row as watch_asks.
    var source = "legacy"

    var isApproval: Bool { if case .approval = kind { true } else { false } }

    /// A review projection only. No optimistic answer, retry attempt or success receipt is synthesized here.
    func message() -> WatchMessage {
        var message = projection()
        message.askNote = limit.map { isApproval ? $0.sentence : $0.questionSentence }
        message.askStep = batch?.label
        return message
    }

    private func projection() -> WatchMessage {
        switch kind {
        case .question(let options, let allowsCustom):
            return WatchMessage(id: "ask-\(id)", isUser: false, text: text,
                                question: WatchQuestion(options: options, allowsCustom: allowsCustom), askID: id,
                                askGeneration: generation)
        case .approval(let command, let choices, let whole):
            return WatchMessage(id: "ask-\(id)", isUser: false, text: text.isEmpty ? WatchApprovalWords.fallback : text, approval: true,
                                command: command, askID: id, askGeneration: generation, askCommandComplete: whole, approvalChoices: choices)
        }
    }
}

/// Which question of a several-question card a row is (`"batch": {"index": 1, "of": 3}`).
nonisolated struct WatchAskBatch: Equatable, Sendable {
    let index: Int
    let of: Int

    /// "1 of 3"; nil for a card with one question.
    var label: String? { of > 1 ? "\(index) of \(of)" : nil }
    var hasMore: Bool { index < of }

    /// The request a row id belongs to (`srq-…:q0` → `srq-…`): the questions of one card share it.
    static func request(of id: String) -> String? {
        guard let colon = id.lastIndex(of: ":"), colon != id.startIndex else { return nil }
        return String(id[..<colon])
    }

    /// How many jobs a card says it lists, from Hermes's own wording, when the gateway sends no `jobs`: 0 unless the
    /// command is the schedule tool's and the description starts "Schedule these N jobs:".
    static func jobsWorded(command: String, description: String) -> Int {
        guard command.hasPrefix("<cronjob_manage>"), description.hasPrefix("Schedule these "),
              let count = Int(description.dropFirst("Schedule these ".count).prefix(while: \.isNumber)), count > 1 else { return 0 }
        return count
    }
}

nonisolated enum WatchAsksWire {
    static let path = "/api/plugins/hermes-hq-push/watch/asks"

    /// `bot`, not `profile`: Hermes sends a plugin request whose `?profile=` names another bot to that bot's own plugin
    /// host, where no chat runs; `bot` keeps it in the gateway that runs every bot's chats.
    static func query(session: String, bot: String) -> [URLQueryItem] {
        [URLQueryItem(name: "session", value: session), URLQueryItem(name: "bot", value: bot)]
    }

    /// What `GET /watch/asks` said.
    enum Listing: Equatable, Sendable {
        /// The questions and approvals waiting, oldest first; `working`: a turn runs in the chat.
        case asks([WatchAsk], working: Bool)
        /// A plugin without these routes (older than 0.9.112), or a Hermes it can't answer on: no cards, as before.
        case unsupported
        /// No usable answer this time (offline, signed out, a gateway error): keep what is on screen.
        case unavailable
        /// Explicit consent/ownership refusal: do not retry until this source is replaced or reopened.
        case refused
    }

    /// Counts only; never log row contents, IDs, unknown kind strings, URLs or answers.
    static func discovery(status: Int, body: Data) -> String {
        let state: String
        switch listing(status: status, body: body) {
        case .asks(_, let working): state = "state=listed working=\(working)"
        case .unsupported: state = "state=unsupported hidden=unsupported_route"
        case .refused: state = "state=refused hidden=ownership_or_consent"
        case .unavailable: state = "state=unavailable hidden=\((200..<300).contains(status) ? "malformed" : "http_error")"
        }
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let rows = object["asks"] as? [[String: Any]] else {
            return "status=\(status) \(state) count=0 srq=not_covered"
        }
        let decoded = rows.compactMap(ask)
        let approvals = decoded.filter(\.isApproval).count
        return "status=\(status) \(state) count=\(rows.count) questions=\(decoded.count - approvals) approvals=\(approvals) hidden_unsupported_or_malformed=\(rows.count - decoded.count) writes=review_only srq=not_covered"
    }

    /// An unopened Bot Chat has no other authority context. A mismatched row or duplicate ID is not a snapshot.
    static func matchesSession(_ body: Data, session: String) -> Bool {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              object["session_id"] as? String == session, let rows = object["asks"] as? [[String: Any]] else { return false }
        var ids = Set<String>()
        return rows.allSatisfy { row in
            guard let id = row["id"] as? String, !id.isEmpty, ids.insert(id).inserted else { return false }
            return row["session_id"] == nil || row["session_id"] as? String == session
        }
    }

    /// The chat's id a 200 answer to the watch's own read of `asked` speaks for. The plugin answers with the id Hermes
    /// keeps the chat under, which is not the one asked for once the chat was compressed (the iPhone hands over the
    /// newest segment's id). Another id is taken only from a whole answer (`ok`) whose rows agree with it.
    static func ownSession(_ body: Data, asked: String) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let own = object["session_id"] as? String,
              own == asked || (object["ok"] as? Bool == true
                  && own.range(of: "^[A-Za-z0-9][A-Za-z0-9._:@+-]{0,255}$", options: .regularExpression) != nil),
              matchesSession(body, session: own) else { return nil }
        return own
    }

    static func listing(status: Int, body: Data) -> Listing {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let error = object?["error"] as? String
        // FastAPI's own 404 ({"detail": "Not Found"}) is a plugin without the route; the plugin's own 404 is a chat it
        // doesn't know, which has nothing waiting.
        if status == 403, let error,
           ["plugin_disabled", "plugin_consent_withheld", "not_owner", "permission_denied", "profile_mismatch"].contains(error) {
            return .refused
        }
        if status == 404 { return error == nil ? .unsupported : .unavailable }
        if status == 501 { return .unsupported }
        guard (200..<300).contains(status), let object, let rows = object["asks"] as? [Any] else { return .unavailable }
        return .asks(rows.enumerated().map { index, value in
            let row = value as? [String: Any] ?? [:]
            guard var decoded = ask(row) else {
                return WatchAsk(id: "unidentified-\(index)", text: "Review on iPhone", kind: .question(options: [], allowsCustom: false))
            }
            // Explicit legacy provenance is never upgraded, even when returned by this route.
            if row["source"] == nil || row["source"] as? String == "watch_asks" { decoded.source = "watch_asks" }
            return decoded
        }, working: object["working"] as? Bool ?? false)
    }

    /// One row; nil for one this build doesn't know (a newer kind, a malformed row), which is left out.
    static func ask(_ row: [String: Any]) -> WatchAsk? {
        guard var value = decodeAsk(row) else { return nil }
        value.generation = row["execution_generation"] as? Int ?? row["generation"] as? Int
        value.edit = row["edit"] as? Bool ?? false
        if case .question(let options, _) = value.kind { value.multiSelect = row["multi_select"] as? Bool == true && !options.isEmpty }
        if case .approval(let command, _, _) = value.kind {
            value.approvalKind = (row["approval_kind"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) }
            let listed = row["jobs"] as? [Any]
            value.jobNames = (listed ?? []).compactMap { ($0 as? [String: Any])?["name"] as? String }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            // A gateway that does not name the jobs still words such a card in one fixed way
            // (Hermes's `tools/cronjob_turn_proposals.py`): read as a card of jobs, it can only be denied here.
            value.jobs = listed?.count ?? row["jobs"] as? Int ?? WatchAskBatch.jobsWorded(command: command, description: value.text)
        }
        if !value.isApproval, let batch = row["batch"] as? [String: Any], let index = batch["index"] as? Int,
           let of = batch["of"] as? Int, index >= 1, index <= of, of <= 50 {
            value.batch = WatchAskBatch(index: index, of: of)
        }
        return value
    }

    private static func decodeAsk(_ row: [String: Any]) -> WatchAsk? {
        guard let id = row["id"] as? String, !id.isEmpty else { return nil }
        switch row["kind"] as? String {
        case "question":
            guard let question = row["question"] as? String else { return nil }
            let options = (row["choices"] as? [String] ?? []).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return WatchAsk(id: id, text: question, kind: .question(options: options, allowsCustom: row["allows_text"] as? Bool ?? true))
        case "approval":
            let choices = (row["choices"] as? [String] ?? []).compactMap(choice)
            guard !choices.isEmpty else { return nil }
            // What an approval says it does is its description as much as its command (a schedule card's jobs are
            // only there). The plugin cuts it at 1,000 characters without a mark: at the limit it is read as cut,
            // and a card that may be cut can only be denied here.
            let description = row["description"] as? String ?? ""
            let whole = (row["whole_command"] as? Bool ?? false) && description.unicodeScalars.count < WatchAsk.descriptionMax
            return WatchAsk(id: id, text: description,
                            kind: .approval(command: row["command"] as? String ?? "", choices: choices, whole: whole))
        default:
            return WatchAsk(id: id, text: "Review on iPhone", kind: .question(options: [], allowsCustom: false))
        }
    }

    /// Hermes's names for the decisions (`once`, `session`, `always`, `deny`).
    static func choice(_ wire: String) -> WatchApprovalChoice? {
        switch wire {
        case "once": .runOnce
        case "session": .allowForChat
        case "always": .alwaysAllow
        case "deny": .reject
        default: nil
        }
    }

    /// Decision intents are never automatically retried, even when delivery is unknown.
    static func worthRetrying(status: Int?) -> Bool {
        // No decision retries, including transport outcomes that could have admitted a write.
        false
    }
}

extension WatchApprovalChoice {
    /// The choice a receipt name stands for (`WatchStore.approve` passes the receipt name).
    nonisolated init?(receiptName: String) {
        guard let found = Self.allCases.first(where: { $0.receiptName == receiptName || $0.rawValue == receiptName }) else { return nil }
        self = found
    }
}

extension WatchMessage {
    /// Whether this approval takes `choice`: a live one only the decisions Hermes offers, the demo's all of them.
    nonisolated func offers(_ choice: WatchApprovalChoice) -> Bool { approvalChoices?.contains(choice) ?? true }
    /// Allow for This Chat or Always Allow is on offer (the "More…" button).
    nonisolated var offersMore: Bool { offers(.allowForChat) || offers(.alwaysAllow) }
}
