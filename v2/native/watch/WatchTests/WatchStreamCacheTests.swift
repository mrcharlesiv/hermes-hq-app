import Foundation
import Testing
@testable import HermesWatch

// Where the kept chats (cache, handoff in place, prefetch) meet the streamed reply (Watch API v1) (#1149 perf).
// Made-up gateways, sessions and messages only.

private let v1 = "/api/plugins/hermes-hq-push/watch/v1"
private let capsJSON = #"{"ok":true,"api":1,"plugin":"0.9.112","authority":true,"features":{"send":true,"steer":true,"events_poll":true,"events_sse":true,"approvals":true,"questions":true},"limits":{"wait_max":25.0}}"#
private let partial = "Words that are still arriving"

nonisolated private let started = "id: e1:1\nevent: turn.started\ndata: {\"seq\":1,\"type\":\"turn.started\",\"admission_id\":\"a1\"}\n\n"
nonisolated private let words = "id: e1:2\nevent: delta\ndata: {\"seq\":2,\"type\":\"delta\",\"text\":\"Words that are still arriving\"}\n\n"
nonisolated private let finished = "id: e1:3\nevent: turn.done\ndata: {\"seq\":3,\"type\":\"turn.done\",\"admission_id\":\"a1\",\"status\":\"complete\",\"text\":\"\"}\n\n"

/// An event stream that says a few words and stays open; counts the streams opened and the ones closed.
nonisolated private final class OpenStream: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = 0
    private var closed = 0
    var opens: Int { lock.withLock { opened } }
    var closes: Int { lock.withLock { closed } }
    /// After the words, a `turn.done` when `finish` is set.
    private var done = false
    func finish() { lock.withLock { done = true } }

    var transport: WatchEventsTransport {
        WatchEventsTransport(open: { _ in
            self.lock.withLock { self.opened += 1 }
            let body = AsyncThrowingStream<Data, Error> { continuation in
                let task = Task {
                    for chunk in [": cursor e1:0\n\n", started, words] {
                        continuation.yield(Data(chunk.utf8))
                    }
                    while !Task.isCancelled, !self.lock.withLock({ self.done }) { try? await Task.sleep(for: .milliseconds(5)) }
                    if !Task.isCancelled { continuation.yield(Data(finished.utf8)) }
                    try? await Task.sleep(for: .seconds(30))
                    continuation.finish()
                }
                continuation.onTermination = { _ in task.cancel(); self.lock.withLock { self.closed += 1 } }
            }
            return .init(status: 200, contentType: "text/event-stream", chunks: body)
        }, poll: { _ in throw URLError(.cannotConnectToHost) })
    }
}

