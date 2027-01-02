import Foundation
import Testing
@testable import HermesWatch

// The open chat's reads cost almost nothing while nothing changes (#1149 perf A): one row looked at, nothing parsed,
// nothing redrawn, nothing asked in the background, no sign-in check at start. Made-up gateways and text only.

nonisolated private let session = "20260101_090000_aa0001"
nonisolated private let messagesPath = "/api/sessions/\(session)/messages"
nonisolated private let servePath = "/api/plugins/hermes-hq-push/serve/working"
nonisolated private let sessionsPath = "/api/plugins/hermes-hq-push/sessions/working"

private func account() -> WatchAccount {
    WatchAccount(id: "acct-1", label: "Studio", url: "https://hermes.example.com",
                 cookies: [.init(name: "hermes_session_at", value: "cookie-1", domain: "hermes.example.com", path: "/")],
                 bots: [.init(profile: "otto", name: "Otto", session: session)])
}

nonisolated private func page(_ rows: [[String: Any]]) -> Data {
    try! JSONSerialization.data(withJSONObject: ["session_id": session, "messages": rows,
                                                 "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": rows.count]])
}

nonisolated private func row(_ id: Int, _ role: String, _ text: String) -> [String: Any] { ["id": id, "role": role, "content": text] }

/// Answers by path; a page request honours `limit` (the newest rows), and every request is kept.
nonisolated private final class Gateway: @unchecked Sendable {
    struct Call: Equatable { var path: String; var query: String }
    private let lock = NSLock()
    private var rows: [[String: Any]] = []
    private var routes: [String: (Data, Int)] = [:]
    private var log: [Call] = []

    func setRows(_ rows: [[String: Any]]) { lock.withLock { self.rows = rows } }
    func set(_ path: String, _ body: String, _ status: Int = 200) { lock.withLock { routes[path] = (Data(body.utf8), status) } }
    var calls: [Call] { lock.withLock { log } }
    func count(_ path: String) -> Int { calls.filter { $0.path == path }.count }
    func pages(limit: Int) -> Int { calls.filter { $0.path == messagesPath && $0.query.contains("limit=\(limit)&") }.count }

    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            let path = request.url?.path ?? ""
            let query = request.url?.query ?? ""
            return self.lock.withLock {
                self.log.append(Call(path: path, query: query))
                if path == messagesPath {
                    let limit = query.components(separatedBy: "&").first { $0.hasPrefix("limit=") }.flatMap { Int($0.dropFirst(6)) } ?? 30
                    return (page(Array(self.rows.suffix(limit))), 200)
                }
                if let answer = self.routes[path] { return (answer.0, answer.1) }
                return (Data(#"{"detail":"Not Found"}"#.utf8), 404)
            }
        }
    }
}

@MainActor private final class Counter { var value = 0 }

@MainActor private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<300 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

@MainActor private final class Relay: WatchRelay {
    var sent = 0
    func send(_ message: WatchRelayMessage) async throws { sent += 1 }
}

@MainActor private func source(_ gateway: Gateway, changes: Counter? = nil, active: Bool = true) -> LiveWatchConversationSource {
    let source = LiveWatchConversationSource(account: account(), relay: Relay(), fetch: gateway.fetch)
    source.idleRefresh = .milliseconds(15)
    source.asksIdle = .seconds(60)
    source.pollInterval = .milliseconds(15)
    source.askInterval = .milliseconds(15)
    source.isActive = { active }
    source.start(changed: { changes?.value += 1 }, failed: { _ in })
    return source
}

@MainActor @Suite("Watch live source: cheap reads") struct WatchPollingTests {
    private let rows = [row(1, "user", "Plan a walk."), row(2, "assistant", "Take the ridge path.")]

    @Test func aTickThatFindsNothingNewParsesNothingAndRedrawsNothing() async throws {
        let gateway = Gateway()
        gateway.setRows(rows)
        let changes = Counter()
        let source = source(gateway, changes: changes)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        let redraws = changes.value
        #expect(gateway.pages(limit: 30) == 1)
        // Several ticks go by: each looks at the newest row alone.
        await eventually { gateway.pages(limit: 1) >= 4 }
        #expect(gateway.pages(limit: 1) >= 4)
        #expect(gateway.pages(limit: 30) == 1)
        #expect(changes.value == redraws)
        #expect(source.messages(in: "otto").map(\.text) == ["Plan a walk.", "Take the ridge path."])
    }

    @Test func aNewRowBringsTheWholePageAndOneRedraw() async {
        let gateway = Gateway()
        gateway.setRows(rows)
        let changes = Counter()
        let source = source(gateway, changes: changes)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        await eventually { gateway.pages(limit: 1) >= 1 }
        let redraws = changes.value
        gateway.setRows(rows + [row(3, "assistant", "And bring water.")])
        await eventually { source.messages(in: "otto").count == 3 }
        #expect(source.messages(in: "otto").last?.text == "And bring water.")
        #expect(gateway.pages(limit: 30) == 2)
        #expect(changes.value == redraws + 1)
    }

