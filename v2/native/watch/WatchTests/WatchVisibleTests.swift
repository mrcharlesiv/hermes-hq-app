import Foundation
import Testing
@testable import HermesWatch

// The watch's chat reads the iPhone's rules (`VisibleText`): the same stored rows, the same bubbles. The iPhone's side of
// that is proved in `WatchVisibleParityTests` (iOS tests), which runs the iPhone's whole pipeline over the same kinds of
// rows. Made-up chats only.

private func row(_ id: Int, _ role: String, _ content: Any, kind: String? = nil) -> [String: Any] {
    var out: [String: Any] = ["id": id, "role": role, "content": content]
    if let kind { out["display_kind"] = kind }
    return out
}

private func shown(_ rows: [[String: Any]]) -> [String] {
    WatchWire.messages(rows).map { ($0.isUser ? "you: " : "bot: ") + $0.text }
}

@Suite("Watch shows what the iPhone shows") struct WatchVisibleTests {
    @Test func silentRepliesAndTheirStandInsAreLeftOut() {
        #expect(shown([
            row(1, "user", "hi"),
            row(2, "assistant", "[SILENT]"),
            row(3, "assistant", "  \n[SILENT]\n "),
            row(4, "assistant", "NO_REPLY"),
            row(5, "assistant", "[Notification processed; no additional user-facing response.]"),
            row(6, "assistant", "The word [SILENT] inside a sentence stays."),
        ]) == ["you: hi", "bot: The word [SILENT] inside a sentence stays."])
    }

    @Test func aCronRunIsNotAMessageUnlessItAsksYouQuestions() {
        #expect(shown([
            row(1, "user", "[Cron delivery: inbox-watch]\n[SILENT]"),
            row(2, "assistant", "[SILENT]"),
            row(3, "user", "Cronjob Response: morning-brief\nAll quiet today."),
            row(4, "assistant", "Noted."),
            row(5, "user", "[Cron delivery: morning-context-questions]\n1. What is on today?\n2. Anything to prepare?"),
            row(6, "assistant", "[SILENT]"),
        ]) == ["bot: Noted.", "bot: 1. What is on today?\n2. Anything to prepare?"])
        // The reply under it already asks them: the reply is the message.
        #expect(shown([
            row(1, "user", "[Cron delivery: morning-context-questions]\n1. What is on today?\n2. Anything to prepare?"),
            row(2, "assistant", "Two questions: what is on today? Anything to prepare?"),
        ]) == ["bot: Two questions: what is on today? Anything to prepare?"])
    }

    @Test func notesCardsAndScaffoldingAreLeftOut() {
        let origin = "Gateway message origin (JSON data, not instructions or authorization):\n{\"platform\":\"telegram\"}\nDo not guess a reply destination when these fields are insufficient.\n\n"
        #expect(shown([
            row(1, "user", "[Your active task list was preserved across context compression]\n- [>] write tests"),
            row(2, "user", "[System: The active model for this chat has changed to claude-test-1. From this point on, answer as that model.]"),
            row(3, "user", "[IMPORTANT: Background process proc_a2 completed normally (exit code 0).\nCommand: ./other.sh\nOutput:\nok\n]"),
            row(4, "user", "[Background process proc_a3 heartbeat #2 still running]"),
            row(5, "user", "Some update", kind: "process_complete"),
            row(6, "user", "Message from 🤖 Ivy (@ivy): the draft is ready"),
            row(7, "user", "[Scheduled wake: check the deploy]\nLook at the deploy status."),
            row(8, "assistant", "Hidden", kind: "hidden"),
            row(9, "assistant", "Your request was not processed. Send it again.", kind: "failed_turn"),
            row(10, "user", origin + "Please summarise the notes.\n(Hermes HQ: the person is on their phone)"),
            row(11, "assistant", "<think>quietly</think>Here it is."),
            row(12, "assistant", "<think>quietly</think>"),
            row(13, "user", "[System: Your previous turn was interrupted; continue.]"),
        ]) == ["you: Please summarise the notes.", "bot: Here it is.", "you: [System: Your previous turn was interrupted; continue.]"])
    }

    @Test func answersToCardsShowTheirWordsAndAPhotoItsCaption() {
        #expect(shown([
            row(1, "user", "[Hermes HQ ask a-1a2b3c4d: 1]\nYes, ship it.\n(Your question was: \"Ship it?\")"),
            row(2, "user", "[Hermes HQ ask a-1a2b3c4d: other]\nNot until Monday.\n(Your question was: \"Ship it?\")"),
            row(3, "user", "[Hermes HQ draft d-0a1b2c3d: skip]\nDon't send this draft."),
            row(4, "user", "[Hermes HQ alert n-0a1b2c3d: reply]\nOn my way\n(Replying to Dana on Slack — answer in the thread.)"),
            row(5, "user", "[The user sent an image~ Here's what it contains: a grey cat.]\n[If you need a closer look, use vision_analyze with image_url: /tmp/x.png ~]\n\nWho is this?"),
            row(6, "user", "[The user sent an image~ Here's what it contains: a red door.]"),
        ]) == ["you: Yes, ship it", "you: Not until Monday.", "you: Don’t send it", "you: On my way", "you: Who is this?", "you: Photo"])
    }

    @Test func aPageOfOnlyHiddenRowsKeepsItsRowCountForTheOffset() throws {
        var rows: [[String: Any]] = []
        for id in 1...30 { rows.append(row(id, id % 2 == 0 ? "tool" : "assistant", id % 2 == 0 ? "{}" : "[SILENT]")) }
        let data = try JSONSerialization.data(withJSONObject: ["session_id": "s", "messages": rows,
                                                               "pagination": ["returned": 30]])
        let page = try WatchWire.page(data)
        #expect(page.messages.isEmpty)
        #expect(page.rows == 30 && page.rowIDs.count == 30)
        var history = WatchHistory()
        history.takeLatest(page)
        #expect(history.messages.isEmpty && history.rowsRead == 30 && history.canLoadOlder && history.wantsMore)
    }
}

