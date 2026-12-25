import Foundation
@testable import HermesWatch

// Shared by the chat cache, handoff and prefetch tests (#1149 perf). Made-up gateways, sessions and messages only.

/// A gateway that can be held (answers wait), counts requests in flight and keeps every path it was asked.
nonisolated final class CacheStubGateway: @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: (Data, Int)] = [:]
    private var log: [String] = []
    private var held = false
    private var inFlight = 0
    private(set) var mostInFlight = 0
    private var queued: [String: [Int]] = [:]

    func set(_ path: String, _ data: Data, _ status: Int = 200) { lock.withLock { routes[path] = (data, status) } }
    func hold(_ on: Bool) { lock.withLock { held = on } }
    /// These statuses answer the next requests to `path`, one each, before its route; 0 gives no answer at all.
    func first(_ path: String, _ statuses: [Int]) { lock.withLock { queued[path] = statuses } }
    var paths: [String] { lock.withLock { log } }
    func count(prefix: String) -> Int { paths.filter { $0.hasPrefix(prefix) }.count }

    var fetch: LiveWatchConversationSource.Fetch {
        { request in
            let path = request.url?.path ?? ""
            self.lock.withLock {
                self.log.append(path)
                self.inFlight += 1
                self.mostInFlight = max(self.mostInFlight, self.inFlight)
            }
            defer { self.lock.withLock { self.inFlight -= 1 } }
            while self.lock.withLock({ self.held }) { try await Task.sleep(for: .milliseconds(5)) }
            let next: Int? = self.lock.withLock { self.queued[path]?.isEmpty == false ? self.queued[path]?.removeFirst() : nil }
            if next == 0 { throw URLError(.networkConnectionLost) }
            if let next { return (Data(), next) }
            return self.lock.withLock { self.routes[path] ?? (Data(#"{"detail":"Not Found"}"#.utf8), 404) }
        }
    }
}

@MainActor final class CacheStubRelay: WatchRelay {
    var sent: [WatchRelayMessage] = []
    func send(_ message: WatchRelayMessage) async throws { sent.append(message) }
}

@MainActor func cacheEventually(_ condition: () -> Bool) async {
    for _ in 0..<400 where !condition() { try? await Task.sleep(for: .milliseconds(10)) }
}

let cacheSession = "20260101_090000_aa0001"
let cacheMessagesPath = "/api/sessions/\(cacheSession)/messages"

/// A page of the bot chat: rows `ids`, oldest first, odd ids the person's.
func cachePage(_ ids: ClosedRange<Int>, session: String = cacheSession) -> Data {
    let rows: [[String: Any]] = ids.map { ["id": $0, "role": $0 % 2 == 1 ? "user" : "assistant", "content": "Message \($0)"] }
    return try! JSONSerialization.data(withJSONObject: ["session_id": session, "messages": rows,
                                                        "pagination": ["limit": 30, "offset": 0, "order": "latest", "returned": rows.count]])
}

func cacheAccount(id: String = "acct-1", url: String = "https://hermes.example.com", bots: [WatchRosterBot]? = nil,
                  preview: String? = nil) -> WatchAccount {
    WatchAccount(id: id, label: "Studio", url: url,
                 cookies: [.init(name: "hermes_session_at", value: "cookie-1", domain: "hermes.example.com", path: "/")],
                 bots: bots ?? [WatchRosterBot(profile: "otto", name: "Otto", session: cacheSession, preview: preview)])
}

func cacheFolder() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("WatchChatCacheTests-\(UUID().uuidString)", isDirectory: true)
}

/// A live source on the stub, quick and active, with the cache (or without).
@MainActor func cacheSource(_ gateway: CacheStubGateway, account: WatchAccount = cacheAccount(), cache: WatchChatCache? = nil)
    -> LiveWatchConversationSource {
    let source = LiveWatchConversationSource(account: account, relay: CacheStubRelay(), fetch: gateway.fetch, cache: cache)
    source.isActive = { true }
    source.pollInterval = .milliseconds(30)
    source.askInterval = .milliseconds(30)
    source.idleRefresh = .seconds(60)
    source.asksIdle = .seconds(60)
    source.allowsPrefetch = { true }
    return source
}
