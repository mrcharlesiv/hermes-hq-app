#if DEBUG
import Foundation

/// [mac-layout] `-HQDemoHelpers YES` (with -HQDemoRealChat): the demo chat has three helpers this turn (one running,
/// one done, one failed), so the shelf's Subagents card and the Mac inspector's Helpers tab can be looked at without a
/// gateway. Steer and Stop do nothing here (no store).
/// [chat-cards] `-HQDemoChatCards YES` (with -HQDemoRealChat): the demo chat started four Kanban cards, two running, one
/// waiting on another card and one waiting to start. `-HQDemoHelpers YES` is the helpers card; either flag alone shows only its own.
@MainActor protocol DemoChatCardsProviding: AnyObject {
    var cardsStore: ChatCardsStore { get }
    var cardIds: Set<String> { get }
}

/// What the demo gateway answers for Kanban: one board with four cards of the chat `demo-chat` (two running, one waiting
/// on another card, one waiting to start) and one finished card, which the strip must not show. Times are relative to now.
private struct DemoCardsSource: ChatCardsSource {
    func boards() async throws -> KanbanBoards {
        KanbanBoards(boards: [KanbanBoardMeta(slug: "hq", name: "Hermes HQ", total: 5, isCurrent: true,
                                              counts: ["running": 2, "todo": 2, "done": 1])], current: "hq")
    }

    func board(_ slug: String) async throws -> KanbanBoard {
        let now = Date().timeIntervalSince1970
        func task(_ id: String, _ title: String, _ status: String, assignee: String, run: Double? = nil, parents: Int = 0) -> KanbanTask {
            var t = KanbanTask(id: id, title: title, status: status)
            t.assignee = assignee; t.sessionId = "demo-chat"
            t.currentRunStartedAt = run; t.startedAt = run; t.createdAt = now - 600; t.parentCount = parents
            return t
        }
        let tasks = [
            task("t_demo1", "Build the upload retry fix", "running", assignee: "Otto", run: now - 254),
            task("t_demo2", "Check the price page for broken links", "running", assignee: "Wren", run: now - 71),
            task("t_demo3", "Write the release notes", "todo", assignee: "Ivy", parents: 1),
            task("t_demo4", "Summarise yesterday's crash reports", "ready", assignee: "Juno"),
            task("t_demo5", "Pick the price page layout", "done", assignee: "Wren"),
        ]
        var byStatus: [String: [KanbanTask]] = [:]
        for t in tasks { byStatus[t.status, default: []].append(t) }
        return KanbanBoard(columns: byStatus.map { KanbanColumn(name: $0.key, tasks: $0.value) }, serverNow: now)
    }

    func task(_ id: String, board: String) async throws -> KanbanTaskDetail {
        let json = try JSONValue.parse(Data(#"{"task":{"id":"\#(id)","title":"x","status":"todo"},"links":{"parents":["t_demo1"],"children":[]},"link_tasks":[{"id":"t_demo1","title":"Build the upload retry fix"}]}"#.utf8))
        guard let detail = KanbanTaskDetail(json: json) else { throw GatewayFailure.connectionChanged }
        return detail
    }
}

final class DemoHelpersSession: FakeChatSession, ChatActivityProviding, DemoChatCardsProviding {
    private static var demoStore: ChatCardsStore?
    var cardsStore: ChatCardsStore {
        if let store = Self.demoStore { return store }
        let store = ChatCardsStore(source: DemoCardsSource(), timing: .init(beatOpen: .seconds(4), backstop: 3))
        store.setWanted(true)
        Self.demoStore = store
        return store
    }
    var cardIds: Set<String> { UserDefaults.standard.bool(forKey: "HQDemoChatCards") ? ["demo-chat"] : [] }

    var onActivityChange: (() -> Void)?
    var liveStep: ToolLine? { nil }
    var statusIsWorking: Bool { true }
    func sendHidden(_ text: String, display: String?) {}
    var providerWait: String? { nil }
    var displayFlags: DisplayFlags { DisplayFlags() }
    func reasoningSeconds(messageId: String) -> [Int: Double] { [:] }
    var activityStore: ActivityStore? { nil }
    var activityRuntimeId: String? { nil }
    func setActivityVisible(_ visible: Bool, openSubagent: String?) {}
    var hiddenTurnAnchor: String? { nil }
    var revealedSteps: Set<String> = []

    let activity: ChatActivity = {
        let now = Date().timeIntervalSince1970
        func step(_ ago: Double, _ kind: SubagentStreamEntry.Kind, _ text: String, error: Bool = false) -> SubagentStreamEntry {
            SubagentStreamEntry(at: now - ago, isError: error, kind: kind, text: text)
        }
        var a = ChatActivity()
        a.nativeSubagentEvents = true
        a.subagents = !UserDefaults.standard.bool(forKey: "HQDemoHelpers") ? [] : [
            SubagentProgress(id: "sa-1", goal: "Read the upload tests and find why the flaky one fails", model: "claude-sonnet-4-5",
                             status: .running, taskCount: 3, taskIndex: 0, startedAt: now - 74, updatedAt: now - 2, toolCount: 6,
                             filesRead: ["Tests/UploadTests.swift", "App/Upload/Uploader.swift"],
                             stream: [step(70, .thinking, "Looking at the test's timers"), step(52, .tool, "read_file Tests/UploadTests.swift"),
                                      step(30, .tool, "search_files \"waitForExpectations\""), step(4, .tool, "terminal swift test --filter Upload")],
                             currentTool: "terminal"),
            SubagentProgress(id: "sa-2", goal: "Summarise yesterday's crash reports", model: "claude-haiku-4-5",
                             status: .completed, taskCount: 3, taskIndex: 1, startedAt: now - 140, updatedAt: now - 40,
                             durationSeconds: 61, toolCount: 3, filesRead: ["logs/crashes-2026-11-02.json"],
                             stream: [step(130, .tool, "read_file logs/crashes-2026-11-02.json"), step(45, .summary, "Two crashes, both in the photo viewer")],
                             summary: "Two crashes, both in the photo viewer's zoom (build 713). Same stack: a weak reference read after the sheet closed."),
            SubagentProgress(id: "sa-3", goal: "Check the price page for broken links", model: "claude-haiku-4-5",
                             status: .failed, taskCount: 3, taskIndex: 2, startedAt: now - 120, updatedAt: now - 90,
                             durationSeconds: 28, toolCount: 1,
                             stream: [step(110, .tool, "web_fetch https://example.com/pricing"), step(92, .progress, "The site didn't answer", error: true)],
                             summary: "The site didn't answer (timed out after 25 s)."),
        ]
        return a
    }()
}
#endif
