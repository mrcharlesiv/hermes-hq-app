import Foundation
import Testing
@testable import HermesWatch

// The chat kept between visits (#1149 perf): what is written, how much, and what is never written.
// Made-up gateways, sessions and messages only.

private func history(_ ids: ClosedRange<Int>, rows: Int? = nil, text: (Int) -> String = { "Message \($0)" }) -> WatchHistory {
    var history = WatchHistory()
    let messages = ids.map { WatchMessage(id: "row-\($0)", isUser: $0 % 2 == 1, text: text($0)) }
    history.takeLatest(WatchHistoryPage(messages: messages, rows: rows ?? ids.count, session: "s-1", rowIDs: Array(ids)))
    return history
}

private func snapshot(_ profile: String = "otto", gateway: String = "acct-1", ids: ClosedRange<Int> = 1...6, at: Double = 1_800_000_000,
                      text: @escaping (Int) -> String = { "Message \($0)" }) -> WatchChatSnapshot {
    WatchChatSnapshot(history(ids, text: text), gateway: gateway, profile: profile, botSession: cacheSession, now: Date(timeIntervalSince1970: at))!
}

@Suite("Watch chat snapshot") struct WatchChatSnapshotTests {
    @Test func theNewestSixtyBubblesAreKeptAndTheOffsetStaysSafe() throws {
        let kept = try #require(WatchChatSnapshot(history(1...150), gateway: "acct-1", profile: "otto", botSession: cacheSession))
        #expect(kept.messages.count == WatchChatSnapshot.maxBubbles)
        #expect(kept.messages.first?.id == "row-91" && kept.messages.last?.id == "row-150")
        // Bubbles were left out: the next older page starts no further back than what is kept, and the start is not reached.
        #expect(kept.rowsRead == 60 && !kept.reachedStart && kept.newestRow == 150)
        let restored = WatchHistory(restoring: kept)
        #expect(restored.loaded && restored.canLoadOlder && restored.messages.count == 60 && restored.newestRow == 150)
    }

    @Test func aChatThatFitsKeepsItsOffsetAndItsStart() throws {
        let kept = try #require(WatchChatSnapshot(history(1...20, rows: 20), gateway: "acct-1", profile: "otto", botSession: nil))
        #expect(kept.rowsRead == 20 && kept.reachedStart)
        // Tool rows between the bubbles count toward the offset: the gateway's own number is kept.
        var tools = WatchHistory()
        tools.takeLatest(WatchHistoryPage(messages: [WatchMessage(id: "row-9", isUser: true, text: "Hi")], rows: 35, session: "s", rowIDs: [9]))
        #expect(WatchChatSnapshot(tools, gateway: "g", profile: "p", botSession: nil)?.rowsRead == 35)
    }

    @Test func longAnswersKeepFewerBubbles() throws {
        let long = String(repeating: "word ", count: 8_000)   // 40 000 bytes
        let kept = try #require(WatchChatSnapshot(history(1...30, text: { _ in long }), gateway: "acct-1", profile: "otto", botSession: nil))
        #expect(kept.messages.count <= WatchChatSnapshot.maxTextBytes / long.utf8.count)
        #expect(kept.messages.last?.id == "row-30" && !kept.reachedStart)
    }

    @Test func nothingReadOrNothingToShowKeepsNothing() {
        #expect(WatchChatSnapshot(WatchHistory(), gateway: "g", profile: "p", botSession: nil) == nil)
        var empty = WatchHistory()
        empty.takeLatest(WatchHistoryPage(messages: [], rows: 0, session: nil))
        #expect(WatchChatSnapshot(empty, gateway: "g", profile: "p", botSession: nil) == nil)
    }

    @Test func questionsApprovalsNotesAndCommandsAreNeverKept() throws {
        #expect(WatchMessage(id: "row-1", isUser: false, text: "Hi").isCacheable)
        #expect(!WatchMessage(id: "x", isUser: false, text: "?", question: WatchQuestion(options: ["a"]), askID: "c-1").isCacheable)
        #expect(!WatchMessage(id: "x", isUser: false, text: "Run it?", approval: true, command: "rm -rf ./build").isCacheable)
        #expect(!WatchMessage(id: "note-1", isUser: false, text: "Not sent", note: true).isCacheable)
        var mixed = WatchHistory()
        mixed.takeLatest(WatchHistoryPage(messages: [
            WatchMessage(id: "row-1", isUser: false, text: "Visible", command: "secret-command --flag"),
            WatchMessage(id: "ask-1", isUser: false, text: "Pick one", question: WatchQuestion(options: ["a"]), askID: "c-1")],
            rows: 2, session: "s", rowIDs: [1]))
        let kept = try #require(WatchChatSnapshot(mixed, gateway: "acct-1", profile: "otto", botSession: nil))
        #expect(kept.messages.map(\.id) == ["row-1"])
        let json = String(decoding: try JSONEncoder().encode(kept), as: UTF8.self)
        #expect(!json.contains("secret-command") && !json.contains("acct-1"))
        #expect(kept.gateway == WatchChatCache.digest(gateway: "acct-1"))
    }

