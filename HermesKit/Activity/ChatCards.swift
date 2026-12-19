// Chat cards: the Kanban cards a chat started, shown on that chat the way its helpers are.
//
// How a card finds its chat: Hermes stamps every card a chat creates with `tasks.session_id`, the stored id of that
// chat (the id the app opens it by; a card made from the board or the CLI has none). Cards a card creates inherit it.
// The Kanban REST API returns it on every task (`session_id`); it has no filter for it, so the app reads each board
// that changed and matches the id itself. Pure value rules here; `ChatCardsStore` below does the reading.

import Foundation

nonisolated struct ChatCard: Hashable, Sendable, Identifiable {
    var board: String
    var boardName: String
    var taskId: String
    var sessionId: String
    var title: String
    var status: String
    var assignee: String?
    /// When the run now going started (seconds, gateway clock).
    var runStartedAt: Double?
    var createdAt: Double?
    /// Title of the unfinished card this one waits on (a `todo` card gated by a parent); nil when it just waits to start.
    var waitingOn: String?

    var id: String { board + "/" + taskId }

    init(board: String, boardName: String, task: KanbanTask, waitingOn: String? = nil) {
        self.board = board
        self.boardName = boardName
        taskId = task.id
        sessionId = task.sessionId ?? ""
        title = task.title
        status = task.status
        assignee = task.assignee
        runStartedAt = task.currentRunStartedAt ?? task.startedAt
        createdAt = task.createdAt
        self.waitingOn = waitingOn
    }

    init(board: String, boardName: String = "", taskId: String, sessionId: String, title: String, status: String,
         assignee: String? = nil, runStartedAt: Double? = nil, createdAt: Double? = nil, waitingOn: String? = nil) {
        self.board = board; self.boardName = boardName; self.taskId = taskId; self.sessionId = sessionId
        self.title = title; self.status = status; self.assignee = assignee
        self.runStartedAt = runStartedAt; self.createdAt = createdAt; self.waitingOn = waitingOn
    }
}

/// The strip shows work that is still going and nothing else: cards that run, and cards that wait to start. A card that
/// finished or got blocked has already told the chat in its own message, so it leaves the strip at once.
nonisolated enum ChatCardRules {
    /// Statuses the strip shows. `review` is a bot checking the work, so it counts as running.
    static let shownStatuses: Set<String> = ["running", "review", "ready", "todo", "scheduled"]

    static func isRunning(_ status: String) -> Bool { status == "running" || status == "review" }

    /// A card the chat started that the strip shows. A `todo`/`scheduled` card with nobody assigned never starts on
    /// its own, so it is not work in flight.
    static func isActive(_ task: KanbanTask) -> Bool {
        guard shownStatuses.contains(task.status) else { return false }
        if task.status == "todo" || task.status == "scheduled" { return !(task.assignee ?? "").isEmpty }
        return true
    }

    /// Which tasks of a board belong in the store: stamped with a chat, and running or waiting.
    static func tracked(_ task: KanbanTask) -> Bool {
        guard let sid = task.sessionId, !sid.isEmpty else { return false }
        return isActive(task)
    }

    /// What a chat shows: running cards first (longest-running first), then the waiting ones in the order they were made.
    static func shown(_ cards: [ChatCard]) -> [ChatCard] {
        func rank(_ c: ChatCard) -> Int {
            switch c.status {
            case "running": return 0
            case "review": return 1
            case "ready": return 2
            default: return 3
            }
        }
        return cards.filter { shownStatuses.contains($0.status) }.sorted { a, b in
            let l = rank(a), r = rank(b)
            if l != r { return l < r }
            let la = a.runStartedAt ?? a.createdAt ?? 0, lb = b.runStartedAt ?? b.createdAt ?? 0
            return la == lb ? a.taskId < b.taskId : la < lb
        }
    }

    /// The chat counts as working only while a card of it runs; a card that waits is not work happening.
    static func isWorking(_ cards: [ChatCard]) -> Bool { cards.contains { isRunning($0.status) } }

    static func counts(_ cards: [ChatCard]) -> (running: Int, waiting: Int) {
        var running = 0, waiting = 0
        for c in cards where shownStatuses.contains(c.status) {
            if isRunning(c.status) { running += 1 } else { waiting += 1 }
        }
        return (running, waiting)
    }

    /// The header's value and the pill's words: "2 running · 1 waiting", "1 running", "3 waiting".
    static func value(_ cards: [ChatCard]) -> String {
        let c = counts(cards)
        var parts: [String] = []
        if c.running > 0 { parts.append("\(c.running) running") }
        if c.waiting > 0 { parts.append("\(c.waiting) waiting") }
        return parts.joined(separator: " · ")
    }

    static func pillWords(_ cards: [ChatCard]) -> String { value(cards) }

    /// A row's second line: who and how long it has run, or what it waits for.
    static func line(_ card: ChatCard, assigneeName: String, now: Double) -> String {
        var parts: [String] = []
        if isRunning(card.status) {
            if !assigneeName.isEmpty { parts.append(assigneeName) }
            let run = runTime(card.runStartedAt, now: now)
            parts.append(run.isEmpty ? "Running" : "Running \(run)")
        } else if let parent = card.waitingOn, !parent.isEmpty, card.status == "todo" {
            parts.append("Waiting on \(oneLine(parent, max: 60))")
        } else {
            parts.append("Waiting to start")
        }
        return parts.joined(separator: " · ")
    }

    /// "12s", "4m", "1h 5m".
    static func runTime(_ start: Double?, now: Double) -> String {
        guard let start, start > 0 else { return "" }
        let s = max(0, Int(now - start))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m" }
        let m = (s % 3600) / 60
        return m == 0 ? "\(s / 3600)h" : "\(s / 3600)h \(m)m"
    }

    /// Whitespace collapsed to a single line, at most `max` characters.
    static func oneLine(_ text: String, max: Int = 140) -> String {
        let line = text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
        return line.count > max ? String(line.prefix(max - 1)) + "…" : line
    }

    /// The first unfinished parent's title among a card's parents (nil when none still holds it).
    /// `status` and `title` read the parent from its board; a parent the board no longer lists is archived, so it
    /// doesn't hold anything.
    static func waitingOn(parents: [String], titles: [String: String], status: (String) -> String?) -> String? {
        for id in parents {
            guard let s = status(id), s != "done", s != "archived" else { continue }
            if let title = titles[id], !title.isEmpty { return title }
        }
        return nil
    }
}

