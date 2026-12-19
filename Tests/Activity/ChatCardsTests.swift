// Chat cards: the plugin's real task JSON carries `session_id`; a chat's cards are matched by that id; the strip's fold
// and ordering rules; and the store reads only the boards that changed.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

private func taskJSON(_ id: String, status: String, session: String?, assignee: String? = "worker", completed: Double? = nil,
                      summary: String? = nil, block: String? = nil, run: Double? = nil, title: String? = nil,
                      parents: Int = 0) -> String {
    // The keys `_task_dict` (asdict(Task) + latest_summary + current_run_started_at) sends.
    let sid = session.map { "\"\($0)\"" } ?? "null"
    let who = assignee.map { "\"\($0)\"" } ?? "null"
    return """
    {"id":"\(id)","title":"\(title ?? "Card \(id)")","body":null,"assignee":\(who),"status":"\(status)","priority":0,
     "created_by":"default","created_at":1000,"started_at":\(run.map { String($0) } ?? "null"),
     "completed_at":\(completed.map { String($0) } ?? "null"),"workspace_kind":"scratch","workspace_path":null,
     "tenant":null,"result":null,"session_id":\(sid),"block_kind":\(block.map { "\"\($0)\"" } ?? "null"),
     "latest_summary":\(summary.map { "\"\($0)\"" } ?? "null"),"current_run_started_at":\(run.map { String($0) } ?? "null"),
     "comment_count":0,"link_counts":{"parents":\(parents),"children":0},"age":{"created_age_seconds":5}}
    """
}

private func boardJSON(now: Double, _ tasks: [(String, String)]) -> JSONValue {
    var columns: [String: [String]] = [:]
    for (status, task) in tasks { columns[status, default: []].append(task) }
    let cols = columns.map { "{\"name\":\"\($0.key)\",\"tasks\":[\($0.value.joined(separator: ","))]}" }
    return try! JSONValue.parse(Data("{\"columns\":[\(cols.joined(separator: ","))],\"assignees\":[],\"latest_event_id\":4,\"now\":\(now)}".utf8))
}

