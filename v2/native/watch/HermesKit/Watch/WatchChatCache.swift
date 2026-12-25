import CryptoKit
import Foundation

// What the watch keeps of a chat between two visits (#1149 perf): the bubbles it last drew, so the next visit shows them
// at once and the gateway's newest page is merged in quietly (stale while revalidate, `LiveWatchConversationSource`).
//
// Only what the screen already showed: the words after `VisibleText`, the cards the iPhone's tool calls draw, the
// stored row ids that place the next older page. No token, no cookie, no tool row, no raw answer of the gateway, no
// question or approval (those are read fresh from the plugin every time a chat opens), no note of the watch's own.
// One small file per chat in the app's Caches (the system may empty it; the app never needs it), protected until the
// first unlock, at most `maxChats` files and `maxBytes` bytes. It goes with the gateway: `WatchLink` prunes it together
// with the faces, and a gateway without a session keeps nothing.

nonisolated struct WatchChatSnapshot: Codable, Sendable, Equatable {
    // Drop older snapshots containing alert/draft previews before any offline presentation. 4: a stored question is
    // its own card (`row-N-ask-0`); a snapshot of the build before kept an "Open on iPhone" stub for it
    // (`row-N-cards`), which a merge with the fresh page would leave standing beside the question.
    static let version = 4
    /// The newest bubbles kept (after `VisibleText`): a chat of 200 is one of 60 on the next visit, older ones page in.
    static let maxBubbles = 60
    /// A chat of long answers keeps fewer bubbles: the words of the kept ones stay under this many UTF-8 bytes.
    static let maxTextBytes = 400_000

    var version = WatchChatSnapshot.version
    /// `WatchChatCache.digest(gateway:)`: the gateway's id is never written as it is.
    var gateway: String
    var profile: String
    /// The bot's Bot Chat as the iPhone's roster named it when this was kept: another one (a new chat) is another chat.
    var botSession: String?
    /// The chat's id as the gateway resolved it.
    var session: String?
    var messages: [WatchMessage]
    /// Stored rows read so far counted from the newest (the offset of the next older page), the newest row's id, and
    /// whether the gateway has nothing older. When bubbles were left out, the offset is lowered so the next older page
    /// overlaps what is kept (`WatchHistory.takeOlder` shows a row once) instead of skipping rows.
    var rowsRead: Int
    var newestRow: Int?
    var reachedStart: Bool
    var savedAt: Date

    /// The history as it would be restored; nil while nothing was read or there is nothing to show.
    init?(_ history: WatchHistory, gateway: String, profile: String, botSession: String?, now: Date = Date()) {
        guard history.loaded else { return nil }
        var kept = Array(history.messages.filter(\.isCacheable).suffix(Self.maxBubbles))
        var bytes = kept.reduce(0) { $0 + $1.cacheBytes }
        while kept.count > 1, bytes > Self.maxTextBytes { bytes -= kept.removeFirst().cacheBytes }
        guard !kept.isEmpty else { return nil }
        let left = kept.count < history.messages.count
        self.gateway = WatchChatCache.digest(gateway: gateway)
        self.profile = profile
        self.botSession = botSession
        self.session = history.session
        self.messages = kept.map { var message = $0; message.command = nil; return message }
        self.rowsRead = left ? Set(kept.compactMap { WatchHistory.row($0.id) }).count : history.rowsRead
        self.newestRow = history.newestRow
        self.reachedStart = left ? false : history.reachedStart
        self.savedAt = now
    }
}

nonisolated extension WatchMessage {
    /// A bubble of the chat itself: not a live question or approval, not a line of the watch's own.
    var isCacheable: Bool { askID == nil && !approval && question == nil && !note && decided == nil }
    var cacheBytes: Int { text.utf8.count + cards.reduce(0) { $0 + $1.title.utf8.count + $1.detail.utf8.count + $1.subtitle.utf8.count } }
}