// MARK: - Store

/// What the store reads. `KanbanAPI` is the live one.
nonisolated protocol ChatCardsSource: Sendable {
    func boards() async throws -> KanbanBoards
    func board(_ slug: String) async throws -> KanbanBoard
    /// One card with its links (the board answer has only their counts).
    func task(_ id: String, board: String) async throws -> KanbanTaskDetail
}

nonisolated struct LiveChatCardsSource: ChatCardsSource {
    let api: KanbanAPI
    func boards() async throws -> KanbanBoards { try await api.boards(timeout: 15) }
    func board(_ slug: String) async throws -> KanbanBoard { try await api.board(slug) }
    func task(_ id: String, board: String) async throws -> KanbanTaskDetail { try await api.task(id, board: board) }
}

/// Every chat's cards for one gateway: one reader for the account, kept cheap.
///  - `/boards` (counts only) is read on a short beat; a board is read in full only when its counts changed since the
///    last look, or every minute while it holds work in flight (that keeps titles and updates fresh).
///  - While a chat is on screen, the boards that hold work in flight also open the plugin's `/events` socket: any
///    event reads that board again within half a second. Without sockets the beat is the fallback.
///  - A board nobody made a card on for is never read after its first `/boards` answer says it has nothing in flight.
@MainActor
final class ChatCardsStore {
    typealias Dialer = @Sendable ([URLQueryItem]) async throws -> any KanbanEventsSocketing

    struct Timing: Sendable {
        var beatOpen: Duration = .seconds(8)
        var beatIdle: Duration = .seconds(30)
        var beatLive: Duration = .seconds(30)
        var backstop: Double = 60
        var eventCoalesce: Duration = .milliseconds(500)
        var retryBase: Duration = .seconds(2)
        var retryMax: Duration = .seconds(30)
        static let standard = Timing()
    }

    private let source: ChatCardsSource
    private let dial: Dialer?
    private let timing: Timing
    private let clock: () -> Double
    private let sleep: @Sendable (Duration) async -> Void

    /// Cards by board, as the last read of each board left them.
    private(set) var byBoard: [String: [ChatCard]] = [:]
    private var seenCounts: [String: [String: Int]?] = [:]
    private var scannedAt: [String: Double] = [:]
    private var boardNames: [String: String] = [:]
    private struct ParentLinks { var ids: [String]; var titles: [String: String] }
    private var parentLinks: [String: ParentLinks] = [:]
    /// Gateway clock minus this device's clock at the last board read.
    private(set) var clockOffset: Double = 0

    private var observers: [UUID: () -> Void] = [:]
    private var wanted = false
    private var chatsOpen = 0
    private var loop: Task<Void, Never>?
    private var wake: Task<Void, Never>?
    private var watchers: [String: Task<Void, Never>] = [:]
    private var liveBoards: Set<String> = []
    private var socketsUnsupported = false
    /// The gateway has no Kanban (404/403): nothing is read until `reset()`.
    private(set) var unavailable = false
    private var rescanning: Set<String> = []
    /// Counts how many polls ran (tests).
    private(set) var polls = 0

