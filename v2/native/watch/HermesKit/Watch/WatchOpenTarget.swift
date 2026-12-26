import Foundation
import CryptoKit

/// v3 stored occurrence. No arguments, title, URL or decision payload enters Handoff.
nonisolated struct WatchCardLocator: Hashable, Sendable, Codable {
    let row: Int
    let call: String
    let revision: String

    init?(row: Int, call: String, revision: String) {
        guard row >= 0, !call.isEmpty, call.utf8.count <= 256,
              call.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._:-".unicodeScalars.contains($0)) }),
              revision.count == 64, revision.allSatisfy({ $0.isHexDigit }) else { return nil }
        self.row = row; self.call = call; self.revision = revision
    }

    static func revision(name: String, arguments: Any?) -> String {
        var object: Any = arguments ?? [:]
        if let text = object as? String, let data = text.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) { object = parsed }
        let canonical = (try? JSONSerialization.data(withJSONObject: ["name": name, "arguments": object], options: [.sortedKeys])) ?? Data()
        return SHA256.hash(data: canonical).map { String(format: "%02x", $0) }.joined()
    }

    static func revision(call: [String: Any]) -> String {
        let function = call["function"] as? [String: Any]
        return revision(name: (function?["name"] ?? call["name"]) as? String ?? "",
                        arguments: function?["arguments"] ?? call["arguments"] ?? call["args"])
    }
}

// "Open on iPhone" (#1149 v4): where on the iPhone a watch element leads, and the Handoff activity that carries it.
//
// The watch advertises an `NSUserActivity` of `activityType` while its "Open on iPhone" card is on screen. The iPhone
// offers it as the HQ icon at the bottom of the Lock Screen and in the app switcher; opening it from there
// goes through `AppDelegate.scene(_:continue:)`, which reads this target back and opens the right chat on the right
// gateway, scrolled to the message when the iPhone has it. Foundation only: compiled into the watch and the iPhone.

nonisolated struct WatchOpenTarget: Equatable, Sendable {
    /// Listed in the iPhone's `NSUserActivityTypes` (App/Info.plist).
    static let activityType = "ai.hermes.hq.watch.open-chat"
    static let version = 3

    /// `StoredAccount.key` of the gateway the watch is on; nil: whichever the iPhone is on.
    var gateway: String?
    /// The bot's profile name.
    var profile: String
    /// The stored id of the chat (a bot's Bot Chat, or a thread).
    var session: String?
    /// The stored row of the message, from the watch's `row-<id>`.
    var row: Int?
    var ownerBinding: String? = nil
    /// Opaque request reference only. Handoff never carries an answer or authorization.
    var reviewRequest: String? = nil
    var card: WatchCardLocator? = nil
    /// Local receiver capability from the paired phone, not routing authority.
    var receiverVersion = 3
    var canHandoff: Bool {
        gateway != nil && session != nil && ownerBinding.flatMap(UUID.init(uuidString:)) != nil
            && (card == nil || receiverVersion >= 3)
    }

    private enum Key {
        static let version = "v", gateway = "gateway", profile = "profile", session = "session", row = "row"
    }

    var userInfo: [String: Any] {
        // Keep v2 prompt activities readable by existing receivers. Exact cards require v3.
        var info: [String: Any] = [Key.version: card == nil ? 2 : Self.version, Key.profile: profile]
        if let gateway { info[Key.gateway] = gateway }
        if let session { info[Key.session] = session }
        if let row { info[Key.row] = row }
        if let ownerBinding { info["ownerBinding"] = ownerBinding }
        if let reviewRequest { info["reviewRequest"] = reviewRequest }
        if let card { info["card"] = ["row": card.row, "call": card.call, "revision": card.revision] }
        return info
    }

    init?(userInfo: [AnyHashable: Any]?) {
        guard let info = userInfo, let version = info[Key.version] as? Int, [1, 2, Self.version].contains(version),
              let profile = info[Key.profile] as? String, !profile.isEmpty, profile.count <= 160 else { return nil }
        self.profile = profile
        self.gateway = (info[Key.gateway] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        self.session = (info[Key.session] as? String).flatMap { $0.isEmpty || $0.count > 512 ? nil : $0 }
        self.row = (info[Key.row] as? Int).flatMap { $0 >= 0 ? $0 : nil }
        self.ownerBinding = info["ownerBinding"] as? String
        self.reviewRequest = info["reviewRequest"] as? String
        if let value = info["card"] {
            guard version == 3, let value = value as? [String: Any], let row = value["row"] as? Int,
                  let call = value["call"] as? String, let revision = value["revision"] as? String,
                  let locator = WatchCardLocator(row: row, call: call, revision: revision), reviewRequest == nil else { return nil }
            card = locator
        }
        if reviewRequest != nil || card != nil {
            guard version >= 2, gateway != nil, session != nil, let ownerBinding, UUID(uuidString: ownerBinding) != nil else { return nil }
            if let request = reviewRequest { guard !request.isEmpty, request.count <= 512 else { return nil } }
        }
    }

    init(gateway: String?, profile: String, session: String?, row: Int?, ownerBinding: String? = nil, reviewRequest: String? = nil) {
        self.ownerBinding = ownerBinding
        self.reviewRequest = reviewRequest
        self.gateway = gateway
        self.profile = profile
        self.session = session
        self.row = row
    }

    func at(card: WatchCard) -> WatchOpenTarget {
        var copy = self
        copy.card = card.locator
        copy.row = nil // Never use nearest-message fallback for a card.
        return copy
    }

    /// The stored row a watch message id names: "row-42" and "row-42-card0" are row 42; a demo or local id is none.
    static func row(ofMessage id: String) -> Int? {
        guard id.hasPrefix("row-") else { return nil }
        return Int(id.dropFirst(4).prefix { $0.isNumber })
    }

    /// The same chat, scrolled to a message.
    func at(message id: String) -> WatchOpenTarget {
        var copy = self
        copy.row = Self.row(ofMessage: id)
        return copy
    }

    /// What the system shows beside the Handoff icon and in the activity's title.
    static let title = "HQ"
}

/// A web address the watch shows: opened on the watch (a page it can load) or handed to the iPhone's browser.
nonisolated enum WatchLinkTarget {
    /// Only http and https go anywhere: a `tel:`, `file:` or app scheme in a bot's text is shown and goes nowhere.
    static func openable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host?.isEmpty == false else { return false }
        return url.user == nil && url.password == nil
    }

    /// The host as a small label ("example.com"), without "www.".
    static func label(_ url: URL) -> String {
        let host = url.host ?? url.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