@MainActor private func v1Gateway(rows: ClosedRange<Int> = 1...4) -> CacheStubGateway {
    let gateway = CacheStubGateway()
    gateway.set(v1 + "/capabilities", Data(capsJSON.utf8))
    gateway.set(v1 + "/sessions/\(cacheSession)/messages", Data(#"{"ok":true,"status":"queued","admission_id":"a1","cursor":"e1:0"}"#.utf8), 202)
    gateway.set(v1 + "/sessions/\(cacheSession)/state", Data(#"{"ok":true,"working":true,"cursor":"e1:0"}"#.utf8))
    gateway.set(cacheMessagesPath, cachePage(rows))
    return gateway
}

@MainActor private func streamSource(_ gateway: CacheStubGateway, _ events: OpenStream, account: WatchAccount = cacheAccount(),
                                     cache: WatchChatCache? = nil) -> LiveWatchConversationSource {
    let source = cacheSource(gateway, account: account, cache: cache)
    source.stream.capabilities = WatchCapabilityCache()
    source.stream.transport = events.transport
    source.stream.flushInterval = .milliseconds(20)
    source.stream.commitInterval = .milliseconds(60)
    source.stream.sendRetryDelay = .milliseconds(5)
    source.stream.storedRetryDelay = .milliseconds(5)
    source.stream.retryDelay = .milliseconds(5)
    source.stream.activityCheck = .milliseconds(20)
    source.stream.pollPace = .zero
    source.start(changed: {}, failed: { _ in })
    return source
}

/// Opens the chat, sends, and follows the reply in the background until it says words.
@MainActor private func streaming(_ source: LiveWatchConversationSource) async -> Task<Void, Never> {
    source.open("otto")
    await cacheEventually { source.history(in: "otto") != .loading }
    source.send("What next?", in: "otto")
    let task = Task { @MainActor in
        do { for try await _ in source.reply(to: "What next?", in: "otto") {} } catch {}
    }
    await cacheEventually { source.stream.cancelCurrent != nil }
    return task
}

@Suite("Watch kept chats and streamed replies") @MainActor struct WatchStreamCacheTests {
    @Test func aMessageNeverWritesItsLiveTail() throws {
        var message = WatchMessage(id: "row-9", isUser: false, text: "Settled")
        message.liveTail = "words after"
        let json = try JSONEncoder().encode(message)
        #expect(!String(decoding: json, as: UTF8.self).contains("liveTail"))
        #expect(!String(decoding: json, as: UTF8.self).contains("words after"))
        let back = try JSONDecoder().decode(WatchMessage.self, from: json)
        #expect(back.liveTail == nil)
        #expect(back.text == "Settled")
    }

    @Test func aChatLeftMidStreamIsKeptWithoutTheBubbleThatIsStillArriving() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        let gateway = v1Gateway()
        let events = OpenStream()
        let source = streamSource(gateway, events, cache: cache)
        let task = await streaming(source)
        #expect(source.stream.messages.isEmpty)
        source.close("otto")   // the chat is kept as it leaves
        await cache.flush()
        task.cancel()
        let kept = await cache.load(gateway: "acct-1", profile: "otto")
        #expect(kept?.messages.map(\.text) == ["Message 1", "Message 2", "Message 3", "Message 4"])
        #expect(kept?.messages.allSatisfy { $0.liveTail == nil } == true)
        let files = try FileManager.default.subpathsOfDirectory(atPath: folder.path).map { folder.appendingPathComponent($0) }
        for file in files where !((try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? true) {
            #expect(!String(decoding: try Data(contentsOf: file), as: UTF8.self).contains(partial))
        }
        #expect(source.stream.messages.isEmpty)   // and the stream went with the chat
        await cacheEventually { events.closes >= 1 }
        #expect(events.closes >= 1)
    }

    @Test func afterTheTurnTheCacheHoldsTheStoredAnswerOnceAndNothingLive() async throws {
        let folder = cacheFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = WatchChatCache(folder: folder, delay: .seconds(60))
        let gateway = v1Gateway()
        let events = OpenStream()
        let source = streamSource(gateway, events, cache: cache)
        let task = await streaming(source)
        // The gateway stores the turn (the person's message and the answer), then the stream says it is done.
        gateway.set(cacheMessagesPath, cachePage(1...6))
        events.finish()
        await task.value
        await cacheEventually { source.stream.messages.isEmpty }
        await cache.flush()
        let kept = await cache.load(gateway: "acct-1", profile: "otto")
        let ids = kept?.messages.map(\.id) ?? []
        #expect(Set(ids).count == ids.count)
        #expect(kept?.messages.map(\.text) == (1...6).map { "Message \($0)" })
        #expect(kept?.messages.allSatisfy { $0.liveTail == nil } == true)
        // On screen, the answer is there once as well (the watch's own echo of the sent words is a different row).
        #expect(source.messages(in: "otto").filter { $0.text == "Message 6" }.count == 1)
        #expect(source.stream.messages.isEmpty)
    }

    @Test func aHandoffOfTheSameGatewayLeavesTheStreamOpen() async {
        let gateway = v1Gateway()
        let events = OpenStream()
        let source = streamSource(gateway, events)
        let task = await streaming(source)
        let before = source.stream.messages
        #expect(events.opens == 1)
        let bots = [WatchRosterBot(profile: "otto", name: "Otto", session: cacheSession, preview: "Hello again"),
                    WatchRosterBot(profile: "ivy", name: "Ivy", session: "20260101_090000_aa0009")]
        source.update(account: cacheAccount(bots: bots))
        try? await Task.sleep(for: .milliseconds(200))
        #expect(events.opens == 1)
        #expect(events.closes == 0)
        #expect(source.stream.messages == before)
        #expect(source.bots.map(\.id).sorted() == ["ivy", "otto"])
        task.cancel()
    }

    @Test func aNewBotChatBehindTheOpenChatClosesTheStream() async {
        let gateway = v1Gateway()
        let events = OpenStream()
        let source = streamSource(gateway, events)
        let task = await streaming(source)
        source.update(account: cacheAccount(bots: [WatchRosterBot(profile: "otto", name: "Otto", session: "20260101_090000_aa0042")]))
        #expect(source.stream.messages.isEmpty)
        await cacheEventually { events.closes >= 1 }
        #expect(events.closes >= 1)
        task.cancel()
    }

    @Test func anotherGatewayReplacesTheSourceAndClosesTheStream() async {
        let gateway = v1Gateway()
        let events = OpenStream()
        let defaults = UserDefaults(suiteName: "WatchStreamCacheTests-\(UUID().uuidString)")!
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .noGateway, defaults: defaults, live: { account in
            streamSource(gateway, events, account: account)
        })
        store.take(WatchHandoff(current: "acct-1", accounts: [cacheAccount()]))
        store.open("otto")
        await cacheEventually { store.history(in: "otto") != .loading }
        store.send("What next?", in: "otto")
        await cacheEventually { events.opens == 1 }
        #expect(events.opens == 1)
        let other = cacheAccount(id: "acct-2", url: "https://other.example.com")
        store.take(WatchHandoff(current: "acct-2", accounts: [other]))
        await cacheEventually { events.closes >= 1 }
        #expect(events.closes == 1)
    }

    @Test func aPrefetchReadsTheNewestPageAndOpensNoStream() async {
        let gateway = v1Gateway()
        let events = OpenStream()
        let bots = [WatchRosterBot(profile: "otto", name: "Otto", session: cacheSession),
                    WatchRosterBot(profile: "ivy", name: "Ivy", session: "20260101_090000_aa0002")]
        gateway.set("/api/sessions/20260101_090000_aa0002/messages", cachePage(1...6, session: "20260101_090000_aa0002"))
        let source = streamSource(gateway, events, account: cacheAccount(bots: bots))
        source.open("otto")
        await cacheEventually { source.history(in: "otto") != .loading }
        source.prefetch("ivy")
        await cacheEventually { source.prefetchCompleted == 1 }
        #expect(source.prefetchRequests == 1)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(events.opens == 0)
        #expect(gateway.count(prefix: v1) == 0)
        #expect(source.stream.messages.isEmpty)
        source.close("otto")
        source.open("ivy")
        #expect(source.messages(in: "ivy").count == 6)   // came from the prefetch
    }
}
