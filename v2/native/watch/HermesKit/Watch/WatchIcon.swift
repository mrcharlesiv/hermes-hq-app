import Foundation
import Security
#if os(watchOS)
import WidgetKit
#endif

// The complication wears the icon the iPhone wears (#1149). The iPhone puts the icon's name in the handoff
// (`WatchHandoff.icon`: `AppIcons.handoffName`, "AppIcon" or "AppIcon-Matrix-Dark"); the watch app writes it with
// `WatchIconStore`, and the complication reads it from the same place. The pictures are in the complication's own
// asset catalog (`wc-<icon>-light|dark|tint`, v2/scripts/workspace.py): the catalog's icon sets
// scaled to 120 px. Compiled into the iPhone app, the watch app and the complication.
//
// Where it is kept: the watch app and its complication are two processes with two containers and no App Group (the
// App IDs have none; adding one needs new profiles for both). The two share a Keychain access group instead:
// `$(AppIdentifierPrefix)ai.hermes.hqnative.watch.shared`, which every profile's `TEAM.*` already covers.

nonisolated enum WatchIcon {
    /// The app's own icon (`AppIconChoice.primary`); also what a watch uses before the iPhone has said anything.
    static let primary = "AppIcon"

    /// Every icon the complication has pictures for: `AppIconChoice.all` (the iPhone's tests check it).
    static let ids = [
        "AppIcon",
        "AppIcon-Lagoon",
        "AppIcon-Mint",
        "AppIcon-Ember",
        "AppIcon-Rose",
        "AppIcon-Slate",
        "AppIcon-Halo",
        "AppIcon-Hermes",
        "AppIcon-Feather",
        "AppIcon-Pearl",
        "AppIcon-BlackWhite",
        "AppIcon-Shapes",
        "AppIcon-Matrix",
        "AppIcon-Robot",
        "AppIcon-Flux",
        "AppIcon-Afterimage",
        "AppIcon-ReplyCut",
        "AppIcon-Turntaking",
        "AppIcon-Swoop",
        "AppIcon-Silhouette",
    ]

    enum Look: Hashable, Sendable { case automatic, light, dark }

    /// The icon and look a name from the iPhone stands for. Nil, empty or a name this build has no picture for (an icon
    /// added to a newer iPhone app) is the app's own icon.
    static func parse(_ name: String?) -> (id: String, look: Look) {
        guard let name, !name.isEmpty else { return (primary, .automatic) }
        for (suffix, look) in [("-Light", Look.light), ("-Dark", .dark)] where name.hasSuffix(suffix) {
            let id = String(name.dropLast(suffix.count))
            if ids.contains(id) { return (id, look) }
        }
        return (ids.contains(name) ? name : primary, .automatic)
    }

    /// The image in the complication's catalog. `tinted`: the greyscale one for faces that tint (accented, vibrant).
    /// A watch face is dark, so an icon that follows the phone's appearance is drawn in its dark look; a pinned one keeps its look.
    static func assetName(_ name: String?, tinted: Bool) -> String {
        let (id, look) = parse(name)
        return "wc-\(id)-" + (tinted ? "tint" : look == .light ? "light" : "dark")
    }

    /// The most of a name the watch keeps: a longer one is not an icon name.
    static let maxLength = 64
}

/// Where the icon's name is kept between the watch app and the complication.
nonisolated protocol WatchIconStorage: Sendable {
    func read() -> String?
    func write(_ name: String)
}

nonisolated struct WatchIconStore: Sendable {
    var storage: any WatchIconStorage = WatchIconKeychain()

    /// The name the iPhone last sent; nil before it ever did.
    func current() -> String? { storage.read() }

    /// Keeps what the iPhone sent. nil (an iPhone without the field) changes nothing. True when it differs from what was
    /// kept, which is when the complication has to be drawn again.
    @discardableResult func record(_ name: String?) -> Bool {
        guard let name, !name.isEmpty, name.count <= WatchIcon.maxLength, name != storage.read() else { return false }
        storage.write(name)
        return true
    }

    /// `record`, then asks WidgetKit to draw the complications again when the icon changed. Only the watch has them.
    @discardableResult func take(_ name: String?, reload: () -> Void = Self.reloadComplications) -> Bool {
        guard record(name) else { return false }
        reload()
        return true
    }

    static func reloadComplications() {
        #if os(watchOS)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

/// One generic-password item in the shared Keychain group, readable after the first unlock (a complication draws while locked).
nonisolated struct WatchIconKeychain: WatchIconStorage {
    var service = "ai.hermes.hqnative.watch.icon"
    /// The access group's name after the team's prefix (the entitlement in WatchApp/ and WatchComplication/).
    static let groupName = "ai.hermes.hqnative.watch.shared"
    /// nil: the item is kept in the process's own group (tests).
    var shared = true

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: "icon"]
    }

    func read() -> String? {
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { _, new in new } as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func write(_ name: String) {
        let changes: [String: Any] = [kSecValueData as String: Data(name.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        if SecItemUpdate(query as CFDictionary, changes as CFDictionary) == errSecSuccess { return }
        var add = query.merging(changes) { _, new in new }
        if shared, let team = Self.teamPrefix() { add[kSecAttrAccessGroup as String] = team + "." + Self.groupName }
        let status = SecItemAdd(add as CFDictionary, nil)
        if status != errSecSuccess, add[kSecAttrAccessGroup as String] != nil {
            // The group isn't in this build's entitlements: kept in the app's own group (the complication won't see it).
            add[kSecAttrAccessGroup as String] = nil
            _ = SecItemAdd(add as CFDictionary, nil)
        }
    }

    /// The team's prefix, read from where the system puts a new item ("TEAMID.bundle.id"); nil when the build isn't signed with one.
    static func teamPrefix() -> String? {
        let probe: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "ai.hermes.hqnative.watch.probe",
                                    kSecAttrAccount as String: "probe"]
        SecItemDelete(probe as CFDictionary)
        var item: CFTypeRef?
        let status = SecItemAdd(probe.merging([kSecReturnAttributes as String: true]) { _, new in new } as CFDictionary, &item)
        defer { SecItemDelete(probe as CFDictionary) }
        guard status == errSecSuccess, let attributes = item as? [String: Any], let group = attributes[kSecAttrAccessGroup as String] as? String,
              let prefix = group.split(separator: ".").first, prefix.count == 10, prefix.allSatisfy({ $0.isNumber || ($0.isUppercase && $0.isLetter) }) else { return nil }
        return String(prefix)
    }
}
