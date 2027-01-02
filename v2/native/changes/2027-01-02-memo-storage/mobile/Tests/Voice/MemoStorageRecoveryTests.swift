// Voice drafts keep their place on disk through a fast account switch, an edit made before the saved list loads, a
// failed write and cleanup (audit I12 and I13). Invented recordings only.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("Memo storage recovery", .serialized)
@MainActor
struct MemoStorageRecoveryTests {
    private let scope = "acct|ivy|design"
    private var stores: MemoAccountStores { .shared }

    /// Nobody signed in, and a fresh account's id.
    private func account(_ name: String) -> String {
        _ = VoiceTestStores.base
        stores.deactivate(purge: false)
        return "\(name)-\(UUID().uuidString)"
    }

    private func cleanUp(_ accountId: String) {
        MemoDisk.afterRead.withLock { $0 = nil }
        stores.deactivate(purge: false)
        MemoPaths.purge(accountId: accountId)
        MemoDisk.flush()
    }

    private func file(_ accountId: String, _ name: String = "drafts.json") -> URL {
        MemoPaths.memos(MemoPaths.accountKey(accountId)).appending(path: name)
    }

    private func seed(_ drafts: [String: [MemoDraft]], _ accountId: String) throws {
        try JSONEncoder().encode(drafts).write(to: file(accountId), options: .atomic)
    }

    private func saved(_ accountId: String) throws -> [String: [MemoDraft]] {
        try JSONDecoder().decode([String: [MemoDraft]].self, from: Data(contentsOf: file(accountId)))
    }