    @Test func messagesWithCardsAndAttachmentsSurviveTheTrip() throws {
        let card = WatchCard(kind: .flight, title: "AB 123", subtitle: "Example Air", detail: "08:00", trailing: "$99", label: "Flight",
                             image: URL(string: "https://example.com/a.png"))
        let message = WatchMessage(id: "row-3-cards", isUser: false, text: "", attachments: [.image("a.png"), .file("b.pdf")], cards: [card])
        let data = try JSONEncoder().encode(message)
        #expect(try JSONDecoder().decode(WatchMessage.self, from: data) == message)
    }
}

@Suite("Watch chat cache on disk") struct WatchChatCacheTests {
    @Test func oldPreviewSnapshotsAreDiscardedBeforeTheyCanAppearOffline() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        var old = snapshot(); old.version = 2
        old.messages[0].cards = [WatchCard(kind: .alert, title: "Synthetic old preview", detail: "Invented private preview")]
        await cache.save(old)
        await cache.flush()
        let fresh = WatchChatCache(folder: folder)
        #expect(await fresh.load(gateway: "acct-1", profile: "otto") == nil)
        #expect(await fresh.usage().chats == 0)
    }

    @Test func aChatIsWrittenAtomicallyUnderItsGatewayAndComesBack() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        let kept = snapshot()
        await cache.save(kept)
        await cache.flush()
        let file = folder.appendingPathComponent(WatchChatCache.digest(gateway: "acct-1")).appendingPathComponent("otto.json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(await cache.load(gateway: "acct-1", profile: "otto") == kept)
        #expect(await cache.load(gateway: "acct-2", profile: "otto") == nil)
        #expect(await cache.load(gateway: "acct-1", profile: "ivy") == nil)
        // No leftover of the atomic write.
        let files = try FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path)
        #expect(files == ["otto.json"])
    }

    @Test func theFileIsProtectedUntilTheFirstUnlock() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        await cache.save(snapshot())
        await cache.flush()
        #expect(WatchChatCache.protection == .completeUntilFirstUserAuthentication)
        let file = folder.appendingPathComponent(WatchChatCache.digest(gateway: "acct-1")).appendingPathComponent("otto.json")
        // The simulator reports no protection class at all; a device says which one.
        if let level = try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey] as? FileProtectionType {
            #expect(level == .completeUntilFirstUserAuthentication)
        }
    }

    @Test func aWriteWaitsAndManyChangesAreOneWrite() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .milliseconds(300))
        await cache.save(snapshot(ids: 1...4))
        await cache.save(snapshot(ids: 1...6))
        #expect(await cache.usage().chats == 0)
        #expect(await cache.load(gateway: "acct-1", profile: "otto")?.messages.count == 6)   // what waits is read too
        try await Task.sleep(for: .milliseconds(700))
        #expect(await cache.usage().chats == 1)
        #expect(await cache.load(gateway: "acct-1", profile: "otto")?.messages.count == 6)
    }

    @Test func atMostTwelveChatsAndTheOldestGoFirst() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        for index in 0..<15 {
            await cache.save(snapshot("bot\(index)", at: 1_800_000_000 + Double(index) * 10))
            await cache.flush()
        }
        #expect(await cache.usage().chats == 12)
        #expect(await cache.load(gateway: "acct-1", profile: "bot0") == nil)
        #expect(await cache.load(gateway: "acct-1", profile: "bot2") == nil)
        #expect(await cache.load(gateway: "acct-1", profile: "bot3") != nil)
        #expect(await cache.load(gateway: "acct-1", profile: "bot14") != nil)
    }

    @Test func atMostTheByteBudgetAndNoChatBiggerThanIt() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, maxBytes: 20_000, delay: .seconds(60))
        let words = String(repeating: "abcd ", count: 400)   // 2 000 bytes a bubble
        for index in 0..<6 {
            await cache.save(snapshot("bot\(index)", ids: 1...3, at: 1_800_000_000 + Double(index) * 10, text: { _ in words }))
            await cache.flush()
        }
        let usage = await cache.usage()
        #expect(usage.bytes <= 20_000 && usage.chats >= 1 && usage.chats < 6)
        #expect(await cache.load(gateway: "acct-1", profile: "bot5") != nil)
        let tinyFolder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: tinyFolder) }
        let tiny = WatchChatCache(folder: tinyFolder, maxBytes: 500, delay: .seconds(60))
        await tiny.save(snapshot())
        await tiny.flush()
        #expect(await tiny.usage().chats == 0)
    }

    @Test func aGatewayThatIsGoneTakesItsChatsAndNoGatewayTakesAll() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        for gateway in ["acct-1", "acct-2", "acct-3"] {
            await cache.save(snapshot(gateway: gateway))
            await cache.flush()
        }
        await cache.save(snapshot("ivy", gateway: "acct-3"))   // still waiting
        await cache.prune(keeping: ["acct-1", "acct-2"])
        #expect(await cache.load(gateway: "acct-3", profile: "otto") == nil)
        #expect(await cache.load(gateway: "acct-3", profile: "ivy") == nil)
        #expect(await cache.load(gateway: "acct-1", profile: "otto") != nil)
        await cache.remove(gateway: "acct-2")
        #expect(await cache.load(gateway: "acct-2", profile: "otto") == nil)
        #expect(await cache.usage().chats == 1)
        await cache.removeAll()
        #expect(await cache.usage().chats == 0)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    // The build before (08ad26885) kept a stored question as an "Open on iPhone" stub (`row-N-cards`). Merged with a
    // page of this build that stub would stay beside the question's own card: its snapshots are dropped instead.
    @Test func aSnapshotOfTheBuildBeforeIsDroppedSoItsQuestionStubCannotReturn() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        var old = snapshot(); old.version = 3
        old.messages.append(WatchMessage(id: "row-9-cards", isUser: false, text: "", cards: [.unsupported("Review on iPhone")]))
        await cache.save(old)
        await cache.flush()
        // What would have happened: the kept stub survives a merge with this build's page and stands beside the card.
        var merged = WatchHistory(restoring: old)
        var asking = WatchMessage(id: "row-9-ask-0", isUser: false, text: "Which trail should I plan?"); asking.asking = true
        merged.takeLatest(WatchHistoryPage(messages: old.messages.filter { $0.id != "row-9-cards" } + [asking], rows: 7, session: "s-1", rowIDs: Array(1...6) + [9]))
        #expect(merged.messages.contains { $0.id == "row-9-cards" } && merged.messages.contains { $0.id == "row-9-ask-0" })
        // What happens: the file is not one of this build's.
        let fresh = WatchChatCache(folder: folder)
        #expect(await fresh.load(gateway: "acct-1", profile: "otto") == nil)
        #expect(await fresh.usage().chats == 0 && WatchChatSnapshot.version == 4)
        // A snapshot holds the chat's stored bubbles only; what a person typed and has not sent was never in it.
        let kept = try #require(WatchChatSnapshot(history(1...6), gateway: "acct-1", profile: "otto", botSession: "s-1"))
        #expect(kept.messages.allSatisfy { $0.id.hasPrefix("row-") })
    }

    @Test func aFileThatIsNotOneOfThisBuildsIsDroppedAndAnotherProfileIsNotConfused() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        await cache.save(snapshot("a.b"))
        await cache.flush()
        #expect(await cache.load(gateway: "acct-1", profile: "a_b") == nil)   // the same file name, another profile
        let directory = folder.appendingPathComponent(WatchChatCache.digest(gateway: "acct-1"))
        try Data("{ not json".utf8).write(to: directory.appendingPathComponent("otto.json"))
        #expect(await cache.load(gateway: "acct-1", profile: "otto") == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("otto.json").path))
        var other = snapshot()
        other.version = 99
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        try encoder.encode(other).write(to: directory.appendingPathComponent("otto.json"))
        #expect(await cache.load(gateway: "acct-1", profile: "otto") == nil)
    }
}

