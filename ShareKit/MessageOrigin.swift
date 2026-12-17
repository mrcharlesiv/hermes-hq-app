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

    /// The attribution line `apiText` adds, alone on its line, with the line breaks in front of it.
    private static let lineRE = try! NSRegularExpression(
        pattern: #"(?:^|(?:\r?\n){1,2})\[Sent from HQ on (?:iPhone|iPad|Mac|Apple Watch)(?: [“"][^\[\]\n]{1,80}[”"])?\][ \t]*(?=\r?\n|\z)"#)

    /// What Hermes and our plugins append to a model input after the attribution line, one line each: a photo's
    /// `[Image attached at: …]` / `[Image attached: …]` hint (`H:agent/image_routing.py` `build_native_content_parts`), the
    /// history's `@image:` ref for it (`H:tui_gateway/session_history.py`), a flattened image placeholder, and our
    /// plugins' `(Hermes HQ: …)` hint or `[Hermes HQ … note, not from the person: …]` note.
    private static let tailLineRE = try! NSRegularExpression(
        pattern: #"^(?:\[Image attached(?: at)?: [^\n]+\]|@image:\S[^\n]*|\[(?:image|screenshot(?: detail=(?:low|high|auto))?)\]|\(Hermes HQ: [^\n]*\)|\[Hermes HQ [^\n\]]*note, not from the person:[^\n]*\])$"#)

    /// Blocks `@` reference expansion appends after a model input (`H:agent/context_references.py`). Everything after
    /// their header is Hermes' own text (file contents, warnings).
    private static let tailBlockHeaders: Set<String> = ["--- Attached Context ---", "--- Context Warnings ---"]

    /// True when `tail`, the text after the attribution line, holds only blocks Hermes or our plugins append. The phone
    /// writes the attribution line last, so nothing after it is the person's words. Only known shapes count, though: a
    /// lookalike line followed by more of someone's own words leaves their message whole.
    private static func isAppendedTail(_ tail: Substring) -> Bool {
        for line in tail.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if tailBlockHeaders.contains(t) { return true }
            guard tailLineRE.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)) != nil else { return false }
        }
        return true
    }

    /// `text` without the attribution line `apiText` adds for the model. The stored user row carries it, so every place
    /// that shows or compares stored user text strips it first. Only the exact format, on a line of its own, and only
    /// when it ends the text or is followed only by what Hermes appends to a model input (a photo's hints, attached
    /// context, our plugins' notes). That tail stays, so photos and files still lift out of the row.
    static func strippingSuffix(_ text: String) -> String {
        guard text.contains("[Sent from HQ on "),
              let m = lineRE.matches(in: text, range: NSRange(text.startIndex..., in: text)).last,
              let r = Range(m.range, in: text) else { return text }
        let tail = text[r.upperBound...]
        guard isAppendedTail(tail) else { return text }
        let head = String(text[..<r.lowerBound])
        return tail.allSatisfy(\.isWhitespace) ? head : head + tail
    }
}
