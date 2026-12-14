// Chat cards: the plugin's real task JSON carries `session_id`; a chat's cards are matched by that id; the strip's fold
// and ordering rules; and the store reads only the boards that changed.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

private func taskJSON(_ id: String, status: String, session: String?, assignee: String? = "worker", completed: Double? = nil,
                      summary: String? = nil, block: String? = nil, run: Double? = nil, title: String? = nil) -> String {
    // The keys `_task_dict` (asdict(Task) + latest_summary + current_run_started_at) sends.
    let sid = session.map { "\"\($0)\"" } ?? "null"
    let who = assignee.map { "\"\($0)\"" } ?? "null"
    return """
    {"id":"\(id)","title":"\(title ?? "Card \(id)")","body":null,"assignee":\(who),"status":"\(status)","priority":0,
     "created_by":"default","created_at":1000,"started_at":\(run.map { String($0) } ?? "null"),
     "completed_at":\(completed.map { String($0) } ?? "null"),"workspace_kind":"scratch","workspace_path":null,
     "tenant":null,"result":null,"session_id":\(sid),"block_kind":\(block.map { "\"\($0)\"" } ?? "null"),
     "latest_summary":\(summary.map { "\"\($0)\"" } ?? "null"),"current_run_started_at":\(run.map { String($0) } ?? "null"),
     "comment_count":0,"age":{"created_age_seconds":5}}
    """
}

private func boardJSON(now: Double, _ tasks: [(String, String)]) -> JSONValue {
    var columns: [String: [String]] = [:]
    for (status, task) in tasks { columns[status, default: []].append(task) }
    let cols = columns.map { "{\"name\":\"\($0.key)\",\"tasks\":[\($0.value.joined(separator: ","))]}" }
    return try! JSONValue.parse(Data("{\"columns\":[\(cols.joined(separator: ","))],\"assignees\":[],\"latest_event_id\":4,\"now\":\(now)}".utf8))
}

private func card(_ id: String, _ status: String, session: String = "chat-1", done: Double? = nil, block: String? = nil,
                  run: Double? = nil, created: Double? = 1000) -> ChatCard {
    ChatCard(board: "hq", boardName: "HQ", taskId: id, sessionId: session, title: id, status: status,
             blockKind: block, runStartedAt: run, completedAt: done, createdAt: created)
}

struct ChatCardsWireTests {
    @Test func taskDecodesSessionIdFromThePluginsJSON() throws {
        let json = try JSONValue.parse(Data(taskJSON("t_1", status: "running", session: "local-2ab30256939b", summary: "Building",
                                                      run: 1200).utf8))
        let task = try #require(KanbanTask(json: json))
        #expect(task.sessionId == "local-2ab30256939b")
        #expect(task.currentRunStartedAt == 1200)
        #expect(task.latestSummary == "Building")
    }

    @Test func aCardFromTheBoardOrCLIHasNoChat() throws {
        let json = try JSONValue.parse(Data(taskJSON("t_2", status: "ready", session: nil).utf8))
        #expect(try #require(KanbanTask(json: json)).sessionId == nil)
        let blank = try JSONValue.parse(Data(taskJSON("t_3", status: "ready", session: "").utf8))
        #expect(try #require(KanbanTask(json: blank)).sessionId == nil)
    }

