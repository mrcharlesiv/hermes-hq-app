import Foundation
import Testing
@testable import HermesWatch

// #1149 v7: bots that showed only an initial (in the list and in the carousel). Made-up bots only.
// Cause: a bot's portrait address existed only if the face file was on disk when the bot list was built, and a portrait
// that failed to load once was never asked for again. Now every bot has an address, every portrait view asks when it
// appears, one cache serves all views and a failed read is retried.

/// A made-up disk: which faces exist, how often each was read, and how many reads ran at once.
private actor FakeDisk {
    var present: Set<URL> = []
    var reads: [URL: Int] = [:]
    var inFlight = 0
    var peak = 0
    var failFirst: [URL: Int] = [:]
    func add(_ url: URL) { present.insert(url) }
    func failTimes(_ url: URL, _ n: Int) { failFirst[url] = n }
    func read(_ url: URL) async throws -> Data {
        reads[url, default: 0] += 1
        inFlight += 1; peak = max(peak, inFlight)
        defer { inFlight -= 1 }
        try? await Task.sleep(for: .milliseconds(5))
        if let left = failFirst[url], left > 0 { failFirst[url] = left - 1; throw URLError(.cannotOpenFile) }
        guard present.contains(url) else { throw URLError(.fileDoesNotExist) }
        return Data(url.lastPathComponent.utf8)
    }
    func count(_ url: URL) -> Int { reads[url] ?? 0 }
    func peakReads() -> Int { peak }
}

@Suite("Watch portraits: shared loader") @MainActor struct WatchAvatarLoaderTests {
    private func face(_ name: String) -> URL { URL(fileURLWithPath: "/tmp/faces/\(name).png") }

    private func loader(_ disk: FakeDisk, limit: Int = 3) -> WatchAvatarLoader<String> {
        WatchAvatarLoader<String>(limit: limit, backoff: [.milliseconds(1), .milliseconds(1), .milliseconds(1)],
                                  pause: { try? await Task.sleep(for: $0) },
                                  read: { try await disk.read($0) }, decode: { String(decoding: $0, as: UTF8.self) })
    }

    private func settle(_ until: () -> Bool) async {
        for _ in 0..<400 where !until() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func everyVisibleRowAsksAndGetsItsPortrait() async {
        let disk = FakeDisk()
        let urls = (0..<8).map { face("bot\($0)") }
        for url in urls { await disk.add(url) }
        let loader = loader(disk)
        for url in urls { loader.request(url) }                     // eight list rows appear at once
        await settle { loader.images.count == 8 }
        #expect(urls.allSatisfy { loader.image(for: $0) != nil })
        #expect(await disk.peakReads() <= 3)                        // never more than the limit at once
    }

    @Test func listAndCarouselShareOneReadPerFace() async {
        let disk = FakeDisk()
        let url = face("otto")
        await disk.add(url)
        let loader = loader(disk)
        loader.request(url); loader.request(url)                    // the carousel's row and the list's row
        await settle { loader.image(for: url) != nil }
        loader.request(url)                                         // the other view appears later
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await disk.count(url) == 1)
        #expect(loader.image(for: url) == "otto.png")
    }

    @Test func aFailedReadIsTriedAgainAfterAPause() async {
        let disk = FakeDisk()
        let url = face("ivy")
        await disk.add(url)
        await disk.failTimes(url, 2)
        let loader = loader(disk)
        loader.request(url)
        await settle { loader.image(for: url) != nil }
        #expect(loader.image(for: url) != nil)
        #expect(await disk.count(url) == 3)
    }

    @Test func aFaceThatArrivesLaterIsPickedUpAndOneThatNeverComesIsGivenUpOn() async {
        let disk = FakeDisk()
        let late = face("wren"), never = face("juno")
        let loader = loader(disk)
        loader.request(late); loader.request(never)
        await settle { loader.gaveUp.count == 2 }                   // the file isn't there yet: placeholder, tries used up
        #expect(loader.image(for: late) == nil && loader.gaveUp.contains(late))
        await disk.add(late)                                        // the face file lands
        loader.invalidate()                                         // WatchLink.onFace
        loader.request(late); loader.request(never)
        await settle { loader.image(for: late) != nil }
        #expect(loader.image(for: late) == "wren.png")
        #expect(loader.image(for: never) == nil)                    // still just the initial
    }

