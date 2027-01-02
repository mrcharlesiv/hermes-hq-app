import Foundation
import Observation

// [watch] #1149 v7: one place that loads the bots' portraits for every view (carousel, list, chat bar, bot menu).
// Before, each portrait view had its own `AsyncImage`: a bot whose face file wasn't on disk when the bot list was built
// got no image address at all (the initial stayed for good), and an image that failed to load once (view replaced
// while loading, file still being copied) was never asked for again. Here a view asks for its portrait when it
// appears, every view shares the one decoded image per address, a failed read is retried with a growing pause, and a
// face that arrives (or changes) later starts the ask again.
// [watch] #1149 perf: each face has its own observable slot, so a face that arrives wakes only the views that show it
// (one read per face, not every face again for every arrival), and the image is decoded off the main thread.

/// One face: its picture and a counter that moves when the file changed on disk (the views' `.task(id:)`).
@MainActor @Observable final class WatchAvatarSlot<Value> {
    fileprivate(set) var value: Value?
    fileprivate(set) var version = 0
}

@MainActor @Observable final class WatchAvatarLoader<Value: Sendable> {
    typealias Read = @Sendable (URL) async throws -> Data

    /// Bumped by `invalidate()` (all faces); a single face's change is in its slot's `version`.
    @ObservationIgnored private(set) var generation = 0

    @ObservationIgnored private var slots: [URL: WatchAvatarSlot<Value>] = [:]
    @ObservationIgnored private let read: Read
    @ObservationIgnored private let decode: @Sendable (Data) -> Value?
    @ObservationIgnored private let pause: @Sendable (Duration) async -> Void
    @ObservationIgnored private let backoff: [Duration]
    @ObservationIgnored private let limit: Int
    @ObservationIgnored private var active: [URL: Task<Void, Never>] = [:]
    @ObservationIgnored private var waiting: [URL] = []
    @ObservationIgnored private var running = 0
    /// Loaded before the last `invalidate()`: shown as they are until the new read replaces them.
    @ObservationIgnored private var stale: Set<URL> = []
    @ObservationIgnored private(set) var started: [URL] = []
    @ObservationIgnored private(set) var failures: [URL: Int] = [:]
    @ObservationIgnored private(set) var gaveUp: Set<URL> = []

    /// `backoff`: the pause before each new try (so `backoff.count + 1` tries in all). `limit`: reads at once.
    init(limit: Int = 3,
         backoff: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)],
         pause: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         read: @escaping Read = WatchAvatarLoader.readData,
         decode: @escaping @Sendable (Data) -> Value?) {
        self.limit = max(1, limit)
        self.backoff = backoff
        self.pause = pause
        self.read = read
        self.decode = decode
    }

    nonisolated static func readData(_ url: URL) async throws -> Data {
        if url.isFileURL { return try Data(contentsOf: url) }
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw URLError(.badServerResponse) }
        return data
    }

    private func slot(_ url: URL) -> WatchAvatarSlot<Value> {
        if let slot = slots[url] { return slot }
        let slot = WatchAvatarSlot<Value>()
        slots[url] = slot
        return slot
    }

    /// The loaded images by address (one per face, whatever size a view draws it at).
    var images: [URL: Value] { slots.compactMapValues(\.value) }

    /// A view reads only its own face's slot: another face arriving does not redraw it.
    func image(for url: URL) -> Value? { slot(url).value }

    /// Moves when this face's file changed (`invalidate(_:)`): a view's `.task(id:)` asks again then.
    func version(for url: URL) -> Int { slot(url).version }

    /// A view that shows this portrait appeared: load it unless it is loaded, loading or given up on.
    func request(_ url: URL) {
        guard slot(url).value == nil || stale.contains(url), active[url] == nil, !waiting.contains(url), !gaveUp.contains(url) else { return }
        waiting.append(url)
        startWaiting()
    }

    /// One face's file arrived or changed on disk: forget what failed for it, read it again (the old picture stays up
    /// until the new one is there, no flicker to the initial); the views that show it ask again.
    func invalidate(_ url: URL) {
        let slot = slot(url)
        if slot.value != nil { stale.insert(url) }
        gaveUp.remove(url)
        failures[url] = nil
        generation += 1
        slot.version += 1
    }

    /// Faces changed on disk, which ones unknown: every shown image is read again; views ask again.
    func invalidate() {
        stale = Set(slots.compactMap { $0.value.value == nil ? nil : $0.key })
        gaveUp = []
        failures = [:]
        generation += 1
        for slot in slots.values { slot.version += 1 }
    }

    /// Cancels loads in flight (the watch app going away, tests).
    func cancelAll() {
        for task in active.values { task.cancel() }
        active = [:]
        waiting = []
    }

    private func startWaiting() {
        while running < limit, !waiting.isEmpty {
            let url = waiting.removeFirst()
            started.append(url)
            running += 1
            active[url] = Task { [weak self] in await self?.load(url); self?.running -= 1; self?.startWaiting() }
        }
    }

    /// One try. A failed one frees its place at once; the retry waits its pause on the side, then queues again.
    private func load(_ url: URL) async {
        let version = slot(url).version
        let data = try? await read(url)
        let decoded = if let data { await decodedOffMain(data) } else { nil as Value? }
        // A file transfer may replace the PNG while a previous read/decoding is suspended.
        // Do not publish those old bytes under the new version or consume its retry budget.
        guard slot(url).version == version else {
            active[url] = nil
            waiting.append(url)
            return
        }
        if let value = decoded {
            slot(url).value = value
            stale.remove(url)
            failures[url] = nil
            active[url] = nil
            startWaiting()
            return
        }
        let tries = failures[url, default: 0]
        failures[url] = tries + 1
        guard tries < backoff.count else {
            gaveUp.insert(url)
            active[url] = nil
            startWaiting()
            return
        }
        let wait = backoff[tries]
        // The slot stays registered under `active` (so a second request is ignored) but no read is running.
        active[url] = Task { [weak self] in
            await self?.pause(wait)
            guard !Task.isCancelled, let self else { return }
            self.active[url] = nil
            self.waiting.append(url)
            self.startWaiting()
        }
        startWaiting()
    }

    private func decodedOffMain(_ data: Data) async -> Value? {
        let decode = decode
        return await Task.detached(priority: .utility) { decode(data) }.value
    }
}