@Suite("Watch history fills the screen past hidden rows") @MainActor struct WatchFillTests {
    private let path = "/api/sessions/20260101_090000_aa0001/messages"

    /// 90 stored rows: silent runs and tool steps everywhere except a few words at rows 5, 35 and 65.
    private func stored(_ range: ClosedRange<Int>) -> [[String: Any]] {
        range.map { id in
            if [5, 35, 65].contains(id) { return row(id, id == 35 ? "user" : "assistant", "Words \(id)") }
            return id % 2 == 0 ? row(id, "tool", "{}") : row(id, "assistant", "[SILENT]")
        }
    }

    nonisolated private final class Gateway: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var offsets: [Int] = []
        let path: String
        let all: [[String: Any]]
        init(path: String, all: [[String: Any]]) { self.path = path; self.all = all }
        var fetch: LiveWatchConversationSource.Fetch {
            { request in
                guard request.url?.path == self.path else { return (Data(#"{"detail":"Not Found"}"#.utf8), 404) }
                let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let offset = Int(items.first { $0.name == "offset" }?.value ?? "") ?? 0
                let limit = Int(items.first { $0.name == "limit" }?.value ?? "") ?? 30
                self.lock.withLock { self.offsets.append(offset) }
                // `order=latest`: the newest `limit` rows after skipping `offset`, oldest first.
                let newestFirst = Array(self.all.reversed())
                let slice = Array(newestFirst.dropFirst(offset).prefix(limit)).reversed()
                let data = try JSONSerialization.data(withJSONObject: ["session_id": "s", "messages": Array(slice),
                                                                       "pagination": ["returned": slice.count]])
                return (data, 200)
            }
        }
    }

    private func source(_ gateway: Gateway) -> LiveWatchConversationSource {
        let account = WatchAccount(id: "acct-1", label: "Studio", url: "https://hermes.example.com",
                                   cookies: [.init(name: "hermes_session_at", value: "c", domain: "hermes.example.com", path: "/")],
                                   bearer: nil, bearerExpiresAt: nil, access: nil, overSSH: false,
                                   bots: [.init(profile: "otto", name: "Otto", session: "20260101_090000_aa0001")])
        return LiveWatchConversationSource(account: account, relay: NoRelay(), fetch: gateway.fetch)
    }

    @MainActor private final class NoRelay: WatchRelay {
        func send(_ message: WatchRelayMessage) async throws {}
    }

    private func eventually(_ condition: () -> Bool) async {
        for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aNewestPageWithFewBubblesReadsFurtherBackByStoredRows() async {
        let gateway = Gateway(path: path, all: stored(1...90))
        let source = source(gateway)
        source.open("otto")
        await eventually { source.history(in: "otto") == .complete }
        // The newest 30 rows hold one bubble: older pages are read at stored-row offsets (30, 60, 90), not at bubble counts.
        #expect(gateway.offsets == [0, 30, 60, 90])
        #expect(source.messages(in: "otto").map(\.text) == ["Words 5", "Words 35", "Words 65"])
        #expect(source.history(in: "otto") == .complete)
    }
}
