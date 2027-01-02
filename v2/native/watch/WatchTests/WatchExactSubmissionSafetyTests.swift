import Foundation
import Testing
@testable import HermesWatch

@Suite("An uncertain watch message needs its exact submission ID") @MainActor struct WatchExactSubmissionSafetyTests {
    @Test func aLaterIdenticalIdlessRowCannotDeleteTheUncertainWordsOnATap() async {
        let gateway = CacheStubGateway()
        gateway.set(cacheMessagesPath, cachePage(1...4))
        let defaults = UserDefaults(suiteName: "WatchExactSubmissionTests-\(UUID().uuidString)")!
        let source = cacheSource(gateway)
        var box = WatchOutbox()
        let id = "watch-exact-0001"
        box.add(WatchUnsent(id: id, gateway: cacheAccount().id, url: cacheAccount().url, profile: "otto",
                            session: cacheSession, text: "Same words", state: .unknown, after: 4, maybeSent: true))
        box.save(defaults)
        let store = WatchStore(source: source, appState: .bots, defaults: defaults)
        store.open("otto")
        defer { store.close("otto") }
        await cacheEventually { store.history(in: "otto") != .loading }
        try? await Task.sleep(for: .milliseconds(100))
        // Another device said the same short words, later, without submission metadata.
        gateway.set(cacheMessagesPath, Data(#"{"session_id":"20260101_090000_aa0001","messages":[{"id":9,"role":"user","content":"Same words"}],"pagination":{"limit":30,"offset":0,"order":"latest","returned":1}}"#.utf8))
        _ = await store.retry(id)
        #expect(store.unsent(id)?.text == "Same words")
    }
}