    /// Two days old: past the cleanup's one day.
    private func age(_ memos: MemoFile...) throws {
        let old = Date(timeIntervalSinceNow: -2 * 86_400)
        for memo in memos {
            let url = URL(fileURLWithPath: memo.path)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.deletingLastPathComponent().path)
        }
    }

    private func permissions(_ mode: Int, _ url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
    }

    /// The saved list can be read but not replaced, by an atomic write or a plain one.
    private func refuseWrites(_ refuse: Bool, _ accountId: String) throws {
        try permissions(refuse ? 0o400 : 0o600, file(accountId))
        try permissions(refuse ? 0o500 : 0o700, file(accountId).deletingLastPathComponent())
    }

    private func exists(_ memo: MemoFile) -> Bool { FileManager.default.fileExists(atPath: memo.path) }

    /// The saved list as the next launch finds it, oldest take last.
    private func reopened(_ accountId: String) async -> MemoDraftStore? {
        stores.deactivate(purge: false)
        MemoDisk.flush()
        stores.activate(accountId: accountId)
        await stores.sweepTask?.value
        return stores.drafts
    }

    // MARK: I12: a read that began before a save

    @Test func aReadThatBeganBeforeASaveFindsWhatWasSaved() async throws {
        let id = account("stale-read")
        defer { cleanUp(id) }
        let old = try VoiceTestStores.recording(id), fresh = try VoiceTestStores.recording(id, seconds: 3)
        let third = try VoiceTestStores.recording(id, seconds: 4)
        let other = "acct|ivy|travel", last = "acct|ivy|garden"
        let peaks = Array(repeating: 0.75, count: 48)
        try seed([scope: [MemoDraft(memo: old, text: "blue")]], id)

        // The reader has its copy of the old file; the save then lands and its pending change is gone from memory.
        let draftsFile = file(id), shapesFile = file(id, "shapes.json")
        let done = Mutex(Set<String>())
        MemoDisk.afterRead.withLock {
            $0 = { url in
                guard url.path == draftsFile.path || url.path == shapesFile.path,
                      done.withLock({ $0.insert(url.path).inserted }) else { return }
                if url.path == draftsFile.path {
                    MemoDisk.writeMerged([String: [MemoDraft]].self, to: url, readBase: { try MemoDraftFile.read($0) }, merge: {
                        MemoDraftEdit.replay([.front([MemoDraft(memo: fresh, text: "red")], scope: other, keepsText: false)], onto: $0 ?? [:])
                    })
                } else {
                    MemoDisk.write(["/g/fresh.m4a": MemoShape(peaks: peaks, seconds: 3, at: 100)], to: url)
                }
                MemoDisk.flush()
            }
        }
        stores.activate(accountId: id)
        await stores.sweepTask?.value
        let interrupted = done.withLock { $0.count }
        #expect(interrupted == 2, "both files were saved in the middle of their read")
        #expect(stores.drafts?.draft(for: other) == fresh)
        #expect(stores.shapes?.shape(for: "/g/fresh.m4a")?.peaks == peaks)

        // A later save in another chat keeps the whole list.
        stores.drafts?.set(third, for: last)
        let drafts = try #require(await reopened(id))
        #expect(drafts.draft(for: scope) == old && drafts.text(for: scope) == "blue")
        #expect(drafts.draft(for: other) == fresh && drafts.text(for: other) == "red")
        #expect(drafts.draft(for: last) == third)
        #expect(stores.shapes?.shape(for: "/g/fresh.m4a")?.peaks == peaks)
        #expect(exists(old) && exists(fresh) && exists(third))
    }

    @Test func aFailedSaveStaysInMemoryUntilItLands() async throws {
        let id = account("failed-save"), elsewhere = "elsewhere-\(UUID().uuidString)"
        let old = try VoiceTestStores.recording(id), fresh = try VoiceTestStores.recording(id, seconds: 3)
        let third = try VoiceTestStores.recording(id, seconds: 4)
        defer {
            try? refuseWrites(false, id)
            cleanUp(id)
            MemoPaths.purge(accountId: elsewhere)
        }
        try seed([scope: [MemoDraft(memo: old, text: "blue")]], id)

        // Added and left before loading, with the disk refusing the write.
        try refuseWrites(true, id)
        stores.activate(accountId: id)
        stores.drafts?.set(fresh, for: scope)
        stores.deactivate(purge: false)
        MemoDisk.flush()
        #expect(try saved(id)[scope]?.map(\.memo) == [old], "the write failed")
        stores.activate(accountId: elsewhere)
        stores.deactivate(purge: false)
        stores.activate(accountId: id)
        await stores.sweepTask?.value
        #expect(stores.drafts?.draft(for: scope) == fresh, "the unsaved change is still found")

        // So does a whole-list save that fails.
        stores.drafts?.set(third, for: scope)
        MemoDisk.flush()
        #expect(try MemoDraftStore.readDraftsMap(from: file(id))[scope]?.map(\.memo) == [third, fresh, old])

        // Writes work again: it lands by itself.
        try refuseWrites(false, id)
        #expect(await waitUntil(timeout: .seconds(20)) { (try? saved(id)[scope]?.map(\.memo)) == [third, fresh, old] })
        #expect(try saved(id)[scope]?.last?.text == "blue")
    }

    @Test func signOutCancelsASaveThatIsWaitingToBeTriedAgain() async throws {
        let id = account("failed-then-out")
        let folder = file(id).deletingLastPathComponent()
        let old = try VoiceTestStores.recording(id), fresh = try VoiceTestStores.recording(id, seconds: 3)
        defer {
            try? refuseWrites(false, id)
            cleanUp(id)
        }
        try seed([scope: [MemoDraft(memo: old)]], id)
        try refuseWrites(true, id)
        stores.activate(accountId: id)
        stores.drafts?.set(fresh, for: scope)
        stores.deactivate(purge: false)
        MemoDisk.flush()
        try refuseWrites(false, id)
        MemoPaths.purge(accountId: id)
        try await Task.sleep(for: .milliseconds(900))   // past the first retry
        MemoDisk.flush()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try MemoDraftStore.readDraftsMap(from: file(id)).isEmpty)
    }

    // MARK: I13: edits before the saved list loads

    @Test(arguments: [false, true], [false, true])
    func aTakeAddedBeforeLoadingJoinsTheSavedOnes(returned: Bool, leavesEarly: Bool) async throws {
        let id = account("early")
        defer { cleanUp(id) }
        let one = try VoiceTestStores.recording(id), two = try VoiceTestStores.recording(id, seconds: 3)
        let fresh = try VoiceTestStores.recording(id, seconds: 4)
        try seed([scope: [MemoDraft(memo: two, text: "blue"), MemoDraft(memo: one, text: "green")]], id)
        try age(one, two)

        stores.activate(accountId: id)
        #expect(stores.drafts?.draft(for: scope) == nil, "nothing has loaded yet")
        if returned {
            stores.drafts?.restore([MemoDraft(memo: fresh, text: "red")], for: scope)
        } else {
            stores.drafts?.set(fresh, for: scope)
        }
        if leavesEarly {
            stores.deactivate(purge: false)
            stores.activate(accountId: id)
        }
        await stores.sweepTask?.value
        #expect(exists(one) && exists(two) && exists(fresh), "cleanup knows the loaded takes")

        let drafts = try #require(await reopened(id))
        #expect(try saved(id)[scope] == [MemoDraft(memo: fresh, text: returned ? "red" : nil),
                                          MemoDraft(memo: two, text: "blue"), MemoDraft(memo: one, text: "green")])
        #expect(drafts.paths == [one.path, two.path, fresh.path])
        #expect(exists(one) && exists(two) && exists(fresh))
    }

    /// The app can go away before the list loads, with no account switch to save anything.
    @Test func anEarlyTakeIsSavedEvenIfTheListNeverLoads() async throws {
        let id = account("never-loaded"), key = MemoPaths.accountKey(id)
        defer { cleanUp(id) }
        let old = try VoiceTestStores.recording(id), fresh = try VoiceTestStores.recording(id, seconds: 3)
        let gone = try VoiceTestStores.recording(id, seconds: 4)
        try seed([scope: [MemoDraft(memo: old, text: "blue")]], id)
        var store: MemoDraftStore? = MemoDraftStore(accountKey: key, asyncLoad: true)
        store?.set(fresh, for: scope)
        store?.set(gone, for: scope)
        store?.set(nil, for: scope)
        MemoDisk.flush()
        store = nil
        let expected = [MemoDraft(memo: fresh), MemoDraft(memo: old, text: "blue")]
        #expect(try saved(id)[scope] == expected, "on disk, with nothing left in memory")
        let next = MemoDraftStore(accountKey: key)
        #expect(next.draft(for: scope) == fresh && next.paths == [fresh.path, old.path])
    }

    /// A load holds the edits made before it read; only later ones are made again on it.
    @Test func aLoadMakesEachEarlyEditOnce() async throws {
        let id = account("once"), key = MemoPaths.accountKey(id), bare = "acct|ivy|"
        defer { cleanUp(id) }
        let old = try VoiceTestStores.recording(id), moved = try VoiceTestStores.recording(id, seconds: 3)
        let late = try VoiceTestStores.recording(id, seconds: 4)
        try seed([scope: [MemoDraft(memo: old, text: "blue")]], id)
        for savedFirst in [false, true] {
            let store = MemoDraftStore(accountKey: key, asyncLoad: true)
            store.set(moved, for: bare)
            #expect(store.draft(for: scope) == moved, "follows the chat once it knows its id")
            store.restore([MemoDraft(memo: moved, text: "red")], for: bare)
            if savedFirst { MemoDisk.flush() }
            let loaded = try MemoDraftStore.loadFromDisk(file: file(id))
            store.set(late, for: scope)
            store.applyLoaded(loaded)
            let expected = [scope: [MemoDraft(memo: late), MemoDraft(memo: moved), MemoDraft(memo: old, text: "blue")],
                            bare: [MemoDraft(memo: moved, text: "red")]]
            #expect(store.draft(for: scope) == late && store.text(for: scope) == nil)
            #expect(store.take(scope) == late)
            #expect(store.draft(for: scope) == moved && store.text(for: scope) == nil, "made twice, it would say red")
            store.restore([MemoDraft(memo: late)], for: scope)
            MemoDisk.flush()
            #expect(try saved(id) == expected)
            try seed([scope: [MemoDraft(memo: old, text: "blue")]], id)
        }
    }

    @Test func earlyRemovalsAndDuplicatesFollowTheRecording() async throws {
        let id = account("identity")
        defer { cleanUp(id) }
        let one = try VoiceTestStores.recording(id), two = try VoiceTestStores.recording(id, seconds: 3)
        let removed = try VoiceTestStores.recording(id, seconds: 4), sent = try VoiceTestStores.recording(id, seconds: 5)
        try seed([scope: [MemoDraft(memo: two, text: "blue"), MemoDraft(memo: one, text: "green")]], id)
        try age(one, two)

        stores.activate(accountId: id)
        stores.drafts?.set(removed, for: scope)
        stores.drafts?.set(nil, for: scope)               // Remove on its chip
        stores.drafts?.set(sent, for: scope)
        #expect(stores.drafts?.take(scope) == sent)        // sent
        stores.drafts?.set(one, for: scope)                // already saved here: moves to the front with its words
        await stores.sweepTask?.value
        #expect(stores.drafts?.text(for: scope) == "green")
        _ = await reopened(id)
        #expect(try saved(id)[scope] == [MemoDraft(memo: one, text: "green"), MemoDraft(memo: two, text: "blue")])
        #expect(!exists(removed) && exists(sent))
    }

    @Test func editsFollowTheRecordingAndKeepTheOtherTakes() {
        func draft(_ name: String, _ text: String? = nil) -> MemoDraft {
            MemoDraft(memo: MemoFile(path: "/new/memos/k/\(name)/voice-memo.m4a", seconds: 1, peaks: [], mime: "audio/x-m4a"), text: text)
        }
        var moved = draft("a", "green")
        moved.memo.path = "/old/memos/k/a/voice-memo.m4a"   // saved before iOS moved the app's container
        let bare = "acct|ivy|"
        let base = [scope: [draft("b", "blue"), moved], bare: [draft("c")]]
        let edits: [MemoDraftEdit] = [
            .front([draft("x")], scope: bare, keepsText: true),
            .moved(paths: [draft("x").memo.path], from: bare, to: scope),
            .front([draft("y", "red")], scope: bare, keepsText: false),
            .front([draft("a")], scope: scope, keepsText: true),
            .clearedText(path: draft("b").memo.path, scope: scope),
            .front([draft("z")], scope: scope, keepsText: true),
            .removed(path: draft("z").memo.path, scope: scope),
        ]
        let edited = MemoDraftEdit.replay(edits, onto: base)
        #expect(edited == [scope: [draft("a", "green"), draft("x"), draft("b")], bare: [draft("y", "red"), draft("c")]])
    }

    @Test func signOutBeforeLoadingLeavesNothing() async throws {
        let id = account("early-out")
        defer { cleanUp(id) }
        let old = try VoiceTestStores.recording(id), fresh = try VoiceTestStores.recording(id, seconds: 3)
        try seed([scope: [MemoDraft(memo: old)]], id)
        stores.activate(accountId: id)
        stores.drafts?.set(fresh, for: scope)
        stores.deactivate(purge: true)
        stores.activate(accountId: id)
        await stores.sweepTask?.value
        #expect(stores.drafts?.all.isEmpty == true)
        #expect(!exists(old) && !exists(fresh))
    }

    // MARK: Cleanup waits for what it can't read

    @Test func aListThatCannotBeReadYetIsKeptAndLoadedLater() async throws {
        let id = account("locked")
        defer {
            try? permissions(0o600, file(id))
            cleanUp(id)
        }
        let old = try VoiceTestStores.recording(id), orphan = try VoiceTestStores.recording(id, seconds: 3)
        let fresh = try VoiceTestStores.recording(id, seconds: 4)
        try seed([scope: [MemoDraft(memo: old, text: "blue")]], id)
        try age(old, orphan)
        try permissions(0o000, file(id))

        stores.activate(accountId: id)
        stores.drafts?.set(fresh, for: scope)
        try await Task.sleep(for: .milliseconds(400))
        #expect(stores.drafts?.draft(for: scope) == fresh, "usable meanwhile")
        #expect(exists(old) && exists(orphan), "nothing is swept")

        // Leaving now must not replace the list with only the new take.
        stores.deactivate(purge: false)
        MemoDisk.flush()
        stores.activate(accountId: id)
        try permissions(0o600, file(id))
        #expect(await waitUntil(timeout: .seconds(20)) { stores.drafts?.paths == [old.path, fresh.path] })
        await stores.sweepTask?.value
        #expect(!exists(orphan), "cleanup runs once the list is known")
        MemoDisk.flush()
        #expect(try saved(id)[scope] == [MemoDraft(memo: fresh), MemoDraft(memo: old, text: "blue")],
                "loading the unlocked list queues the merged save without waiting for a retry or another launch")
        _ = await reopened(id)
        #expect(try saved(id)[scope] == [MemoDraft(memo: fresh), MemoDraft(memo: old, text: "blue")])
        #expect(exists(old) && exists(fresh))
    }

    /// A recording's folder that can't be opened now is not a recording that is gone.
    @Test func aRecordingThatCannotBeCheckedIsNeitherDroppedNorSwept() async throws {
        let id = account("unchecked")
        let listed = try VoiceTestStores.recording(id), unlisted = try VoiceTestStores.recording(id, seconds: 3)
        let gone = try VoiceTestStores.recording(id, seconds: 4), orphan = try VoiceTestStores.recording(id, seconds: 5)
        let closed = [listed, unlisted].map { URL(fileURLWithPath: $0.path).deletingLastPathComponent() }
        defer {
            for folder in closed { try? permissions(0o700, folder) }
            cleanUp(id)
        }
        try seed([scope: [MemoDraft(memo: listed, text: "blue"), MemoDraft(memo: gone)]], id)
        try age(listed, unlisted, orphan)
        try FileManager.default.removeItem(atPath: gone.path)
        for folder in closed { try permissions(0o000, folder) }
        #expect(MemoPaths.located(listed.path) == listed.path)
        #expect(MemoPaths.located(gone.path) == nil)

        stores.activate(accountId: id)
        await stores.sweepTask?.value
        MemoDisk.flush()
        for folder in closed { try permissions(0o700, folder) }
        #expect(exists(listed) && exists(unlisted))
        #expect(!exists(orphan), "cleanup still ran")
        #expect(try saved(id)[scope] == [MemoDraft(memo: listed, text: "blue")], "only the one that is gone left the list")
    }

    @Test func aDamagedListIsSetAsideAndItsRecordingsStay() async throws {
        let id = account("damaged")
        defer { cleanUp(id) }
        let old = try VoiceTestStores.recording(id), fresh = try VoiceTestStores.recording(id, seconds: 3)
        try Data("{\"acct|ivy".utf8).write(to: file(id))
        try age(old)
        stores.activate(accountId: id)
        await stores.sweepTask?.value
        stores.drafts?.set(fresh, for: scope)
        let drafts = try #require(await reopened(id))
        #expect(drafts.draft(for: scope) == fresh, "new drafts are saved")
        #expect(exists(old), "a recording only the damaged list may name stays")
        let names = try FileManager.default.contentsOfDirectory(atPath: file(id).deletingLastPathComponent().path)
        #expect(names.filter { $0.hasPrefix("drafts-damaged") }.count == 1)
    }

    @Test func cleanupKeepsQueuedTakesAndWaitsForAQueueItCannotRead() async throws {
        let id = account("queued")
        let queueFile = QueueStash.file(accountId: id, base: nil)
        defer {
            cleanUp(id)
            QueueStash.shared.purge(accountId: id)
            QueueStash.shared.flush()
        }
        let queued = try VoiceTestStores.recording(id), orphan = try VoiceTestStores.recording(id, seconds: 3)
        try age(queued, orphan)
        try FileManager.default.createDirectory(at: queueFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{".utf8).write(to: queueFile)
        #expect(QueueStash.sweepPaths(accountId: id) == nil)
        stores.activate(accountId: id)
        await stores.sweepTask?.value
        #expect(exists(queued) && exists(orphan))

        try FileManager.default.removeItem(at: queueFile)
        let owner = NSObject()
        _ = QueueStash.shared.claim(accountId: id, scope: scope, owner: owner)
        QueueStash.shared.update(accountId: id, scope: scope, profile: "ivy", owner: owner,
                                 items: [QueuedMessage(id: "q1", text: "", memo: queued)], parked: true)
        QueueStash.shared.flush()
        _ = await reopened(id)
        #expect(exists(queued), "a queued take is still wanted")
        #expect(!exists(orphan))
    }
}
