import Testing
import UIKit
@testable import HermesHQNative

@MainActor @Suite(.serialized)
struct ChatFollowUpTests {
    @Test(arguments: ["redirected", "queued"])
    func acceptedFollowUpSurvivesLeavingBeforeHistoryCatchesUp(_ status: String) async throws {
        let h = try ChatHarness(ready: ["session_authority": true])
        h.setPage("24", rows: [])
        let s = h.make()
        s.keepQueue()
        defer { s.stopObserving(); s.abandonAwayDrain() }
        try #require(await h.open())
        let original = "Make a reading list"
        let extra = "Include the author"
        let prompt: JSONValue = ["role": "user", "row_id": 21, "content": .string(original)]
        for limit in ["1", "24", "120"] { h.setPage(limit, rows: [prompt]) }
        var resume = try ChatFixtures.json("perf-resume.json")["result"]?.object ?? [:]
        resume["running"] = true
        resume["inflight"] = ["user": .string(original)]
        let snapshot = JSONValue.object(resume)
        h.client.onCall { method, _ in
            switch method {
            case "session.resume", "session.activate": return snapshot
            case "prompt.submit": return ["status": "started", "admission_id": "first", "user_row_id": 21]
            case "session.redirect": return ["status": .string(status), "text": .string(extra)]
            default: return [:]
            }
        }
        s.send(original)
        try #require(await waitUntil { h.lastUser?.isPending == false })
        await h.emit([h.event("message.start", ["admission_id": "first"])])
        s.send(extra, mode: .auto)
        await s.typedSteerChain?.value
        let id = try #require(h.lastUser?.id)
        try #require(h.lastUser?.plainText == extra && h.lastUser?.isPending == false)
        s.stopObserving()
        // The app reuses this session only while it is draining off screen.
        #expect(s.drainingAway)
        s.start()
        await s.reconnectTask?.value
        s.graftInflight(snapshot)
        #expect(s.messages.filter { $0.role == .user }.map(\.plainText) == [original, extra])
        #expect(h.lastUser?.id == id)
        #expect(s.queuedMessages.isEmpty)
        s.settleFlags()
        s.stopObserving()
        #expect(!s.drainingAway)
        let key = try #require(s.cacheKey)
        let entry = try #require(h.cache.memoryEntry(key))
        let diskCopy = try TranscriptEntry.decode(entry.encoded())
        #expect(diskCopy.followUps.isEmpty)
        #expect(diskCopy.messages.allSatisfy { $0.plainText != extra })

        // A finished reply should release its listener. A new session can still
        // show the receipt while the gateway's history trails the live events.
        let reopened = h.make()
        #expect(h.lastUser?.id == id)
        reopened.replaceTranscript(with: Hydration.fold([prompt]), replaceAll: true)
        reopened.graftInflight(snapshot)
        #expect(reopened.messages.filter { $0.role == .user }.map(\.plainText) == [original, extra])
        reopened.settleFlags()
        let stored: JSONValue = ["role": "user", "row_id": 22, "content": .string(extra)]
        reopened.replaceTranscript(with: Hydration.fold([prompt, stored]), replaceAll: false)
        #expect(reopened.messages.filter { $0.role == .user }.map(\.plainText) == [original, extra])
        #expect(h.lastUser?.rowId == 22)
        reopened.saveCache()
        #expect(h.cache.memoryEntry(key)?.followUps.isEmpty == true)
        #expect(h.client.calls("prompt.submit").count == 1)
        #expect(h.client.calls("session.redirect").count == 1)
    }

    @Test func equalFollowUpsRemainTwoOnRepeatedSnapshots() throws {
        let h = try ChatHarness()
        let s = h.make()
        let snapshot: JSONValue = ["running": true, "inflight": ["user": "Suggest some books",
            "corrections": ["More", "More"]]]
        s.graftInflight(snapshot)
        s.graftInflight(snapshot)
        #expect(s.messages.filter { $0.role == .user }.map(\.plainText) == ["Suggest some books", "More", "More"])
        s.settleFlags()
    }