    @Test func boardsCarryCountsAndTheBoardItsClock() throws {
        let boards = KanbanBoards(json: try JSONValue.parse(Data(#"{"boards":[{"slug":"hq","name":"HQ","total":3,"is_current":true,"counts":{"running":1,"done":2}}],"current":"hq"}"#.utf8)))
        #expect(boards.boards[0].counts == ["running": 1, "done": 2])
        let old = KanbanBoards(json: try JSONValue.parse(Data(#"{"boards":[{"slug":"hq"}],"current":"hq"}"#.utf8)))
        #expect(old.boards[0].counts == nil)
        #expect(KanbanBoard(json: boardJSON(now: 5000, [])).serverNow == 5000)
    }

    @Test func aSavedSnapshotKeepsOrLacksTheField() throws {
        var task = KanbanTask(id: "t", title: "x", status: "done")
        let without = try JSONDecoder().decode(KanbanTask.self, from: try JSONEncoder().encode(task))
        #expect(without.sessionId == nil, "a snapshot written before the field existed has no key for it")
        task.sessionId = "local-1"
        #expect(try JSONDecoder().decode(KanbanTask.self, from: try JSONEncoder().encode(task)).sessionId == "local-1")
    }
}

struct ChatCardRulesTests {
    @Test func onlyWorkInFlightIsTrackedAndOnlyForChatsCards() throws {
        func task(_ status: String, session: String? = "s", assignee: String? = "w", done: Double? = nil) throws -> KanbanTask {
            try #require(KanbanTask(json: try JSONValue.parse(Data(taskJSON("t", status: status, session: session, assignee: assignee,
                                                                            completed: done).utf8))))
        }
        for status in ["running", "ready", "review", "blocked"] { #expect(ChatCardRules.tracked(try task(status), now: 2000)) }
        #expect(ChatCardRules.tracked(try task("todo"), now: 2000))
        #expect(!ChatCardRules.tracked(try task("todo", assignee: nil), now: 2000), "a todo card nobody will pick up isn't work in flight")
        #expect(!ChatCardRules.tracked(try task("triage"), now: 2000))
        #expect(!ChatCardRules.tracked(try task("archived"), now: 2000))
        #expect(!ChatCardRules.tracked(try task("running", session: nil), now: 2000), "board and CLI cards belong to no chat")
        #expect(ChatCardRules.tracked(try task("done", done: 1900), now: 2000))
        #expect(!ChatCardRules.tracked(try task("done", done: 100), now: 2000), "old history is never kept")
    }

    @Test func finishedRowsFoldAfterThirtySecondsBlockedStays() {
        let cards = [card("a", "done", done: 1000), card("b", "blocked"), card("c", "running", run: 900), card("d", "done", done: 980)]
        #expect(ChatCardRules.shown(cards, now: 1005).map(\.taskId) == ["b", "c", "a", "d"])
        #expect(ChatCardRules.shown(cards, now: 1010).map(\.taskId) == ["b", "c", "a"], "d finished 30 s ago: folded")
        #expect(ChatCardRules.shown(cards, now: 1020).map(\.taskId) == ["b", "c", "a"])
        #expect(ChatCardRules.shown(cards, now: 1031).map(\.taskId) == ["b", "c"])
        #expect(ChatCardRules.shown(cards, now: 100_000).map(\.taskId) == ["b", "c"], "blocked and running never fold")
    }

    @Test func blockedFirstThenRunningThenReadyThenWaitingThenDone() {
        let cards = [card("done", "done", done: 995), card("wait", "todo"), card("ready", "ready"), card("run", "running"),
                     card("rev", "review"), card("block", "blocked")]
        #expect(ChatCardRules.shown(cards, now: 1000).map(\.taskId) == ["block", "run", "rev", "ready", "wait", "done"])
    }

    @Test func nextFoldNamesTheSoonestFinishedRow() {
        let cards = [card("a", "done", done: 990), card("b", "done", done: 1000), card("c", "running")]
        #expect(ChatCardRules.nextFold(cards, now: 1005) == 15)
        #expect(ChatCardRules.nextFold([card("c", "running")], now: 1005) == nil)
        #expect(ChatCardRules.nextFold([card("a", "done", done: 100)], now: 1005) == nil)
    }

    @Test func aChatIsWorkingWhileACardRunsWaitsForItsBotOrIsChecked() {
        #expect(ChatCardRules.isWorking([card("a", "running")]))
        #expect(ChatCardRules.isWorking([card("a", "ready")]))
        #expect(ChatCardRules.isWorking([card("a", "review")]))
        #expect(!ChatCardRules.isWorking([card("a", "blocked"), card("b", "todo"), card("c", "done", done: 1)]))
    }

    @Test func blockedNeedsYouUnlessItWaitsOnAnotherCardOrRetries() {
        #expect(ChatCardRules.needsYou(card("a", "blocked", block: "needs_input")))
        #expect(ChatCardRules.needsYou(card("a", "blocked", block: "capability")))
        #expect(ChatCardRules.needsYou(card("a", "blocked")))
        #expect(!ChatCardRules.needsYou(card("a", "blocked", block: "dependency")))
        #expect(!ChatCardRules.needsYou(card("a", "blocked", block: "transient")))
        #expect(!ChatCardRules.needsYou(card("a", "running")))
    }

    @Test func wordsAreShortAndPlain() {
        let cards = [card("a", "running"), card("b", "running"), card("c", "blocked", block: "needs_input")]
        #expect(ChatCardRules.value(cards) == "1 blocked · 2 running")
        #expect(ChatCardRules.pillWords(cards) == "3 cards · 1 blocked")
        #expect(ChatCardRules.pillWords([card("a", "blocked")]) == "1 card blocked")
        #expect(ChatCardRules.pillWords([card("a", "running")]) == "1 card")
        #expect(ChatCardRules.pillWords([card("a", "done", done: 1)]) == "Card done")
        #expect(ChatCardRules.value([card("a", "done", done: 1), card("b", "done", done: 1)]) == "2 done")
        #expect(ChatCardRules.value(cards + [card("d", "done", done: 1)]) == "1 blocked · 2 running · 1 done")
        #expect(ChatCardRules.runTime(1000, now: 1012) == "12s")
        #expect(ChatCardRules.runTime(1000, now: 1000 + 4 * 60 + 5) == "4m")
        #expect(ChatCardRules.runTime(1000, now: 1000 + 3600 + 300) == "1h 5m")
        #expect(ChatCardRules.runTime(nil, now: 1) == "")
        let row = ChatCardRules.line(card("a", "running", run: 1000), assigneeName: "Otto", now: 1260)
        #expect(row == "HQ · Otto · Running 4m")
        #expect(ChatCardRules.line(card("a", "blocked", block: "needs_input"), assigneeName: "", now: 1) == "HQ · Needs your input")
        #expect(ChatCardRules.oneLine("  a\n\n b   c ") == "a b c")
        #expect(ChatCardRules.oneLine(String(repeating: "x", count: 300)).count == 140)
    }
}

private final class FakeSource: ChatCardsSource, @unchecked Sendable {
    struct State {
        var boards: [KanbanBoardMeta] = []
        var data: [String: JSONValue] = [:]
        var boardReads: [String] = []
        var boardsReads = 0
    }
    private let state = Mutex(State())
    func set(_ edit: (inout State) -> Void) { state.withLock { edit(&$0) } }
    var reads: [String] { state.withLock { $0.boardReads } }
    func boards() async throws -> KanbanBoards {
        state.withLock { $0.boardsReads += 1; return KanbanBoards(boards: $0.boards, current: "hq") }
    }
    func board(_ slug: String) async throws -> KanbanBoard {
        try state.withLock { s in
            s.boardReads.append(slug)
            guard let json = s.data[slug] else { throw GatewayFailure.connectionChanged }
            return KanbanBoard(json: json)
        }
    }
}

@MainActor
struct ChatCardsStoreTests {
    private func store(_ source: FakeSource, now: @escaping () -> Double = { 2000 }) -> ChatCardsStore {
        ChatCardsStore(source: source, timing: .init(), clock: now, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) })
    }