    @Test func aChangedFaceIsReadAgainWithoutFlickeringToTheInitial() async {
        let disk = FakeDisk()
        let url = face("nova")
        await disk.add(url)
        let loader = loader(disk)
        loader.request(url)
        await settle { loader.image(for: url) != nil }
        loader.invalidate()
        #expect(loader.image(for: url) != nil)                      // the old picture stays up
        loader.request(url)
        for _ in 0..<400 where await disk.count(url) < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await disk.count(url) == 2)
    }

    @Test func oneFaceArrivingReadsOnlyThatFaceAgain() async {
        let disk = FakeDisk()
        let urls = (0..<6).map { face("bot\($0)") }
        for url in urls { await disk.add(url) }
        let loader = loader(disk)
        for url in urls { loader.request(url) }
        await settle { loader.images.count == 6 }
        let before = urls.map { loader.version(for: $0) }
        loader.invalidate(urls[2])                                  // WatchLink.onFace(url)
        #expect(urls.map { loader.version(for: $0) } == before.enumerated().map { $0 == 2 ? $1 + 1 : $1 })
        for url in urls { loader.request(url) }                     // every view's task runs; only the stale face is read
        for _ in 0..<400 where await disk.count(urls[2]) < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await disk.count(urls[2]) == 2)
        for (index, url) in urls.enumerated() where index != 2 { #expect(await disk.count(url) == 1) }
        #expect(loader.image(for: urls[2]) != nil)                  // the old picture stayed up meanwhile
    }

    @Test func aFaceThatArrivesLateIsPickedUpByInvalidatingJustIt() async {
        let disk = FakeDisk()
        let late = face("wren"), other = face("juno")
        let loader = loader(disk)
        loader.request(late); loader.request(other)
        await settle { loader.gaveUp.count == 2 }
        await disk.add(late)
        loader.invalidate(late)
        loader.request(late); loader.request(other)                 // `other` is still given up on
        await settle { loader.image(for: late) != nil }
        #expect(loader.image(for: late) == "wren.png")
        #expect(loader.gaveUp.contains(other))
    }
}

@Suite("Watch bots always have a portrait address") @MainActor struct WatchBotFaceAddressTests {
    @Test func aBotWhoseFaceHasNotArrivedStillGetsARemoteAvatar() {
        let account = WatchAccount(id: "a-\(UUID().uuidString)", label: "Demo", url: "https://a.example.com", bearer: "x",
                                   bots: ["otto", "ivy", "wren", "juno"].map { WatchRosterBot(profile: $0, name: $0.capitalized, session: "s-\($0)") },
                                   rosterKnown: true, sort: "recent")
        let source = LiveWatchConversationSource(account: account, relay: PhoneRelay(), fetch: { _ in throw URLError(.notConnectedToInternet) })
        #expect(source.bots.count == 4)
        for bot in source.bots {
            guard case .remote(let url) = bot.avatar else { Issue.record("\(bot.name) has no image address"); continue }
            #expect(url == WatchFaces.expected(profile: bot.id, gateway: account.id))
        }
    }

    @Test func theAddressIsTheFileWhenItIsThereAndTheGatewaysPlaceWhenItIsNot() throws {
        let gateway = "g-\(UUID().uuidString)"
        let place = WatchFaces.url(profile: "otto", gateway: gateway)
        #expect(WatchFaces.expected(profile: "otto", gateway: gateway) == place)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data([1]).write(to: tmp)
        WatchFaces.store(tmp, profile: "otto", gateway: gateway)
        defer { try? FileManager.default.removeItem(at: WatchFaces.folder(gateway: gateway)); try? FileManager.default.removeItem(at: tmp) }
        #expect(WatchFaces.url(ifPresent: "otto", gateway: gateway) == place)
        #expect(WatchFaces.expected(profile: "otto", gateway: gateway) == place)
    }
}
