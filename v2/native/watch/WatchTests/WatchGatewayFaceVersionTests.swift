import Foundation
import Testing
@testable import HermesWatch

private actor VersionedFaceRead {
    private var gate: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var reads = 0
    func read() async -> Data {
        reads += 1
        if reads > 1 { return Data([2]) }
        if !released { await withCheckedContinuation { gate = $0 } }
        return Data([1])
    }
    func release() { released = true; gate?.resume(); gate = nil }
}

@Suite("Gateway face versions") struct WatchGatewayFaceVersionTests {
    @MainActor @Test func fixtureGatewaySelectionKeepsItsOwnFileAvatar() {
        for id in ["fixture-a", "fixture-b"] {
            let account = WatchAccount(id: id, label: "Gateway", url: "https://example.com",
                                       bots: [WatchRosterBot(profile: "default", name: "Demo", session: "demo")])
            let source = WatchDemoGateways.source(for: account)
            #expect(source.bots.first?.avatar == .remote(WatchFaces.expected(profile: "default", gateway: id)))
        }
    }
    @MainActor @Test func aVersionChangeDuringAReadCannotPublishOldBytes() async {
        let disk = VersionedFaceRead()
        let url = WatchFaces.url(profile: "default", gateway: "gateway-b")
        let loader = WatchAvatarLoader<Data>(backoff: [], read: { _ in await disk.read() }, decode: { $0 })
        loader.request(url)
        for _ in 0..<200 where await disk.reads == 0 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(await disk.reads == 1)
        loader.invalidate(url)
        loader.request(url)
        await disk.release()
        for _ in 0..<200 where loader.image(for: url) != Data([2]) { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(loader.image(for: url) == Data([2]))
        #expect(await disk.reads == 2)
        loader.cancelAll()
    }
    @Test func sameProfileKeepsIndependentBytesAndVersions() throws {
        let a = "a-\(UUID().uuidString)", b = "b-\(UUID().uuidString)"
        let input = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            for id in [a, b] { try? FileManager.default.removeItem(at: WatchFaces.folder(gateway: id)) }
            try? FileManager.default.removeItem(at: input)
        }
        try Data([1]).write(to: input)
        #expect(WatchFaces.store(input, profile: "default", gateway: a, faceKey: "a1"))
        try Data([2]).write(to: input)
        #expect(WatchFaces.store(input, profile: "default", gateway: b, faceKey: "b1"))
        #expect(try Data(contentsOf: WatchFaces.expected(profile: "default", gateway: a)) == Data([1]))
        #expect(try Data(contentsOf: WatchFaces.expected(profile: "default", gateway: b)) == Data([2]))
        #expect(WatchFaces.matches(profile: "default", gateway: a, faceKey: "a1"))
        #expect(!WatchFaces.matches(profile: "default", gateway: b, faceKey: "b2"))
        try Data([3]).write(to: input)
        #expect(WatchFaces.store(input, profile: "default", gateway: b, faceKey: "b2"))
        #expect(WatchFaces.matches(profile: "default", gateway: b, faceKey: "b2"))
        #expect(WatchFaces.matches(profile: "default", gateway: a, faceKey: "a1"))
    }

    @Test func namedGatewayNeverBorrowsALegacyFace() throws {
        let profile = "legacy-\(UUID().uuidString)"
        let flat = WatchFaces.url(profile: profile)
        try FileManager.default.createDirectory(at: flat.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([9]).write(to: flat)
        defer { try? FileManager.default.removeItem(at: flat) }
        #expect(WatchFaces.url(ifPresent: profile) == flat)
        #expect(WatchFaces.url(ifPresent: profile, gateway: "gateway-b") == nil)
        #expect(WatchFaces.expected(profile: profile, gateway: "gateway-b") != flat)
    }

    @MainActor @Test func replacingOneGatewaysDefaultInvalidatesOnlyItsSlot() async {
        let a = WatchFaces.url(profile: "default", gateway: "gateway-a")
        let b = WatchFaces.url(profile: "default", gateway: "gateway-b")
        let loader = WatchAvatarLoader<Data>(backoff: [], read: { Data($0.absoluteString.utf8) }, decode: { $0 })
        loader.request(a); loader.request(b)
        for _ in 0..<200 where loader.images.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
        let aVersion = loader.version(for: a), bVersion = loader.version(for: b)
        loader.invalidate(b)
        #expect(loader.version(for: a) == aVersion)
        #expect(loader.version(for: b) == bVersion + 1)
        #expect(loader.image(for: a) != nil && loader.image(for: b) != nil)
        loader.request(a); loader.request(b)
        for _ in 0..<200 where loader.started.count < 3 { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(loader.started.filter { $0 == a }.count == 1)
        #expect(loader.started.filter { $0 == b }.count == 2)
        loader.cancelAll()
    }

    @Test func staleSecondaryFaceIsRequestedEvenWhenFileExists() throws {
        let accounts = ["a", "b"].map { id in
            WatchAccount(id: id, label: "Gateway \(id)", url: "https://\(id).example.com",
                         bots: [WatchRosterBot(profile: "default", name: "Demo", session: "demo", faceKey: "\(id)2")])
        }
        let handoff = WatchHandoff(current: "a", accounts: accounts)
        let decoded = try #require(WatchHandoff.decode(try handoff.encoded()))
        let missing = WatchFaceRequest.missing(in: decoded, matches: { gateway, profile, version in
            gateway == "a" && profile == "default" && version == "a2"
        })
        #expect(missing == [WatchFaceRequest(gateway: "b", profile: "default", faceKey: "b2")])
    }
}
