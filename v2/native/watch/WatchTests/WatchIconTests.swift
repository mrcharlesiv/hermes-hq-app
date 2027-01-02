import Foundation
import Testing
@testable import HermesWatch

// #1149 v8: the complication wears the icon the iPhone wears. The name comes in the handoff, the watch keeps it where the
// complication reads it, and the complication picks its picture from it.

private final class MemoryIconStorage: WatchIconStorage, @unchecked Sendable {
    private let lock = NSLock()
    private var name: String?
    func read() -> String? { lock.withLock { name } }
    func write(_ name: String) { lock.withLock { self.name = name } }
}

@Suite("Watch complication icon") struct WatchIconTests {
    @Test func theHandoffCarriesTheIconAndRoundTrips() throws {
        let handoff = WatchHandoff(current: nil, accounts: [], icon: "AppIcon-Matrix-Dark")
        let back = try #require(WatchHandoff.decode(try handoff.encoded()))
        #expect(back.icon == "AppIcon-Matrix-Dark")
    }

    @Test func aHandoffFromAnOlderIPhoneHasNoIcon() throws {
        let old = Data(#"{"version":1,"accounts":[]}"#.utf8)
        #expect(try #require(WatchHandoff.decode(old)).icon == nil)
    }

    @Test func theWatchKeepsTheNameAndSaysWhenItChanged() {
        let storage = MemoryIconStorage()
        let store = WatchIconStore(storage: storage)
        var reloads = 0
        #expect(store.current() == nil)
        #expect(store.take("AppIcon-Robot") { reloads += 1 })
        #expect(store.current() == "AppIcon-Robot")
        #expect(!store.take("AppIcon-Robot") { reloads += 1 })      // the same again: nothing to draw
        #expect(store.take("AppIcon-Swoop") { reloads += 1 })
        #expect(reloads == 2 && store.current() == "AppIcon-Swoop")
    }

    @Test func noIconInTheHandoffKeepsWhatTheWatchHad() {
        let store = WatchIconStore(storage: MemoryIconStorage())
        store.record("AppIcon-Flux")
        var reloads = 0
        #expect(!store.take(nil) { reloads += 1 })
        #expect(!store.take("") { reloads += 1 })
        #expect(!store.take(String(repeating: "x", count: 200)) { reloads += 1 })
        #expect(reloads == 0 && store.current() == "AppIcon-Flux")
    }

    @Test func theKeychainKeepsItBetweenReads() {
        let service = "ai.hermes.hqnative.watch.icon.test-\(UUID().uuidString)"
        let store = WatchIconStore(storage: WatchIconKeychain(service: service, shared: false))
        defer { SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service] as CFDictionary) }
        #expect(store.current() == nil)
        #expect(store.record("AppIcon-Pearl"))
        #expect(WatchIconStore(storage: WatchIconKeychain(service: service, shared: false)).current() == "AppIcon-Pearl")
        #expect(store.record("AppIcon-Shapes-Light"))
        #expect(store.current() == "AppIcon-Shapes-Light")
    }

    @Test func theAssetFollowsTheIconAndItsLook() {
        #expect(WatchIcon.assetName("AppIcon-Hermes", tinted: false) == "wc-AppIcon-Hermes-dark")    // a watch face is dark
        #expect(WatchIcon.assetName("AppIcon-Hermes-Light", tinted: false) == "wc-AppIcon-Hermes-light")
        #expect(WatchIcon.assetName("AppIcon-Hermes-Dark", tinted: false) == "wc-AppIcon-Hermes-dark")
        #expect(WatchIcon.assetName("AppIcon-Matrix-Light", tinted: true) == "wc-AppIcon-Matrix-tint")
        #expect(WatchIcon.assetName("AppIcon", tinted: false) == "wc-AppIcon-dark")
    }

    @Test func noNameOrAnUnknownOneIsTheAppsOwnIcon() {
        for name in [nil, "", "AppIcon-FromTheFuture", "AppIcon-FromTheFuture-Dark", "junk"] as [String?] {
            #expect(WatchIcon.parse(name).id == WatchIcon.primary)
            #expect(WatchIcon.assetName(name, tinted: true) == "wc-AppIcon-tint")
        }
    }

    @Test func everyIconHasItsThreePicturesInTheComplicationsCatalog() {
        let catalog = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("WatchComplication/Assets.xcassets")
        for id in WatchIcon.ids {
            for look in ["light", "dark", "tint"] {
                let name = "wc-\(id)-\(look)"
                #expect(FileManager.default.fileExists(atPath: catalog.appendingPathComponent("\(name).imageset/\(name).png").path), "\(name)")
            }
        }
    }
}