    init(source: ChatCardsSource, dial: Dialer? = nil, timing: Timing = .standard,
         clock: @escaping () -> Double = { Date().timeIntervalSince1970 },
         sleep: @escaping @Sendable (Duration) async -> Void = { await PowerPolls.wait($0, floor: .zero) }) {
        self.source = source
        self.dial = dial
        self.timing = timing
        self.clock = clock
        self.sleep = sleep
    }

    convenience init(client: any GatewayClient) {
        var dial: Dialer?
        if let sockets = client as? any GatewayKanbanSockets {
            dial = { @Sendable query in try await sockets.kanbanEventsSocket(query: query) }
        }
        self.init(source: LiveChatCardsSource(api: KanbanAPI(client: client)), dial: dial)
    }

    // MARK: Reading

    /// The device's guess at the gateway's clock.
    func serverNow(_ local: Double? = nil) -> Double { (local ?? clock()) + clockOffset }

    /// Every card of any of these chats (a chat can carry more than one id: its stored id, its read id), as stored.
    func cards(for ids: Set<String>) -> [ChatCard] {
        guard !ids.isEmpty else { return [] }
        return byBoard.values.flatMap { $0 }.filter { ids.contains($0.sessionId) }
    }

    /// What the chat's strip shows right now.
    func shown(for ids: Set<String>) -> [ChatCard] {
        ChatCardRules.shown(cards(for: ids))
    }

    /// Stored ids of the chats with a card in flight (the chat list's Working).
    var workingSessionIds: Set<String> {
        var out: Set<String> = []
        for (id, group) in Dictionary(grouping: byBoard.values.flatMap { $0 }, by: \.sessionId) where ChatCardRules.isWorking(group) {
            out.insert(id)
        }
        return out
    }

    /// `handler` runs on the main actor whenever any chat's cards changed.
    @discardableResult
    func addObserver(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = handler
        return id
    }

    func removeObserver(_ id: UUID) { observers[id] = nil }

    private func notify() { for handler in Array(observers.values) { handler() } }

    // MARK: Lifecycle

    /// Reads while wanted (a list or a chat is on screen and the app is active).
    func setWanted(_ on: Bool) {
        guard on != wanted, !(on && unavailable) else { return }
        wanted = on
        if on { startLoop() } else { stopLoop() }
    }

    /// A chat is on screen: sockets open for boards holding work, and the beat is faster.
    func chatOpened() {
        chatsOpen += 1
        if chatsOpen == 1 { syncWatchers(); nudge() }
    }

    func chatClosed() {
        chatsOpen = max(0, chatsOpen - 1)
        if chatsOpen == 0 { stopWatchers() }
    }

    /// Reads now rather than at the next beat.
    func nudge() {
        guard wanted else { return }
        wake?.cancel()
        wake = Task { [weak self] in await self?.pollOnce() }
    }

    func reset() {
        stopLoop()
        wanted = false
        unavailable = false
        byBoard = [:]; seenCounts = [:]; scannedAt = [:]; parentLinks = [:]
        notify()
    }

