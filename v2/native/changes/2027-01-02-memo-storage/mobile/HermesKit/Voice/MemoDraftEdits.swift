// What someone does to a chat's voice drafts, by recording. Edits made before the saved list has loaded are kept in
// order and made on that list, so the takes already saved there stay.

import Foundation

nonisolated enum MemoDraftEdit: Sendable {
    /// In front, in this order. `keepsText`: a recording already in the list keeps the words saved with it.
    case front([MemoDraft], scope: String, keepsText: Bool)
    /// Removed, or taken to be sent.
    case removed(path: String, scope: String)
    case clearedText(path: String, scope: String)
    /// Drafts kept before the chat knew its id follow it there.
    case moved(paths: [String], from: String, to: String)

    /// A recording's place under memos/, which stays the same when iOS moves the app's container.
    static func identity(_ path: String) -> String {
        guard let range = path.range(of: "/memos/", options: .backwards) else { return path }
        return String(path[range.upperBound...])
    }

    func apply(to drafts: inout [String: [MemoDraft]]) {
        switch self {
        case .front(let items, let scope, let keepsText):
            let list = drafts[scope] ?? []
            let ids = Set(items.map { Self.identity($0.memo.path) })
            let front = items.map { item -> MemoDraft in
                guard keepsText else { return item }
                var item = item
                let id = Self.identity(item.memo.path)
                item.text = list.first { Self.identity($0.memo.path) == id }?.text
                return item
            }
            drafts[scope] = front + list.filter { !ids.contains(Self.identity($0.memo.path)) }
        case .removed(let path, let scope):
            let id = Self.identity(path)
            let list = (drafts[scope] ?? []).filter { Self.identity($0.memo.path) != id }
            drafts[scope] = list.isEmpty ? nil : list
        case .clearedText(let path, let scope):
            let id = Self.identity(path)
            guard var list = drafts[scope], let index = list.firstIndex(where: { Self.identity($0.memo.path) == id }) else { return }
            list[index].text = nil
            drafts[scope] = list
        case .moved(let paths, let from, let to):
            let ids = Set(paths.map(Self.identity))
            let list = drafts[from] ?? []
            let moving = list.filter { ids.contains(Self.identity($0.memo.path)) }
            guard !moving.isEmpty else { return }
            let left = list.filter { !ids.contains(Self.identity($0.memo.path)) }
            drafts[from] = left.isEmpty ? nil : left
            drafts[to] = moving + (drafts[to] ?? []).filter { !ids.contains(Self.identity($0.memo.path)) }
        }
    }

    /// The edits in order on `base`, whose other takes stay.
    static func replay(_ edits: [MemoDraftEdit], onto base: [String: [MemoDraft]]) -> [String: [MemoDraft]] {
        var drafts = base
        for edit in edits { edit.apply(to: &drafts) }
        return drafts
    }
}

/// The saved drafts file. "Not there" and "can't be read now" are different answers: only the first is an empty list.
nonisolated enum MemoDraftFile {
    private static let damagedPrefix = "drafts-damaged"

    /// nil: nothing is saved. Throws when the file is there but can't be read (the phone hasn't been unlocked yet).
    /// A file that no longer decodes is set aside, so new drafts can be saved and nothing overwrites it.
    static func read(_ file: URL) throws -> [String: [MemoDraft]]? {
        guard let data = try MemoDisk.bytes(at: file) else { return nil }
        if let drafts = decode(data) { return drafts }
        return try MemoDisk.withFileLock {
            // A save may have replaced it since.
            guard let now = try MemoDisk.bytes(at: file) else { return nil }
            if let drafts = decode(now) { return drafts }
            let aside = file.deletingLastPathComponent().appending(path: "\(damagedPrefix)-\(UUID().uuidString).json")
            try FileManager.default.moveItem(at: file, to: aside)
            AppLog.note("send", "memo drafts: the saved list didn't decode; set aside, and old recordings are kept")
            return nil
        }
    }

    /// Some recordings may be listed only in a file that was set aside: they aren't known to be unused.
    static func hasDamagedList(beside file: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: file.deletingLastPathComponent().path) else { return true }
        return names.contains { $0.hasPrefix(damagedPrefix) }
    }

    private static func decode(_ data: Data) -> [String: [MemoDraft]]? {
        let decoder = JSONDecoder()
        if let lists = try? decoder.decode([String: [MemoDraft]].self, from: data) { return lists }
        return (try? decoder.decode([String: MemoFile].self, from: data))?.mapValues { [MemoDraft(memo: $0)] }
    }
}
