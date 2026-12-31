import Foundation

/// Both owners use the same commit rule. Only an explicitly empty snapshot removes a file.
nonisolated enum SendStore {
    static func remove(_ file: URL) -> Bool {
        unlink(file.path) == 0 || errno == ENOENT
    }

    static func write<T: Encodable>(_ image: T?, to file: URL) -> Bool {
        do {
            if let image {
                let data = try JSONEncoder().encode(image)
                var folder = file.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                    attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                var values = URLResourceValues()
                values.isExcludedFromBackup = true
                try? folder.setResourceValues(values)
                try data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            } else {
                return remove(file)
            }
            return true
        } catch {
            AppLog.swallowed("send", "send store commit", error)
            return false
        }
    }
}