    @Test func foldingTheWorkLineRegroupsBothMessages() throws {
        let now = Date()
        let messages = [
            ChatMessage(id: "first", role: .user, parts: [.text("Make a reading list")], timestamp: now, rowId: 21),
            ChatMessage(id: "step", role: .assistant, parts: [.reasoning("Checking")], timestamp: now, rowId: nil),
            ChatMessage(id: "extra", role: .user, parts: [.text("Include the author")], timestamp: now, rowId: nil),
        ]
        var input = ChatRowBuilder.Input(messages: messages, isRunning: true, botName: "Ivy", expanded: [], now: now)
        input.activity.style = .bottom
        input.activity.hideSteps = true
        input.activity.folding = ["step"]
        var model = ChatRowModel()
        model.rebuildAll(input, syncMessages: 10, oldestShown: nil)
        try #require(model.allRows.contains { $0.messageId == "step" })
        input.activity.folding = []
        model.rebuildMessages(input, 1...1)
        let joined = model.allRows.reversed().filter(\.isBubble)
        try #require(joined.count == 2)
        #expect(joined[1].gapAbove == ChatMetrics.runGap)
        guard case .bubble(let first) = joined[0].kind, case .bubble(let extra) = joined[1].kind else {
            Issue.record("Expected two text bubbles")
            return
        }
        #expect(first.joinsBelow && extra.joinsAbove)
        input.activity.revealed = ["step"]
        model.rebuildMessages(input, 1...1)
        let full = ChatRowBuilder.build(input)
        #expect(model.allRows.reversed().map(\.id) == full.map(\.id))
        #expect(model.allRows.reversed().map(\.gapAbove) == full.map(\.gapAbove))
        #expect(model.allRows.reversed().map(\.variant) == full.map(\.variant))
    }

    @Test(arguments: [false, true])
    func consecutiveTextBubblesStayApartWhileThinking(folding: Bool) throws {
        let session = SpyChatSession()
        session.messages = []
        let screen = ChatViewController(session: session)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = folding ? .dark : .light
        if folding { window.traitOverrides.preferredContentSizeCategory = .extraExtraExtraLarge }
        window.rootViewController = screen
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        screen.view.layoutIfNeeded()
        let table = screen.tableViewForTests
        let style = ChatStyleCache.shared.style(for: screen.traitCollection.preferredContentSizeCategory)
        let scope = UUID().uuidString
        let now = Date()
        let first = ChatMessage(id: "first", role: .user, parts: [.text("Make a reading list for next month. What should I read?")], timestamp: now, rowId: 21)
        let step = ChatMessage(id: "thinking", role: .assistant, parts: folding ? [.reasoning("Checking")] : [], timestamp: now, rowId: nil)
        var extra = ChatMessage(id: "extra", role: .user, parts: [.text("Include the author")], timestamp: now, rowId: nil)
        var model = ChatRowModel()
        func show(_ messages: [ChatMessage], stepVisible: Bool = false, finishFold: Bool = false) {
            var input = ChatRowBuilder.Input(messages: messages, isRunning: true, botName: "Ivy", expanded: [], now: now, scope: scope)
            input.activity.style = .bottom
            input.activity.hideSteps = true
            input.activity.folding = stepVisible ? ["thinking"] : []
            if model.allRows.isEmpty {
                model.rebuildAll(input, syncMessages: 10, oldestShown: nil)
                model.reveal(10)
            } else if finishFold {
                model.rebuildMessages(input, 1...1)
            } else {
                model.rebuildNewest(input, touching: ["extra"])
            }
            for row in model.shown { _ = TextLayout.layout(row, width: table.bounds.width, style: style) }
            screen.applyRowsForTests(Array(model.shown), unchangedSuffix: model.unchangedSuffix)
            model.markShownSnapshot()
        }
        show([first, step], stepVisible: folding)
        for pending in [true, false] {
            extra.isPending = pending
            if folding && pending { show([first, step, extra], stepVisible: true) }
            show([first, step, extra], finishFold: folding && pending)
            let bubbles = table.visibleCells.compactMap { $0 as? ChatBubbleCell }
            try #require(bubbles.count == 2)
            let frames = bubbles.map { $0.contentView.convert($0.bubbleFrame, to: window) }.sorted { $0.minY < $1.minY }
            #expect(abs(frames[1].minY - frames[0].maxY - ChatMetrics.runGap) < 0.5)
        }
    }
}