actor WatchChatCache {
    /// `<Caches>/WatchChats`.
    nonisolated static let defaultFolder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("WatchChats", isDirectory: true)
    /// The one the app uses; tests make their own over a temporary folder.
    nonisolated static let shared = WatchChatCache(folder: WatchChatCache.defaultFolder)
    /// The files are readable after the first unlock (the watch may read a chat while it is locked again).
    nonisolated static let protection = FileProtectionType.completeUntilFirstUserAuthentication

    nonisolated let folder: URL
    private let maxChats: Int, maxBytes: Int
    private let delay: Duration
    private var pending: [String: WatchChatSnapshot] = [:]
    private var writer: Task<Void, Never>?

    init(folder: URL, maxChats: Int = 12, maxBytes: Int = 3_000_000, delay: Duration = .seconds(1)) {
        self.folder = folder
        self.maxChats = maxChats
        self.maxBytes = maxBytes
        self.delay = delay
    }

    /// A gateway's id as a folder name (the same eight bytes of SHA-256 that name its faces' folder).
    nonisolated static func digest(gateway: String) -> String {
        SHA256.hash(data: Data(gateway.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private func name(_ profile: String) -> String {
        String(profile.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }) + ".json"
    }

    nonisolated private func key(digest: String, profile: String) -> String { digest + "/" + name(profile) }

    nonisolated private func url(_ key: String) -> URL { folder.appendingPathComponent(key) }

    /// The chat as kept (what is still waiting to be written counts); nil when there is none, or the file is not one of
    /// this build's (it is removed).
    func load(gateway: String, profile: String) -> WatchChatSnapshot? {
        let digest = Self.digest(gateway: gateway)
        let key = key(digest: digest, profile: profile)
        if let waiting = pending[key] { return waiting }
        let file = url(key)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let snapshot = try? decoder.decode(WatchChatSnapshot.self, from: data), snapshot.version == WatchChatSnapshot.version,
              snapshot.gateway == digest, snapshot.profile == profile else {
            try? FileManager.default.removeItem(at: file)
            return nil
        }
        return snapshot
    }

    /// Kept after `delay` (a chat that changes every few seconds is written once), written whole and atomically.
    func save(_ snapshot: WatchChatSnapshot) {
        pending[key(digest: snapshot.gateway, profile: snapshot.profile)] = snapshot
        guard writer == nil else { return }
        let wait = delay
        writer = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            await self?.flush()
        }
    }

    /// Writes what is waiting now.
    func flush() {
        writer?.cancel()
        writer = nil
        let waiting = pending
        pending = [:]
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        for (key, snapshot) in waiting {
            guard let data = try? encoder.encode(snapshot), data.count <= maxBytes else { continue }
            let file = url(key)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                     attributes: [.protectionKey: Self.protection])
            try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            try? FileManager.default.setAttributes([.modificationDate: snapshot.savedAt], ofItemAtPath: file.path)
        }
        enforceLimits()
    }

    /// The oldest chats go until there are at most `maxChats` of them in at most `maxBytes` bytes.
    private func enforceLimits() {
        var files = stored()
        var total = files.reduce(0) { $0 + $1.size }
        files.sort { $0.date < $1.date }
        while let oldest = files.first, files.count > maxChats || total > maxBytes {
            try? FileManager.default.removeItem(at: oldest.url)
            total -= oldest.size
            files.removeFirst()
        }
    }

    private func stored() -> [(url: URL, size: Int, date: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isDirectoryKey]
        var found: [(URL, Int, Date)] = []
        for directory in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? [] {
            for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)) ?? []
            where file.pathExtension == "json" {
                let values = try? file.resourceValues(forKeys: Set(keys))
                found.append((file, values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast))
            }
        }
        return found
    }

    /// How many chats and bytes are on disk (the tests, and a look in the debug log).
    func usage() -> (chats: Int, bytes: Int) {
        let files = stored()
        return (files.count, files.reduce(0) { $0 + $1.size })
    }

    /// Gateways the iPhone no longer has (or has no session for) keep nothing.
    func prune(keeping gateways: Set<String>) {
        let keep = Set(gateways.map(Self.digest(gateway:)))
        pending = pending.filter { keep.contains($0.value.gateway) }
        for entry in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where !keep.contains(entry.lastPathComponent) {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    /// One gateway's chats (it was removed, or its session ended).
    func remove(gateway: String) {
        let digest = Self.digest(gateway: gateway)
        pending = pending.filter { $0.value.gateway != digest }
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(digest, isDirectory: true))
    }

    func removeAll() {
        writer?.cancel()
        writer = nil
        pending = [:]
        try? FileManager.default.removeItem(at: folder)
    }
}
