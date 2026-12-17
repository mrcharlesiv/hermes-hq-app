import Testing
import UIKit
@testable import HermesHQNative

@Suite(.serialized)
@MainActor
struct ChatCellKindChangeTests {
    private let scope = "kind-transition-" + UUID().uuidString

    private func row(_ kind: ChatRow.Kind, id: String = "same-row", fingerprint: Int = 0) -> ChatRow {
        ChatRow(id: id, messageId: id, scope: scope, fingerprint: fingerprint,
                kind: kind, gapAbove: 6, variant: 0)
    }

    private var tool: ChatRow.Kind { .toolRun(ToolRunRow(tools: [], live: false, expanded: false)) }
    private var thread: ChatRow.Kind {
        .thread(ThreadRow(key: "t", name: "Thread", tail: nil, problem: false, inner: [],
                          tint: .accent(red: 0.2, green: 0.4, blue: 0.8)))
    }

    /// Row layouts are measured off the main thread, so a cell's words settle a beat after the update.
    /// Waits up to two seconds for the cell at `path` to read `label`; returns what it read last.
    private func settledLabel(_ screen: ChatViewController, at path: IndexPath, _ label: String) async -> String? {
        let deadline = Date().addingTimeInterval(2)
        var last: String?
        while Date() < deadline {
            screen.tableViewForTests.layoutIfNeeded()
            last = screen.tableViewForTests.cellForRow(at: path)?.accessibilityLabel
            if last == label { return last }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return last
    }

    private func host() throws -> (ChatViewController, UIWindow) {
        let session = SpyChatSession()
        session.messages = []
        let screen = ChatViewController(session: session)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = screen
        window.isHidden = false
        screen.view.layoutIfNeeded()
        return (screen, window)
    }

    /// Same stable item ID, different dequeue identifier, in both directions. The original implementation throws
    /// NSInternalInconsistencyException from UITableView.reconfigureRows rather than returning a wrong cell.
    @Test func toolToThreadAndBack() throws {
        let (screen, window) = try host()
        defer { window.isHidden = true; window.rootViewController = nil }
        screen.applyRowsForTests([row(tool)])
        let path = IndexPath(row: 0, section: 0)
        #expect(screen.tableViewForTests.cellForRow(at: path) is ChatToolCell)
        screen.applyRowsForTests([row(thread, fingerprint: 1)])
        #expect(screen.tableViewForTests.cellForRow(at: path) is ChatThreadCell)
        screen.applyRowsForTests([row(tool, fingerprint: 2)])
        #expect(screen.tableViewForTests.cellForRow(at: path) is ChatToolCell)
    }

    /// Changed indices are post-batch indices: the retained item moves as another item is inserted/deleted.
    @Test func kindChangeAlongsideStructuralUpdates() throws {
        let (screen, window) = try host()
        defer { window.isHidden = true; window.rootViewController = nil }
        screen.applyRowsForTests([row(tool)])
        screen.applyRowsForTests([row(.notice("New"), id: "inserted"), row(thread, fingerprint: 1)])
        #expect(screen.tableViewForTests.cellForRow(at: IndexPath(row: 1, section: 0)) is ChatThreadCell)
        screen.applyRowsForTests([row(tool, fingerprint: 2)])
        #expect(screen.tableViewForTests.cellForRow(at: IndexPath(row: 0, section: 0)) is ChatToolCell)
    }

    /// Cold paint before thread-media hydration uses a tool cell; attachment discovery changes the SAME
    /// folded-thread ID (|thf:) into a thread cell. Exercise the real row builder, not a hand-renamed item.
    @Test func coldFoldedThreadHydrationChangesCellKind() throws {
        let anchor = ChatMessage(id: "anchor", role: .user, parts: [.text("Fixture chat")], timestamp: nil, rowId: nil)
        let opening = ChatMessage(id: "opening", role: .user, parts: [.text("Fixture file")], timestamp: nil, rowId: nil)
        var value = ChatThread(id: "fixture-thread", startedAt: .distantPast, messages: [opening], running: false,
                               scope: scope)
        let settled = ChatMessage(id: "settled", role: .assistant, parts: [.text("Fixture reply")], timestamp: nil, rowId: nil)
        var input = ChatRowBuilder.Input(messages: [anchor, settled], isRunning: false, botName: "Hermes", expanded: [])
        input.scope = scope
        input.threads[anchor.id] = [.init(thread: value, open: false)]
        let cold = ChatRowBuilder.build(input)
        let index = try #require(cold.firstIndex { ThreadRows.isThread($0) })
        guard case .backgroundResult = cold[index].kind else { Issue.record("Expected folded tool row"); return }
        value.media.attachments[opening.id] = [.init(kind: .file, source: .gateway(path: "/fixture/notes.txt"), name: "notes.txt")]
        input.threads[anchor.id] = [.init(thread: value, open: false)]
        let hydrated = ChatRowBuilder.build(input)
        #expect(cold.map(\.id) == hydrated.map(\.id))
        guard case .thread = hydrated[index].kind else { Issue.record("Expected hydrated thread preview"); return }
        let (screen, window) = try host()
        defer { window.isHidden = true; window.rootViewController = nil }
        screen.applyRowsForTests(cold)
        let path = IndexPath(row: index, section: 0)
        #expect(screen.tableViewForTests.cellForRow(at: path) is ChatToolCell)
        screen.applyRowsForTests(hydrated)
        #expect(screen.tableViewForTests.cellForRow(at: path) is ChatThreadCell)
        screen.applyRowsForTests(cold)
        #expect(screen.tableViewForTests.cellForRow(at: path) is ChatToolCell)
    }

    /// Same reuse identifier keeps the existing cell, including the equal-height fast path.
    @Test func sameCellKindStillReconfigures() async throws {
        let (screen, window) = try host()
        defer { window.isHidden = true; window.rootViewController = nil }
        screen.applyRowsForTests([row(.notice("Before"))])
        let path = IndexPath(row: 0, section: 0)
        #expect(await settledLabel(screen, at: path, "Before") == "Before")
        let cell = try #require(screen.tableViewForTests.cellForRow(at: path))
        screen.applyRowsForTests([row(.notice("After"), fingerprint: 1)])
        #expect(screen.tableViewForTests.cellForRow(at: path) === cell)
        #expect(cell is ChatLineCell)
        #expect(await settledLabel(screen, at: path, "After") == "After")
        #expect(screen.tableViewForTests.cellForRow(at: path) === cell)
    }

    /// The new cell-kind safety check must not rebuild an ID map on every streaming delta.
    @Test func lastRowStreamingDeltaExaminesOnlyChangedIndex() async throws {
        let (screen, window) = try host()
        defer { window.isHidden = true; window.rootViewController = nil }
        var transcript = (0..<2_000).map { row(.notice("Before"), id: "row-\($0)") }
        screen.applyRowsForTests(transcript)
        transcript[1_999] = row(.notice("After"), id: "row-1999", fingerprint: 1)
        screen.applyRowsForTests(transcript)
        #expect(screen.kindComparisonIndicesForTests == [1_999])
        #expect(screen.kindLookupCountForTests == 0)
        // Row 1999 is far off screen, so its layout (and cell words) is measured lazily; check the committed row instead.
        // Same-kind rendering of new words is covered by sameCellKindStillReconfigures.
        let committed = screen.rows[1_999]
        #expect(committed.fingerprint == 1)
        guard case .notice(let words) = committed.kind else { Issue.record("Expected a notice row"); return }
        #expect(words == "After")
    }

    /// Production streaming keeps an untouched suffix out of its measured snapshot/diff work.
    @Test func streamingKindChangePreservesUnchangedSuffix() throws {
        let (screen, window) = try host()
        defer { window.isHidden = true; window.rootViewController = nil }
        var transcript = [row(tool)] + (1..<2_000).map { row(.notice("Unchanged"), id: "row-\($0)") }
        screen.applyRowsForTests(transcript)
        transcript[0] = row(thread, fingerprint: 1)
        screen.applyRowsForTests(transcript, unchangedSuffix: 1_999)
        #expect(screen.kindComparisonIndicesForTests == [0])
        #expect(screen.kindLookupCountForTests == 0)
        #expect(screen.tableViewForTests.cellForRow(at: IndexPath(row: 0, section: 0)) is ChatThreadCell)
    }
}
