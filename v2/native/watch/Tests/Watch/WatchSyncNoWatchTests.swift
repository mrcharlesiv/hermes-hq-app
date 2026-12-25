// [watch] #1149: an iPhone with no paired watch that has the app does no work for one, and a watch that comes later
// still gets its first handoff with the Bots list as it is then. A `WatchSync` of the test's own: it never touches
// WatchConnectivity or the Keychain. Made-up gateway and bots.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Without a watch the iPhone does nothing for one") @MainActor struct WatchSyncNoWatchTests {
    private let account = StoredAccount(url: "https://hermes.example.com", username: "me", cookies: [
        SavedCookie(name: "hermes_session_at", value: "cookie-1", domain: "hermes.example.com", path: "/", expires: 1_900_000_000, secure: true)
    ], label: "Studio")

    private func bot(_ id: String) -> Bot {
        Bot(id: id, name: id.capitalized, role: nil, preview: nil, lastActive: nil, isWorking: false, unread: false, pinned: false,
            pinOrder: nil, sectionName: nil, hidden: false, canonicalSessionId: "20260101_090000_aa0001", head: nil)
    }

    private final class Rig {
        var present = false
        var contexts: [[String: Any]] = []
        var listReads = 0
        var handoffs: [WatchHandoff] {
            contexts.compactMap { ($0[WatchHandoff.contextKey] as? Data).flatMap(WatchHandoff.decode) }
        }
    }

    private func sync(_ rig: Rig, bots: [Bot]) -> WatchSync {
        let sync = WatchSync()
        let account = account
        sync.watchPresent = { rig.present }
        sync.deliver = { rig.contexts.append($0) }
        sync.transferFace = { _, _ in }
        sync.savedAccounts = { (SavedAccounts(current: account.key, accounts: [account]), false) }
        sync.rosterSource = { rig.listReads += 1; return WatchSyncRoster(account: account.key, bots: bots) }
        sync.quiet = .milliseconds(1)
        return sync
    }

    private func settle(until done: () -> Bool = { false }) async {
        for _ in 0..<40 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
    }

    @Test func noRowsNoReadsNoObserversAndNothingSent() async {
        let rig = Rig()
        let sync = sync(rig, bots: [bot("otto")])
        sync.watchStateChanged()                                           // activation ended: no watch
        for round in 0..<50 {
            sync.rosterChanged(bots: [bot("otto"), bot("ivy-\(round)")], account: account.key)
            sync.observedWait(runtime: "run-\(round)", account: account, profile: "otto", session: "20260101_090000_aa0001", waiting: true)
            sync.asksAttention(remote: ["request": "ask-\(round)"])
            sync.schedule()
        }
        sync.rosterCleared()
        await settle()
        #expect(sync.work == WatchSyncWork())
        #expect(!sync.isObserving)
        #expect(rig.contexts.isEmpty && rig.listReads == 0)
    }

    @Test func aWatchPairedLaterGetsItsFirstHandoffWithTheListAsItIsThen() async throws {
        let rig = Rig()
        let sync = sync(rig, bots: [bot("otto"), bot("ivy")])
        sync.watchStateChanged()
        sync.rosterChanged(bots: [bot("otto")], account: account.key)      // a change nobody was there to hear
        await settle()
        #expect(rig.contexts.isEmpty && sync.work == WatchSyncWork())

        rig.present = true
        sync.watchStateChanged()                                           // the watch is paired and has the app
        #expect(sync.isObserving)
        await settle { !rig.contexts.isEmpty }
        let first = try #require(rig.handoffs.first?.active)
        #expect(rig.handoffs.count == 1)
        #expect(first.id == account.key && first.cookies.map(\.value) == ["cookie-1"])
        #expect(first.bots.map(\.profile) == ["otto", "ivy"])              // read when the watch came, not the missed change
        #expect(rig.listReads == 1 && sync.work.reads == 1 && sync.work.handoffs == 1)

        sync.rosterChanged(bots: [bot("otto"), bot("ivy"), bot("wren")], account: account.key)
        await settle { rig.contexts.count == 2 }
        #expect(rig.handoffs.last?.active?.bots.map(\.profile) == ["otto", "ivy", "wren"])
        #expect(sync.work.rosters == 1)

        rig.present = false
        sync.watchStateChanged()                                           // unpaired, or the app removed from it
        #expect(!sync.isObserving)
    }
}
