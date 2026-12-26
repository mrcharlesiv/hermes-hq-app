import Foundation
import Testing
@testable import HermesWatch

// #1149 v7: the watch asks for the faces it lacks; the iPhone's ledger marks a face sent only after a good transfer;
// pruning keeps every gateway the handoff names. Made-up gateways and bots only.

@Suite("Watch asks for missing faces") struct WatchFaceRequestTests {
    private func handoff(_ accounts: [WatchAccount]) -> WatchHandoff { WatchHandoff(current: accounts.first?.id, accounts: accounts) }
    private func account(_ id: String, _ bots: [String], ssh: Bool = false) -> WatchAccount {
        WatchAccount(id: id, label: id, url: "https://\(id).example.com", overSSH: ssh,
                     bots: bots.map { WatchRosterBot(profile: $0, name: $0, session: "s-\($0)", faceKey: "k-\($0)") }, rosterKnown: true)
    }

    @Test func onlyBotsWithAFaceKeyAndNoFileAreListedParkedGatewaysToo() {
        let have: Set<String> = ["a|otto"]
        let list = WatchFaceRequest.missing(in: handoff([account("a", ["otto", "ivy"]), account("b", ["wren"]), account("c", ["juno"], ssh: true)])) {
            have.contains($0 + "|" + $1)
        }
        #expect(list == [WatchFaceRequest(gateway: "a", profile: "ivy", faceKey: "k-ivy"),
                         WatchFaceRequest(gateway: "b", profile: "wren", faceKey: "k-wren")])
    }

    @Test func aBotWithoutAFaceKeyIsNotAskedFor() {
        var a = account("a", ["otto"])
        a.bots[0].faceKey = nil
        #expect(WatchFaceRequest.missing(in: handoff([a])) { _, _ in false }.isEmpty)
    }

    @Test func atMostThirtyAreAskedForAndTheMessageRoundTrips() throws {
        let many = account("a", (0..<45).map { "bot\($0)" })
        let list = WatchFaceRequest.missing(in: handoff([many])) { _, _ in false }
        #expect(list.count == 30)
        let message = try #require(WatchFaceRequest.message(list))
        #expect(WatchFaceRequest.items(in: message) == list)
        #expect(WatchFaceRequest.items(in: ["watchRelay": "send"]) == nil)    // any other message isn't a request
        #expect(WatchFaceRequest.message([]) == nil)
    }

    @Test func theWatchAsksOnceAMinute() {
        var ask = WatchFaceAsk()
        let t = Date(timeIntervalSince1970: 1_000)
        let first = ask.allows(now: t)
        let soon = ask.allows(now: t.addingTimeInterval(30))
        let later = ask.allows(now: t.addingTimeInterval(61))
        #expect(first && !soon && later)
    }

    @Test func pruneKeepsEveryGatewayTheHandoffNamesParkedOnesIncluded() throws {
        let ids = ["g1-\(UUID().uuidString)", "g2-\(UUID().uuidString)", "gone-\(UUID().uuidString)"]
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try Data([1]).write(to: tmp)
        defer { for id in ids { try? FileManager.default.removeItem(at: WatchFaces.folder(gateway: id)) }; try? FileManager.default.removeItem(at: tmp) }
        for id in ids { WatchFaces.store(tmp, profile: "otto", gateway: id) }
        WatchFaces.prune(keeping: [ids[0], ids[1]])                     // g2 is a parked gateway of All Gateways
        #expect(WatchFaces.url(ifPresent: "otto", gateway: ids[0]) != nil)
        #expect(WatchFaces.url(ifPresent: "otto", gateway: ids[1]) != nil)
        #expect(!FileManager.default.fileExists(atPath: WatchFaces.url(profile: "otto", gateway: ids[2]).path))
    }
}

@Suite("iPhone's record of sent faces") struct WatchFaceLedgerTests {
    private let key = WatchFaceLedger.key(gateway: "a", profile: "otto")

    @Test func aFaceIsSentOnlyAfterAGoodTransfer() {
        var ledger = WatchFaceLedger()
        #expect(ledger.isDue(key, faceKey: "1"))
        ledger.queued(key, faceKey: "1")
        #expect(!ledger.isDue(key, faceKey: "1"))                       // on its way: not queued twice
        ledger.finished(key, faceKey: "1", error: false)
        #expect(!ledger.isDue(key, faceKey: "1"))
        #expect(ledger.isDue(key, faceKey: "2"))                        // a changed face is due
    }

    @Test func aFailedTransferIsDueAgain() {
        var ledger = WatchFaceLedger()
        ledger.queued(key, faceKey: "1")
        ledger.finished(key, faceKey: "1", error: true)
        #expect(ledger.isDue(key, faceKey: "1") && ledger.sent[key] == nil)
    }

    @Test func aRequestFromTheWatchForgetsWhatWasRecorded() {
        var ledger = WatchFaceLedger()
        ledger.queued(key, faceKey: "1")
        ledger.finished(key, faceKey: "1", error: false)
        ledger.forget(key)
        #expect(ledger.isDue(key, faceKey: "1"))
        ledger.queued(key, faceKey: "1"); ledger.forgetAll()
        #expect(ledger.isDue(key, faceKey: "1"))
    }
}