    @Test func aGrowingAnswerIsSeenWithoutANewRow() async {
        let gateway = Gateway()
        gateway.setRows(rows)
        let source = source(gateway)
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        gateway.setRows([rows[0], row(2, "assistant", "Take the ridge path, then the lake.")])
        await eventually { source.messages(in: "otto").last?.text == "Take the ridge path, then the lake." }
        #expect(source.messages(in: "otto").last?.text == "Take the ridge path, then the lake.")
    }

    @Test func aPageThatChangedNothingSaysSo() throws {
        var history = WatchHistory()
        let first = try WatchWire.page(page(rows))
        let firstRead = history.takeLatest(first)
        let again = history.takeLatest(first)
        #expect(firstRead)
        #expect(!again)
        let more = try WatchWire.page(page(rows + [row(3, "user", "Thanks.")]))
        let grown = history.takeLatest(more)
        #expect(grown)
        #expect(WatchWire.signature(page(rows)) == WatchWire.signature(page(rows)))
        #expect(WatchWire.signature(page(rows)) != WatchWire.signature(page(rows + [row(3, "user", "Thanks.")])))
        // The same newest row is the same fingerprint whatever else the answer says.
        #expect(WatchWire.signature(page(rows), last: 1) == WatchWire.signature(page([rows[1]]), last: 1))
    }

    @Test func aPageIsParsedOffTheMainThread() async {
        let gateway = Gateway()
        gateway.setRows(rows)
        let source = source(gateway)
        let threads = ThreadLog()
        source.parsePage = { data in
            threads.add(Thread.isMainThread)
            return try WatchWire.read(data)
        }
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        source.loadOlder(in: "otto")
        gateway.setRows(rows + [row(3, "user", "More.")])
        await eventually { source.messages(in: "otto").count == 3 }
        #expect(threads.all.count >= 2)
        #expect(!threads.all.contains(true))
    }

    @Test func nothingIsAskedWhileTheAppIsNotOnScreen() async throws {
        let gateway = Gateway()
        gateway.setRows(rows)
        gateway.set("/api/plugins/hermes-hq-push/watch/asks", #"{"asks":[],"working":false}"#)
        let active = Counter()   // 0: in the background
        let source = LiveWatchConversationSource(account: account(), relay: Relay(), fetch: gateway.fetch)
        source.idleRefresh = .milliseconds(15)
        source.asksIdle = .milliseconds(15)
        source.askInterval = .milliseconds(15)
        source.isActive = { active.value == 1 }
        source.start(changed: {}, failed: { _ in })
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }   // opening is the person's own doing
        let before = gateway.calls.count
        try await Task.sleep(for: .milliseconds(250))
        #expect(gateway.calls.count == before)
        active.value = 1
        await eventually { gateway.pages(limit: 1) >= 1 && gateway.count("/api/plugins/hermes-hq-push/watch/asks") >= 2 }
        #expect(gateway.pages(limit: 1) >= 1)
        #expect(gateway.count("/api/plugins/hermes-hq-push/watch/asks") >= 2)
    }

