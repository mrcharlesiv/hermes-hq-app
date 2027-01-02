// A memo saved just before an account switch must be there when its account comes back, even when its write finishes
// while the returning account is still reading the file. Each test makes the two meet at that exact moment.

import Foundation
import Synchronization
import Testing
@testable import HermesHQNative

@Suite("Memos across an account switch", .serialized)
@MainActor
struct MemoSwitchTests {
    /// Decoding one runs `whileReading` once: by then the read has the file's old bytes.
    private nonisolated struct Saved: Codable, Equatable, Sendable {
        static let whileReading = Mutex<(@Sendable () -> Void)?>(nil)
        var names: [String]

        init(_ names: [String]) { self.names = names }

        init(from decoder: any Decoder) throws {
            names = try decoder.container(keyedBy: CodingKeys.self).decode([String].self, forKey: .names)
            let run = Self.whileReading.withLock { hook in
                defer { hook = nil }
                return hook
            }
            run?()
        }
    }

    private func folder() -> URL {
        _ = VoiceTestStores.base
        let folder = MemoPaths.memos(MemoPaths.accountKey("switch-read-\(UUID().uuidString)"))
        MemoPaths.ensure(folder)
        return folder
    }

    /// Keeps queued writes waiting until the returned closure runs. It comes back once they are all on disk.
    private func holdWrites(in folder: URL) -> @Sendable () -> Void {
        let gate = DispatchSemaphore(value: 0)
        MemoDisk.writeMerged([String].self, to: folder.appending(path: "hold.json"), readBase: { _ in
            _ = gate.wait(timeout: .now() + 10)
            return nil
        }, merge: { $0 ?? [] })
        return {
            gate.signal()
            MemoDisk.flush()
        }
    }

    @Test func aWaveformSavedDuringTheReadIsNotMissed() throws {
        let folder = folder()
        defer { MemoPaths.removeFolderAsync(folder) }
        let file = folder.appending(path: "shapes.json")
        try JSONEncoder().encode(Saved(["old"])).write(to: file)

        let finishWrites = holdWrites(in: folder)
        MemoDisk.writeMerged(Saved.self, to: file, readBase: { _ in Saved(["old"]) }, merge: { Saved(($0?.names ?? []) + ["new"]) })
        Saved.whileReading.withLock { $0 = finishWrites }
        let read = MemoDisk.read(Saved.self, from: file)

        #expect(Saved.whileReading.withLock { $0 == nil }, "the write finished during the read")
        #expect(read == Saved(["old", "new"]), "the read missed the write that finished during it")
    }

    @Test func aDraftSavedDuringTheReadSurvivesTheNextSave() throws {
        _ = VoiceTestStores.base
        let accountId = "switch-draft-\(UUID().uuidString)"
        let key = MemoPaths.accountKey(accountId)
        defer { MemoPaths.purge(accountId: accountId) }
        let old = try VoiceTestStores.recording(accountId, seconds: 2)
        let new = try VoiceTestStores.recording(accountId, seconds: 3)
        let next = try VoiceTestStores.recording(accountId, seconds: 4)
        let file = MemoPaths.memos(key).appending(path: "drafts.json")
        try JSONEncoder().encode(["a|ivy|old": [MemoDraft(memo: old)]]).write(to: file)

        // A draft made before the account's drafts were read, then a switch away.
        let finishWrites = holdWrites(in: MemoPaths.memos(key))
        let leaving = MemoDraftStore(accountKey: key, asyncLoad: true)
        leaving.set(new, for: "a|ivy|new")
        leaving.flushPendingOffMainIfUnhydrated()

        // Back again: that draft reaches the disk while the returning store reads it.
        let loaded = MemoDisk.read([String: [MemoDraft]].self, from: file) { data in
            finishWrites()
            return MemoDraftStore.decodeDraftsMap(data)
        }
        let returning = MemoDraftStore(accountKey: key, asyncLoad: true)
        returning.applyLoaded(loaded ?? [:], changed: false)
        #expect(returning.draft(for: "a|ivy|old") == old)
        #expect(returning.draft(for: "a|ivy|new") == new, "the draft made just before the switch is back")

        // A save writes every draft the store knows, so one it missed would be gone for good.
        returning.set(next, for: "a|ivy|next")
        MemoDisk.flush()
        let relaunched = MemoDraftStore(accountKey: key)
        #expect(relaunched.draft(for: "a|ivy|old") == old)
        #expect(relaunched.draft(for: "a|ivy|new") == new)
        #expect(relaunched.draft(for: "a|ivy|next") == next)
    }
}