// MARK: The live source with a kept chat (stale while revalidate)

/// The source hands the chat to the cache from a task of its own: wait until the cache has it, then write it.
private func written(_ cache: WatchChatCache) async {
    for _ in 0..<200 {
        if await cache.load(gateway: "acct-1", profile: "otto") != nil { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    await cache.flush()
}

@Suite("Watch live source with kept chats") @MainActor struct WatchKeptChatTests {
    private func seed(_ gateway: CacheStubGateway, cache: WatchChatCache?, ids: ClosedRange<Int> = 1...6) async -> LiveWatchConversationSource {
        gateway.set(cacheMessagesPath, cachePage(ids))
        let source = cacheSource(gateway, cache: cache)
        source.open("otto")
        await cacheEventually { source.history(in: "otto") != .loading }
        source.close("otto")
        return source
    }

    @Test func aChatSeenLatelyComesBackFromMemoryAtOnceAndTheNewestPageIsMergedIn() async {
        let gateway = CacheStubGateway()
        let source = await seed(gateway, cache: nil)
        #expect(source.messages(in: "otto").isEmpty)           // closed: nothing on screen
        gateway.hold(true)
        source.open("otto")
        // Before the gateway answers anything: the chat is there, not "loading".
        #expect(source.messages(in: "otto").map(\.text) == (1...6).map { "Message \($0)" })
        #expect(source.history(in: "otto") != .loading)
        // The gateway's newest page has two new rows and the same ones as before: merged, none twice, in order.
        gateway.set(cacheMessagesPath, cachePage(3...8))
        gateway.hold(false)
        await cacheEventually { source.messages(in: "otto").count == 8 }
        #expect(source.messages(in: "otto").map(\.id) == (1...8).map { "row-\($0)" })
    }

    @Test func aNewSourceReadsTheDiskWhileTheGatewayIsStillSilent() async {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        let gateway = CacheStubGateway()
        _ = await seed(gateway, cache: cache)
        await written(cache)
        // A new launch: another source, nothing in memory, a slow gateway.
        let slow = CacheStubGateway()
        slow.set(cacheMessagesPath, cachePage(2...9))
        slow.hold(true)
        let source = cacheSource(slow, cache: cache)
        source.open("otto")
        await cacheEventually { !source.messages(in: "otto").isEmpty }
        #expect(source.messages(in: "otto").map(\.id) == (1...6).map { "row-\($0)" })
        #expect(source.history(in: "otto") == .complete)
        slow.hold(false)
        await cacheEventually { source.messages(in: "otto").count == 9 }
        #expect(source.messages(in: "otto").map(\.id) == (1...9).map { "row-\($0)" })
    }

    @Test func moreNewRowsThanAPageStartTheChatAgainFromTheNewest() async {
        let gateway = CacheStubGateway()
        let source = await seed(gateway, cache: nil)
        gateway.set(cacheMessagesPath, cachePage(101...130))
        source.open("otto")
        await cacheEventually { source.messages(in: "otto").first?.id == "row-101" }
        #expect(source.messages(in: "otto").map(\.id) == (101...130).map { "row-\($0)" })
    }

    @Test func aChatWhoseBotChatChangedIsNotShownFromWhatWasKept() async {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        _ = await seed(CacheStubGateway(), cache: cache)
        await written(cache)
        let next = "20260101_090000_bb0002"
        let gateway = CacheStubGateway()
        gateway.set("/api/sessions/\(next)/messages", cachePage(201...202, session: next))
        gateway.hold(true)
        let account = cacheAccount(bots: [WatchRosterBot(profile: "otto", name: "Otto", session: next)])
        let source = cacheSource(gateway, account: account, cache: cache)
        source.open("otto")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(source.messages(in: "otto").isEmpty && source.history(in: "otto") == .loading)
        gateway.hold(false)
        await cacheEventually { source.messages(in: "otto").count == 2 }
        #expect(source.messages(in: "otto").map(\.id) == ["row-201", "row-202"])
    }

    @Test func aGatewayThatDoesNotAnswerLeavesTheKeptChatOnScreenButARefusedSessionIsSaid() async {
        let gateway = CacheStubGateway()
        let source = await seed(gateway, cache: nil)
        var failures: [WatchFailure] = []
        source.start(changed: {}, failed: { failures.append($0) })
        gateway.set(cacheMessagesPath, Data(), 503)
        source.open("otto")
        try? await Task.sleep(for: .milliseconds(150))
        #expect(failures.isEmpty)
        #expect(source.messages(in: "otto").count == 6)
        source.close("otto")
        gateway.set(cacheMessagesPath, Data(#"{"detail":"Not authenticated"}"#.utf8), 401)
        source.open("otto")
        await cacheEventually { !failures.isEmpty }
        #expect(failures == [.signInExpired])
        #expect(source.messages(in: "otto").count == 6)
    }

    @Test func aQuestionOrApprovalIsNeverKeptOnlyReadFresh() async {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        let gateway = CacheStubGateway()
        gateway.set(cacheMessagesPath, cachePage(1...4))
        gateway.set("/api/plugins/hermes-hq-push/watch/asks", Data("""
            {"ok": true, "session_id": "\(cacheSession)", "working": true, "asks": [
              {"id": "req-1", "kind": "approval", "command": "rm -rf ./build", "whole_command": true,
               "description": "recursive delete", "summary": "rm -rf", "choices": ["once", "deny"], "edit": false}]}
            """.utf8))
        let source = cacheSource(gateway, cache: cache)
        source.open("otto")
        await cacheEventually { source.messages(in: "otto").contains { $0.approval } }
        #expect(source.messages(in: "otto").contains { $0.approval })
        source.close("otto")
        await written(cache)
        let kept = await cache.load(gateway: "acct-1", profile: "otto")
        #expect(kept?.messages.count == 4)
        #expect(kept?.messages.allSatisfy { !$0.approval && $0.askID == nil && $0.command == nil } == true)
        // Reopening retains an in-memory stale review, never a cached or actionable approval.
        gateway.hold(true)
        source.open("otto")
        #expect(source.messages(in: "otto").first(where: { $0.approval })?.reviewStale == true)
    }
}
