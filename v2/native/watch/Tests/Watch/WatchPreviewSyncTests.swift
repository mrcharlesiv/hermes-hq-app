// [watch] v6: the handoff carries the start of each bot's last message for the watch's list view; the grey line is
// filtered like the chat, is optional, and goes first when the handoff is too big. Made-up gateways and bots only.

import Foundation
import Testing
@testable import HermesHQNative

@Suite("Watch handoff carries the preview line")
struct WatchPreviewSyncTests {
    private func bot(_ id: String, preview: String?) -> Bot {
        Bot(id: id, name: id.capitalized, role: nil, preview: preview, lastActive: nil,
            isWorking: false, unread: false, pinned: false, pinOrder: nil, sectionName: nil, hidden: false,
            canonicalSessionId: nil, head: nil)
    }

    private let one = StoredAccount(url: "https://one.example.com", username: "me", cookies: [], label: "One")

    @Test func theRowsCarryTheCleanedAtMostEightyCharacterLine() {
        let long = String(repeating: "wander ", count: 40)
        let rows = WatchSyncRoster(account: one.key, bots: [
            bot("otto", preview: "**Dinner** is at `eight`."), bot("ivy", preview: nil), bot("wren", preview: "[SILENT]"),
            bot("juno", preview: long), bot("herald", preview: "[System note: cache warmed] Ready.")]).rows
        #expect(rows.map(\.preview) == ["Dinner is at eight.", nil, nil, WatchPreview.line(long), "Ready."])
        #expect(rows[3].preview.map { $0.count <= WatchPreview.maxLength } == true)
    }

    @Test func aChangedLineIsNewsToTheWatchButNoLineStaysQuiet() {
        let a = WatchSyncRoster(account: one.key, bots: [bot("otto", preview: "Hello.")]).rows
        let b = WatchSyncRoster(account: one.key, bots: [bot("otto", preview: "Hello again.")]).rows
        #expect(a != b)
        #expect(WatchSyncRoster(account: one.key, bots: [bot("otto", preview: nil)]).rows == WatchSyncRoster(account: one.key, bots: [bot("otto", preview: "  ")]).rows)
    }

    @Test func theLinesGoBeforeAnyRosterWhenTheHandoffIsOverTheBudget() throws {
        let saved = SavedAccounts(current: one.key, accounts: [one])
        let bots = (0..<30).map { bot("bot\($0)", preview: String(repeating: "word ", count: 20)) }
        let live = WatchSyncRoster(account: one.key, bots: bots)
        let full = WatchSync.handoff(saved: saved, roster: live)
        #expect(full.accounts[0].bots.allSatisfy { $0.preview != nil })
        let size = try full.encoded().count
        let fitted = WatchSync.fit(full, budget: size - 1)
        #expect(fitted.accounts[0].bots.count == 30 && fitted.accounts[0].bots.allSatisfy { $0.preview == nil })
        #expect(WatchSync.fit(full, budget: size).accounts[0].bots.allSatisfy { $0.preview != nil })   // it fits: untouched
        #expect(size < WatchSync.contextBudget)                                                          // 30 lines are well within it
    }

    /// #1149 v7: cutting the preview lines never removes a bot or what names its face, so no portrait goes missing.
    @Test func cuttingTheLinesKeepsEveryBotAndItsFaceKey() throws {
        let saved = SavedAccounts(current: one.key, accounts: [one])
        let bots = (0..<40).map { bot("bot\($0)", preview: String(repeating: "word ", count: 30)) }
        var full = WatchSync.handoff(saved: saved, roster: WatchSyncRoster(account: one.key, bots: bots))
        for i in full.accounts[0].bots.indices {
            full.accounts[0].bots[i].attention = true
            full.accounts[0].bots[i].attentionSession = "fixture-session-\(i)"
            full.accounts[0].bots[i].attentionObservedAt = 1
        }
        let fitted = WatchSync.fit(full, budget: try full.encoded().count - 1)
        #expect(fitted.accounts[0].bots.map(\.attentionObservedAt) == full.accounts[0].bots.map(\.attentionObservedAt))
        #expect(fitted.accounts[0].bots.map(\.attentionSession) == full.accounts[0].bots.map(\.attentionSession))
        #expect(fitted.accounts[0].bots.map(\.profile) == full.accounts[0].bots.map(\.profile))
        #expect(fitted.accounts[0].bots.map(\.faceKey) == full.accounts[0].bots.map(\.faceKey))
        #expect(fitted.accounts[0].bots.count == 40)
    }
}

@Suite("Watch asks the iPhone for faces") @MainActor struct WatchFaceResendTests {
    @Test func aRequestMakesTheIPhoneSendThoseFacesAgain() {
        let sync = WatchSync.shared
        let ask = [WatchFaceRequest(gateway: "parked-\(UUID().uuidString)", profile: "otto", faceKey: "k")]
        let key = WatchFaceLedger.key(gateway: ask[0].gateway, profile: "otto")
        #expect(sync.faces.isDue(key, faceKey: "k"))
        sync.watchLacks(ask)                                            // nothing recorded: still due
        #expect(sync.faces.isDue(key, faceKey: "k"))
        let message = WatchFaceRequest.message(ask)
        #expect(message.flatMap(WatchFaceRequest.items(in:)) == ask)    // what the watch sends is what the iPhone reads
    }
}