    private func startLoop() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.pollOnce()
                guard !Task.isCancelled, self.wanted else { return }
                let beat: Duration = self.chatsOpen > 0 ? (self.socketsLive ? self.timing.beatLive : self.timing.beatOpen)
                    : self.timing.beatIdle
                await self.sleep(beat)
            }
        }
    }

    private func stopLoop() {
        loop?.cancel(); loop = nil
        wake?.cancel(); wake = nil
        stopWatchers()
    }

    private var socketsLive: Bool { !liveBoards.isEmpty && liveBoards.count >= watchers.count && !watchers.isEmpty }

    // MARK: One poll

    /// `/boards`, then a full read of each board that changed.
    func pollOnce() async {
        polls += 1
        let list: KanbanBoards
        do { list = try await source.boards() } catch {
            if let status = PagesREST.status(error), status == 404 || status == 403 {
                // No Kanban on this gateway: stop asking until the app reconnects.
                unavailable = true
                stopLoop()
            }
            return
        }
        let now = clock()
        var changed = false
        let slugs = Set(list.boards.map(\.slug))
        for gone in byBoard.keys where !slugs.contains(gone) { byBoard[gone] = nil; seenCounts[gone] = nil; changed = true }
        for meta in list.boards {
            boardNames[meta.slug] = KanbanModel.boardTitle(slug: meta.slug, name: meta.name)
            if shouldRead(meta, now: now), await read(meta.slug) { changed = true }
            seenCounts[meta.slug] = .some(meta.counts)
        }
        if changed { notify() }
        if wanted { syncWatchers() }
    }

    private func shouldRead(_ meta: KanbanBoardMeta, now: Double) -> Bool {
        guard let counts = meta.counts else { return true }          // no counts from this gateway: read every beat
        let inFlight = counts.filter { ChatCardRules.shownStatuses.contains($0.key) && $0.value > 0 }.isEmpty == false
        if let seen = seenCounts[meta.slug] {
            if seen != counts { return true }
            let holds = byBoard[meta.slug]?.contains { ChatCardRules.shownStatuses.contains($0.status) } == true
            return holds && now - (scannedAt[meta.slug] ?? 0) >= timing.backstop
        }
        return inFlight                                              // first look: only a board with work in flight
    }

    /// Reads one board in full. True when its cards changed.
    @discardableResult
    private func read(_ slug: String) async -> Bool {
        guard let board = try? await source.board(slug) else { return false }
        let now = clock()
        if let remote = board.serverNow { clockOffset = remote - now }
        let name = boardNames[slug] ?? KanbanModel.boardTitle(slug: slug, name: nil)
        var cards: [ChatCard] = []
        for task in board.allTasks where ChatCardRules.tracked(task) {
            let waiting = task.status == "todo" && (task.parentCount ?? 0) > 0 ? await waitingOn(task, board: slug, in: board) : nil
            cards.append(ChatCard(board: slug, boardName: name, task: task, waitingOn: waiting))
        }
        scannedAt[slug] = now
        guard cards != (byBoard[slug] ?? []) else { return false }
        byBoard[slug] = cards.isEmpty ? nil : cards
        return true
    }

    /// Which unfinished parent holds a `todo` card. The board answer has only the number of parents, so the links are
    /// read once per card (they don't change while it waits) and each parent's state comes from the board itself.
    private func waitingOn(_ task: KanbanTask, board slug: String, in board: KanbanBoard) async -> String? {
        let key = slug + "/" + task.id
        var links = parentLinks[key]
        if links == nil, let detail = try? await source.task(task.id, board: slug) {
            links = ParentLinks(ids: detail.parents, titles: detail.linkTitles)
            parentLinks[key] = links
        }
        guard let links else { return nil }
        var titles = links.titles
        for id in links.ids where (titles[id] ?? "").isEmpty { titles[id] = board.task(id)?.title }
        return ChatCardRules.waitingOn(parents: links.ids, titles: titles) { board.task($0)?.status }
    }

    // MARK: Sockets

    private func syncWatchers() {
        guard chatsOpen > 0, dial != nil, !socketsUnsupported else { return }
        let want = Set(byBoard.filter { $0.value.contains { ChatCardRules.shownStatuses.contains($0.status) } }.keys)
        for (slug, task) in watchers where !want.contains(slug) { task.cancel(); watchers[slug] = nil; liveBoards.remove(slug) }
        for slug in want where watchers[slug] == nil {
            watchers[slug] = Task { [weak self] in await self?.watch(slug) }
        }
    }

    private func stopWatchers() {
        for task in watchers.values { task.cancel() }
        watchers = [:]
        liveBoards = []
    }

    private func watch(_ slug: String) async {
        guard let dial else { return }
        var failures = 0
        var cursor: Int?
        while !Task.isCancelled, chatsOpen > 0, !socketsUnsupported {
            var opened: (any KanbanEventsSocketing)?
            var sawFrame = false
            do {
                let socket = try await dial(KanbanEventsWire.query(board: slug, since: cursor))
                opened = socket
                while !Task.isCancelled, chatsOpen > 0 {
                    let text = try await socket.receive()
                    guard let frame = KanbanEventsWire.parse(text) else { continue }
                    if !sawFrame { sawFrame = true; liveBoards.insert(slug) }
                    failures = 0
                    if let c = frame.cursor { cursor = max(cursor ?? c, c) }
                    if !frame.events.isEmpty { scheduleRescan(slug) }
                }
            } catch {}
            let code = opened?.closeCode, refused = opened?.refusedStatus
            opened?.close()
            liveBoards.remove(slug)
            guard !Task.isCancelled else { return }
            if KanbanEventsWire.ending(code: code, refused: refused) == .unsupported {
                socketsUnsupported = true
                stopWatchers()
                return
            }
            failures += 1
            let factor = 1 << min(failures - 1, 5)
            await sleep(min(timing.retryBase * factor, timing.retryMax))
        }
        liveBoards.remove(slug)
    }

    private func scheduleRescan(_ slug: String) {
        guard !rescanning.contains(slug) else { return }
        rescanning.insert(slug)
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.timing.eventCoalesce)
            self.rescanning.remove(slug)
            if await self.read(slug) { self.notify() }
            if self.wanted { self.syncWatchers() }
        }
    }
}