    @Test func startingReadsOnlyAsksAndTryAgainChecksTheSignIn() async {
        let gateway = Gateway()
        gateway.set("/api/auth/me", #"{"user":"me"}"#)
        let source = source(gateway)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(gateway.calls.allSatisfy { $0.path == WatchAsksWire.path })
        #expect(gateway.count(WatchAsksWire.path) == 1)
        #expect(await source.reconnect())
        #expect(gateway.count("/api/auth/me") == 1)
    }

    @Test func oneWorkingRouteIsAskedAndTheOtherOnlyWhereTheFirstHasNone() async throws {
        let gateway = Gateway()
        gateway.setRows(rows)
        gateway.set(sessionsPath, #"{"sessions":[{"profile":"otto","id":"\#(session)"}]}"#)   // serve/working: 404
        let relay = Relay()
        let source = LiveWatchConversationSource(account: account(), relay: relay, fetch: gateway.fetch)
        source.idleRefresh = .seconds(60)
        source.pollInterval = .milliseconds(15)
        source.isActive = { true }
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        var yielded: [String] = []
        let reading = Task { @MainActor in
            for try await text in source.reply(to: "Next?", in: "otto") { yielded.append(text) }
        }
        await eventually { relay.sent == 1 }
        gateway.setRows(rows + [row(3, "user", "Next?"), row(4, "assistant", "Lunch.")])
        await eventually { yielded == ["Lunch."] }
        await eventually { gateway.count(sessionsPath) >= 4 }
        #expect(gateway.count(servePath) == 1)           // no route: asked once, not again
        #expect(gateway.count(sessionsPath) >= 4)
        gateway.set(sessionsPath, #"{"sessions":[]}"#)
        _ = try await reading.value
        #expect(yielded == ["Lunch."])
    }

    @Test func theTurnStateComesFromTheQuestionsReadWhenItIsFresh() async throws {
        let gateway = Gateway()
        gateway.setRows(rows)
        gateway.set("/api/plugins/hermes-hq-push/watch/asks", #"{"asks":[],"working":true}"#)
        let relay = Relay()
        let source = LiveWatchConversationSource(account: account(), relay: relay, fetch: gateway.fetch)
        source.idleRefresh = .seconds(60)
        source.pollInterval = .milliseconds(15)
        source.askInterval = .milliseconds(30)
        source.isActive = { true }
        source.open("otto")
        await eventually { source.history(in: "otto") != .loading }
        var yielded: [String] = []
        let reading = Task { @MainActor in
            for try await text in source.reply(to: "Next?", in: "otto") { yielded.append(text) }
        }
        await eventually { relay.sent == 1 }
        gateway.setRows(rows + [row(3, "user", "Next?"), row(4, "assistant", "Lunch.")])
        await eventually { yielded == ["Lunch."] }
        // Several ticks while the turn runs: the questions' read says so, the ledgers are asked at most while it is not fresh.
        try await Task.sleep(for: .milliseconds(200))
        let ledgerAsks = gateway.count(servePath) + gateway.count(sessionsPath)
        try await Task.sleep(for: .milliseconds(200))
        #expect(gateway.count(servePath) + gateway.count(sessionsPath) == ledgerAsks)
        gateway.set("/api/plugins/hermes-hq-push/watch/asks", #"{"asks":[],"working":false}"#)
        _ = try await reading.value
        #expect(yielded == ["Lunch."])
    }
}

nonisolated private final class ThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Bool] = []
    func add(_ onMain: Bool) { lock.withLock { values.append(onMain) } }
    var all: [Bool] { lock.withLock { values } }
}

@MainActor @Suite("Watch rich text: only what a bubble shows is styled") struct WatchRichLazyStyleTests {
    @Test func aLongMessageStylesOnlyItsShownBlocksUntilTheSheetReadsTheRest() {
        let markdown = WatchDemoHeavy.answer(8)
        let start = WatchPerf.value(.inline)
        let document = WatchRichDocument(markdown: markdown)
        let atParse = WatchPerf.value(.inline) - start
        #expect(document.hasMore)
        #expect(document.styledCount == document.shown)
        #expect(document.shown < document.blocks.count)
        // The sheet reads every block: the rest are styled then, once.
        let count = document.blocks.count
        for index in 0..<count { _ = document.blocks[index] }
        let afterSheet = WatchPerf.value(.inline) - start
        #expect(document.styledCount == count)
        #expect(afterSheet > atParse)
        for index in 0..<count { _ = document.blocks[index] }
        #expect(WatchPerf.value(.inline) - start == afterSheet)
    }

    @Test func aLazilyStyledBlockIsTheSameAsAnEagerOne() {
        let markdown = "# Plan\n\nA **bold** word.\n\n- one\n- two\n\n> quoted"
        let lazy = WatchRichDocument(markdown: markdown)
        let blocks = WatchRichText.blocks(markdown)
        #expect(lazy.blocks.count == blocks.count)
        guard case .paragraph(let text, _) = lazy.blocks[1] else { Issue.record("a paragraph"); return }
        #expect(String(text.characters) == "A bold word.")
    }

    @Test func closingAChatKeepsItsParsedMessages() {
        let store = WatchStore(source: DemoWatchConversationSource(), appState: .bots)
        let id = "keep-after-close", text = "# Kept\n\nStill parsed."
        _ = WatchRichCache.shared.document(id: id, text: text)
        store.open("atlas")
        store.close("atlas")
        #expect(WatchRichCache.shared.cached(id: id, text: text) != nil)
    }

    @Test func wordsWithoutMarkdownSkipTheMarkdownParserAndComeOutTheSame() {
        let plain = ["Gate 4", "07:00 – 19:00", "Dogs on lead (free)", "  padded  ", "Two\nlines", "50% off, 3 + 4 = 7", "tag #12",
                     "Read https://example.com/a. Then stop."]
        let before = WatchPerf.value(.inline)
        for text in plain {
            let fast = WatchInline.attributed(text)
            var slow = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
            WatchInline.linkify(&slow)
            #expect(fast == slow)
        }
        #expect(WatchPerf.value(.inline) == before)
        // Anything that can be Markdown still goes through the parser.
        _ = WatchInline.attributed("A **bold** word")
        _ = WatchInline.attributed("snake_case and a [link](https://example.com)")
        #expect(WatchPerf.value(.inline) == before + 2)
    }
}