private func card(_ id: String, _ status: String, session: String = "chat-1", run: Double? = nil, created: Double? = 1000,
                  waitingOn: String? = nil) -> ChatCard {
    ChatCard(board: "hq", boardName: "HQ", taskId: id, sessionId: session, title: id, status: status,
             runStartedAt: run, createdAt: created, waitingOn: waitingOn)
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
    @Test func onlyRunningAndWaitingCardsOfAChatAreTracked() throws {
        func task(_ status: String, session: String? = "s", assignee: String? = "w") throws -> KanbanTask {
            try #require(KanbanTask(json: try JSONValue.parse(Data(taskJSON("t", status: status, session: session, assignee: assignee,
                                                                            completed: status == "done" ? 1900 : nil).utf8))))
        }
        for status in ["running", "review", "ready", "todo", "scheduled"] { #expect(ChatCardRules.tracked(try task(status)), "\(status)") }
        for status in ["done", "blocked", "archived", "triage"] { #expect(!ChatCardRules.tracked(try task(status)), "\(status) leaves the strip") }
        #expect(!ChatCardRules.tracked(try task("todo", assignee: nil)), "a todo card nobody will pick up isn't work in flight")
        #expect(!ChatCardRules.tracked(try task("running", session: nil)), "board and CLI cards belong to no chat")
    }

    @Test func aCardThatFinishedOrGotBlockedLeavesAtOnce() {
        let cards = [card("a", "done"), card("b", "blocked"), card("c", "running", run: 900), card("d", "archived"), card("e", "triage")]
        #expect(ChatCardRules.shown(cards).map(\.taskId) == ["c"])
        #expect(ChatCardRules.shown([card("a", "done"), card("b", "blocked")]).isEmpty)
    }

    @Test func runningFirstThenCheckedThenReadyThenWaiting() {
        let cards = [card("wait", "todo"), card("ready", "ready"), card("run", "running"), card("rev", "review"), card("sched", "scheduled")]
        #expect(ChatCardRules.shown(cards).map(\.taskId) == ["run", "rev", "ready", "sched", "wait"])
        let runs = [card("new", "running", run: 1200), card("old", "running", run: 900)]
        #expect(ChatCardRules.shown(runs).map(\.taskId) == ["old", "new"], "longest-running first")
    }

    @Test func aChatIsWorkingOnlyWhileACardRuns() {
        #expect(ChatCardRules.isWorking([card("a", "running")]))
        #expect(ChatCardRules.isWorking([card("a", "review")]))
        #expect(!ChatCardRules.isWorking([card("a", "ready"), card("b", "todo", waitingOn: "x"), card("c", "scheduled")]))
        #expect(!ChatCardRules.isWorking([]))
    }

    @Test func theFirstUnfinishedParentNamesWhatACardWaitsOn() {
        let status = ["p1": "done", "p2": "running", "p3": "ready"]
        let titles = ["p1": "Done one", "p2": "Build it", "p3": "Test it"]
        #expect(ChatCardRules.waitingOn(parents: ["p1", "p2", "p3"], titles: titles) { status[$0] } == "Build it")
        #expect(ChatCardRules.waitingOn(parents: ["p1"], titles: titles) { status[$0] } == nil, "all parents done: it just waits to start")
        #expect(ChatCardRules.waitingOn(parents: ["gone"], titles: titles) { status[$0] } == nil, "a parent the board dropped is archived")
        #expect(ChatCardRules.waitingOn(parents: ["p2"], titles: [:]) { status[$0] } == nil, "no title to show: plain wording")
        #expect(ChatCardRules.waitingOn(parents: [], titles: [:]) { _ in nil } == nil)
    }

    @Test func wordsAreShortAndPlain() {
        let cards = [card("a", "running"), card("b", "running"), card("c", "todo"), card("d", "ready"), card("e", "done"), card("f", "blocked")]
        #expect(ChatCardRules.counts(cards) == (2, 2))
        #expect(ChatCardRules.value(cards) == "2 running · 2 waiting", "finished and blocked cards are not counted")
        #expect(ChatCardRules.pillWords(cards) == "2 running · 2 waiting")
        #expect(ChatCardRules.value([card("a", "running")]) == "1 running")
        #expect(ChatCardRules.value([card("a", "todo")]) == "1 waiting")
        #expect(ChatCardRules.value([card("a", "running"), card("b", "todo")]) == "1 running · 1 waiting")
        #expect(ChatCardRules.value([]) == "")
        #expect(ChatCardRules.runTime(1000, now: 1012) == "12s")
        #expect(ChatCardRules.runTime(1000, now: 1000 + 4 * 60 + 5) == "4m")
        #expect(ChatCardRules.runTime(1000, now: 1000 + 3600 + 300) == "1h 5m")
        #expect(ChatCardRules.runTime(nil, now: 1) == "")
        #expect(ChatCardRules.line(card("a", "running", run: 1000), assigneeName: "Otto", now: 1260) == "Otto · Running 4m")
        #expect(ChatCardRules.line(card("a", "running", run: 1000), assigneeName: "", now: 1260) == "Running 4m")
        #expect(ChatCardRules.line(card("a", "review", run: 1000), assigneeName: "Otto", now: 1260) == "Otto · Running 4m")
        #expect(ChatCardRules.line(card("a", "ready"), assigneeName: "Otto", now: 1) == "Waiting to start")
        #expect(ChatCardRules.line(card("a", "todo"), assigneeName: "Otto", now: 1) == "Waiting to start")
        #expect(ChatCardRules.line(card("a", "todo", waitingOn: "Build it"), assigneeName: "Otto", now: 1) == "Waiting on Build it")
        #expect(ChatCardRules.line(card("a", "scheduled"), assigneeName: "", now: 1) == "Waiting to start")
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
        var parents: [String: [String]] = [:]
        var taskReads: [String] = []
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
    func task(_ id: String, board: String) async throws -> KanbanTaskDetail {
        try state.withLock { s in
            s.taskReads.append(id)
            let parents = (s.parents[id] ?? []).map { "\"\($0)\"" }.joined(separator: ",")
            let json = try JSONValue.parse(Data(#"{"task":{"id":"\#(id)","title":"x","status":"todo"},"links":{"parents":[\#(parents)],"children":[]},"link_tasks":[]}"#.utf8))
            return try #require(KanbanTaskDetail(json: json))
        }
    }
    var taskReads: [String] { state.withLock { $0.taskReads } }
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
            $0.boards = [meta("hq", ["running": 1], name: "HQ"), meta("video-stack", ["todo": 1]), meta("old", ["done": 40])]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c"))])
            $0.data["video-stack"] = boardJSON(now: 2000, [("todo", taskJSON("t_b", status: "todo", session: "c"))])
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
        #expect(s.shown(for: ["c"]).isEmpty, "a finished card leaves the strip the moment it is done")
        #expect(s.workingSessionIds.isEmpty)
        #expect(changes == 2)
    }

    @Test func aBlockedCardLeavesAtOnceToo() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1])]
            $0.data["hq"] = boardJSON(now: 2000, [("running", taskJSON("t_a", status: "running", session: "c", run: 1900))])
        }
        let s = store(source)
        await s.pollOnce()
        #expect(s.shown(for: ["c"]).map(\.status) == ["running"])
        source.set {
            $0.boards = [meta("hq", ["blocked": 1])]
            $0.data["hq"] = boardJSON(now: 2010, [("blocked", taskJSON("t_a", status: "blocked", session: "c", block: "needs_input"))])
        }
        await s.pollOnce()
        #expect(s.shown(for: ["c"]).isEmpty)
    }

    @Test func aTodoCardNamesTheUnfinishedParentItWaitsOn() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1, "todo": 2])]
            $0.parents = ["t_child": ["t_run"], "t_late": ["t_done"]]
            $0.data["hq"] = boardJSON(now: 2000, [
                ("running", taskJSON("t_run", status: "running", session: "c", run: 1900, title: "Build it")),
                ("todo", taskJSON("t_child", status: "todo", session: "c", title: "Ship it", parents: 1)),
                ("todo", taskJSON("t_late", status: "todo", session: "c", title: "Late", parents: 1)),
                ("done", taskJSON("t_done", status: "done", session: nil, completed: 1990, title: "Done one")),
            ])
        }
        let s = store(source)
        await s.pollOnce()
        let cards = s.shown(for: ["c"])
        #expect(cards.map(\.taskId) == ["t_run", "t_child", "t_late"])
        #expect(cards.first { $0.taskId == "t_child" }?.waitingOn == "Build it")
        #expect(cards.first { $0.taskId == "t_late" }?.waitingOn == nil, "its parent is done: it just waits to start")
        #expect(source.taskReads.sorted() == ["t_child", "t_late"], "only todo cards with parents are looked up")
        #expect(s.workingSessionIds == ["c"])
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

    @Test func runTimeComesFromTheGatewayNotThisDevice() async {
        let source = FakeSource()
        source.set {
            $0.boards = [meta("hq", ["running": 1])]
            $0.data["hq"] = boardJSON(now: 5000, [("running", taskJSON("t_a", status: "running", session: "c", run: 4700))])
        }
        let s = store(source, now: { 8600 })
        await s.pollOnce()
        // The gateway says it is 5000 and the run began at 4700; this device's clock is an hour off.
        let device = 8600.0
        let line = ChatCardRules.line(s.shown(for: ["c"])[0], assigneeName: "", now: s.serverNow(device))
        #expect(line == "Running 5m")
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
