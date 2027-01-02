import CryptoKit
import Foundation
import Security

/// The handoff from the iPhone (`WatchHandoff` JSON) in the watch's own Keychain item: its own service, readable after
/// the first unlock so a complication or a background refresh can use it, and on this watch only: it is not carried to
/// another watch by a backup. Only what the iPhone sent is stored; the watch never signs in itself. Faces arrive as
/// files beside it, not in the Keychain.
nonisolated struct WatchVault: Sendable {
    var service = "ai.hermes.hqnative.watch.handoff"
    var account = "short-lived"
    /// The first preview's item: it held refresh cookies and Cloudflare Access keys.
    static let earlierAccount = "current"

    static let accessible = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    /// How the stored item is protected (`kSecAttrAccessible`), nil when there is none.
    var protection: String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnAttributes as String: true,
                                                         kSecMatchLimit as String: kSecMatchLimitOne]) { _, new in new } as CFDictionary, &item)
        guard status == errSecSuccess, let found = item as? [String: Any] else { return nil }
        return found[kSecAttrAccessible as String] as? String
    }

    /// An item saved before the rule above (readable after the first unlock, free to travel) is read all the same and
    /// moved under the rule.
    func load() -> WatchHandoff? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecReturnAttributes as String: true,
                                                         kSecMatchLimit as String: kSecMatchLimitOne]) { _, new in new } as CFDictionary, &item)
        guard status == errSecSuccess, let found = item as? [String: Any], let data = found[kSecValueData as String] as? Data else { return nil }
        if found[kSecAttrAccessible as String] as? String != Self.accessible {
            SecItemUpdate(query as CFDictionary, [kSecAttrAccessible as String: Self.accessible] as CFDictionary)
        }
        return WatchHandoff.decode(data)
    }

    /// A readable empty handoff deletes the item; unreadable phone credentials are not a sign-out.
    @discardableResult func save(_ handoff: WatchHandoff) -> Bool {
        if handoff.accountsUnread == true, handoff.accounts.isEmpty { return true }
        guard !handoff.accounts.isEmpty else { return clear() }
        guard let data = try? handoff.encoded() else { return false }
        let changes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: Self.accessible]
        var status = SecItemUpdate(query as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(changes) { _, new in new } as CFDictionary, nil) }
        return status == errSecSuccess
    }

    /// Deletes what the first preview stored. Run at every start; it does nothing once the item is gone.
    func removeEarlier() {
        var old = self
        old.account = Self.earlierAccount
        old.clear()
    }

    @discardableResult func clear() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}

/// Bots' faces as the iPhone draws them (120 px PNGs), one file per profile, in the watch app's own container.
nonisolated enum WatchFaces {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BotFaces", isDirectory: true)
    }

    /// A profile name as a file name: anything but letters, digits, `-` and `_` is replaced.
    static func url(profile: String) -> URL {
        let safe = String(profile.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return folder.appendingPathComponent(safe + ".png")
    }

    /// A gateway's faces live in a folder of their own (its id hashed into a name): two gateways can have a bot with
    /// the same profile name and different faces.
    static func folder(gateway: String) -> URL {
        let digest = SHA256.hash(data: Data(gateway.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(digest, isDirectory: true)
    }

    static func url(profile: String, gateway: String?) -> URL {
        guard let gateway, !gateway.isEmpty else { return url(profile: profile) }
        let safe = String(profile.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" })
        return folder(gateway: gateway).appendingPathComponent(safe + ".png")
    }

    /// Never borrow a flat legacy face for a named gateway: its owner is unknown.
    static func url(ifPresent profile: String, gateway: String? = nil) -> URL? {
        let target = url(profile: profile, gateway: gateway)
        return FileManager.default.fileExists(atPath: target.path) ? target : nil
    }

    static func matches(profile: String, gateway: String, faceKey: String) -> Bool {
        let target = url(profile: profile, gateway: gateway)
        return FileManager.default.fileExists(atPath: target.path)
            && (try? String(contentsOf: target.appendingPathExtension("version"), encoding: .utf8)) == faceKey
    }

    /// Where this gateway's own face is or will be. Never nil: a bot whose face hasn't arrived
    /// still has an address, so its portrait view asks again when the file lands.
    static func expected(profile: String, gateway: String? = nil) -> URL {
        url(ifPresent: profile, gateway: gateway) ?? url(profile: profile, gateway: gateway)
    }

    /// A gateway the iPhone no longer has: its faces go.
    static func prune(keeping gateways: Set<String>) {
        let keep = Set(gateways.map { folder(gateway: $0).lastPathComponent })
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for entry in entries where (try? entry.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            && !keep.contains(entry.lastPathComponent) {
            try? FileManager.default.removeItem(at: entry)
        }
    }

    @discardableResult static func store(_ file: URL, profile: String, gateway: String? = nil, faceKey: String? = nil) -> Bool {
        let target = url(profile: profile, gateway: gateway)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: file).write(to: target, options: .atomic)
            let version = target.appendingPathExtension("version")
            if let faceKey { try faceKey.write(to: version, atomically: true, encoding: .utf8) }
            else { try? FileManager.default.removeItem(at: version) }
            return true
        } catch { return false }
    }

    static func removeAll() { try? FileManager.default.removeItem(at: folder) }
}