    private func meta(_ slug: String, _ counts: [String: Int]?, name: String? = nil) -> KanbanBoardMeta {
        KanbanBoardMeta(slug: slug, name: name, total: counts?.values.reduce(0, +), isCurrent: false, counts: counts)
    }

    @Test func matchesACardToItsChatAndNoOther() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1, "todo": 1])]
            $0.data["hq"] = boardJSON(now: 2000, [
                ("running", taskJSON("t_a", status: "running", session: "chat-1", run: 1900)),
                ("todo", taskJSON("t_b", status: "todo", session: "chat-2")),
                ("todo", taskJSON("t_c", status: "todo", session: nil)),
            ])
        }
        let s = store(source)
        await s.pollOnce()
        #expect(s.cards(for: ["chat-1"]).map(\.taskId) == ["t_a"])
        #expect(s.cards(for: ["chat-2"]).map(\.taskId) == ["t_b"])
        #expect(s.cards(for: ["chat-1", "chat-2"]).count == 2, "a chat holding two ids sees both")
        #expect(s.cards(for: ["nobody"]).isEmpty)
        #expect(s.cards(for: []).isEmpty)
        #expect(s.workingSessionIds == ["chat-1"], "the waiting-on-deps card of chat-2 isn't working")
    }

    @Test func readsAllBoardsAndKeepsTheirNames() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1], name: "HQ"), meta("video-stack", ["blocked": 1]), meta("old", ["done": 40])]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c"))])
            $0.data["video-stack"] = boardJSON(now: 2000, [("blocked", taskJSON("t_b", status: "blocked", session: "c", block: "needs_input"))])
            $0.data["old"] = boardJSON(now: 2000, [])
        }
        let s = store(source)
        await s.pollOnce()
        #expect(Set(s.cards(for: ["c"]).map(\.boardName)) == ["HQ", "Video Stack"])
        #expect(!source.reads.contains("old"), "a board with nothing in flight is not read on the first look")
    }

    @Test func aQuietBoardIsNotReadAgainButAChangedOneIs() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1])]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c", run: 1900))])
        }
        var changes = 0
        let s = store(source)
        s.addObserver { changes += 1 }
        await s.pollOnce(); await s.pollOnce(); await s.pollOnce()
        #expect(source.reads == ["hq"], "same counts, inside the minute: no second read")
        #expect(changes == 1)
        source.set {
            $0.boards = [meta("hq", ["done": 1])]
            $0.data["hq"] = boardJSON(now: 2010, [("done", taskJSON("t_a", status: "done", session: "c", completed: 2008, summary: "Shipped"))])
        }
        await s.pollOnce()
        #expect(source.reads == ["hq", "hq"])
        let shown = s.shown(for: ["c"], now: 2010)
        #expect(shown.map(\.status) == ["done"])
        #expect(shown.first?.summary == "Shipped")
        #expect(s.shown(for: ["c"], now: 2060).isEmpty, "folded 30 s after it finished")
        #expect(s.workingSessionIds.isEmpty)
        #expect(changes == 2)
    }

    @Test func aBoardWithWorkInFlightIsReadAgainAfterTheBackstopMinute() async {
        let source = FakeSource()
        var clock = 2000.0
        source.set {
            $0.boards = [meta("hq", ["running": 1])]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c"))])
        }
        let s = store(source, now: { clock })
        await s.pollOnce()
        clock = 2030; await s.pollOnce()
        #expect(source.reads.count == 1)
        clock = 2061; await s.pollOnce()
        #expect(source.reads.count == 2)
    }

    @Test func aGatewayWithoutCountsIsReadEveryBeat() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", nil)]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c"))])
        }
        let s = store(source)
        await s.pollOnce(); await s.pollOnce()
        #expect(source.reads.count == 2)
    }

    @Test func timeComesFromTheGatewayNotThisDevice() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1])]
            $0.data["hq"] = boardJSON(now: 4980, [("running", taskJSON("t_a", status: "running", session: "c"))])
        }
        let s = store(source, now: { 8600 })
        await s.pollOnce()
        // The gateway says it is 5000 and the card finished at 4990; this device's clock is an hour off.
        source.set {
            $0.boards = [meta("hq", ["done": 1])]
            $0.data["hq"] = boardJSON(now: 5000, [("done", taskJSON("t_a", status: "done", session: "c", completed: 4990))])
        }
        await s.pollOnce()
        #expect(s.shown(for: ["c"], now: 8600).count == 1)            // 10 s after it finished, by the gateway's clock
        #expect(s.shown(for: ["c"], now: 8625).isEmpty)               // 35 s
    }

    @Test func aBoardThatWentAwayTakesItsCardsWithIt() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1])]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c"))])
        }
        let s = store(source)
        await s.pollOnce()
        #expect(s.cards(for: ["c"]).count == 1)
        source.set { $0.boards = [] }
        await s.pollOnce()
        #expect(s.cards(for: ["c"]).isEmpty)
    }

    @Test func aFailedReadKeepsWhatItKnew() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1])]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c"))])
        }
        let s = store(source)
        await s.pollOnce()
        source.set { $0.boards = [meta("hq", ["running": 2])]; $0.data["hq"] = nil }
        await s.pollOnce()
        #expect(s.cards(for: ["c"]).count == 1)
    }
}
