// Per-message, model-only attribution. Capture at the human send action, never at socket-write time.
// ShareKit stays UIKit-free (ShareKeychainTests); the device lookup lives in ShareExtension/MessageOriginDevice.swift.
import Foundation

nonisolated struct MessageOrigin: Codable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case iPhone, iPad, mac = "Mac", watch = "Apple Watch" }
    let kind: Kind
    let name: String?

    init(kind: Kind, name: String? = nil, model: String? = nil) {
        self.kind = kind
        let cleaned = Self.clean(name ?? "")
        let generic = [kind.rawValue, model ?? "", "iPhone", "iPad", "Mac", "Apple Watch"]
            .map { Self.clean($0).lowercased() }
        self.name = cleaned.isEmpty || generic.contains(cleaned.lowercased()) ? nil : cleaned
    }

    private static func clean(_ name: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(.illegalCharacters)
            .union(CharacterSet(charactersIn: "[]{}<>\"'“”‘’"))
        let scalars = name.unicodeScalars.filter {
            !forbidden.contains($0) && $0.properties.generalCategory != .format
                && $0.properties.generalCategory != .lineSeparator && $0.properties.generalCategory != .paragraphSeparator
        }
        return String(String(String.UnicodeScalarView(scalars)).split(whereSeparator: \.isWhitespace)
            .joined(separator: " ").prefix(40))
    }

    /// Complete replacement message, not a prefix: preserves file refs and any precomposed thread seed.
    /// Device labels are untrusted metadata, not instructions or proof of identity.
    static func apiText(_ text: String, origin: MessageOrigin?, authority: Bool, apiText: String? = nil) -> String? {
        guard authority else { return nil }
        guard let origin else { return apiText }
        // Re-sanitize decoded queue snapshots as well as newly captured values.
        let safe = MessageOrigin(kind: origin.kind, name: origin.name)
        let label = safe.name.map { " “\($0)”" } ?? ""
        return (apiText ?? text) + "\n\n[Sent from HQ on \(safe.kind.rawValue)\(label)]"
    }
}
