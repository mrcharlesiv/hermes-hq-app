import Foundation

/// Keep whole profile snapshots together. The gateway compares this key's revision atomically and leaves other
/// metadata untouched. An unknown schema, partial row or legacy server is never treated as an empty cart.
nonisolated struct ShoppingCartSync: Sendable {
    typealias Failure = ShoppingCart.Failure
    static let key = "hermes-hq-sync.shoppingCarts"
    let profile: String
    private(set) var revision: Int
    private(set) var carts: [ShoppingCart]

    struct Payload: Codable, Sendable {
        var carts: [ShoppingCart]
    }
    struct Envelope: Codable, Sendable {
        var v: Int
        var at: Int
        var by: String
        var data: Payload
    }

    static func read(_ client: any GatewayClient) async throws -> [JSONValue] {
        let result = try await client.call("profiles.list", ["include_sessions": false], timeout: .seconds(15))
        guard let rows = result["profiles"]?.array, !rows.isEmpty else { throw Failure.unavailable }
        return rows
    }

    static func snapshot(_ rows: [JSONValue], profile: String) throws -> Self {
        let exact = rows.filter { $0["name"]?.string == profile }
        guard !profile.isEmpty, exact.count == 1, let row = exact.first,
              let revisions = row["ui_meta_revisions"]?.object, row["ui_meta"] == nil || row["ui_meta"]?.object != nil
        else { throw Failure.unsupported }
        let rev = revisions[key]?.int ?? 0
        guard (0..<9_007_199_254_740_991).contains(rev),
              revisions[key] == nil || revisions[key] == .number(Double(rev)) else { throw Failure.invalid }
        guard let value = row["ui_meta"]?[key] else {
            guard rev == 0 else { throw Failure.invalid }
            return Self(profile: profile, revision: rev, carts: [])
        }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: value.encoded()), envelope.v == 1,
              (1...ShoppingCart.maximumTimestamp).contains(envelope.at), ShoppingCart.validText(envelope.by, 120),
              rev > 0, try JSONValue.parse(JSONEncoder().encode(envelope)) == value
        else { throw Failure.unsupported }
        let result = Self(profile: profile, revision: rev, carts: envelope.data.carts)
        try result.validate()
        return result
    }

    private func validate() throws {
        guard carts.count <= 50 else { throw Failure.limit }
        guard Set(carts.map(\.sid)).count == carts.count else { throw Failure.invalid }
        for cart in carts { try cart.validate() }
    }

    func cart(_ sid: String) -> ShoppingCart? { carts.first { $0.sid == sid } }

    func edit(_ cart: ShoppingCart, at: Int) throws -> Self {
        var changed = self
        changed.carts.removeAll { $0.sid == cart.sid }
        if !cart.lines.isEmpty || !cart.orders.isEmpty {
            var next = cart
            next.updated = at
            changed.carts.insert(next, at: 0)
        }
        try changed.validate()
        return changed
    }

    func parameters(at: Int) throws -> JSONValue {
        try validate()
        let envelope = Envelope(v: 1, at: at, by: "HQ Bot", data: Payload(carts: carts))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let bytes = try encoder.encode(envelope)
        // Allow room for the RPC and for the gateway's JSON escaping of non-ASCII characters.
        let escapedSize = String(decoding: bytes, as: UTF8.self).utf16.reduce(0) {
            $0 + ((32...126).contains($1) ? 1 : 6)
        }
        guard escapedSize <= 56 * 1024 else { throw Failure.limit }
        return .object([
            "name": .string(profile), "ui_meta": .object([Self.key: try .parse(bytes)]),
            "ui_meta_expected_revisions": .object([Self.key: .number(Double(revision))])
        ])
    }

    func save(_ client: any GatewayClient) async throws -> Self {
        let params = try parameters(at: ShoppingCart.now)
        let answer = try await client.call("profiles.configure", params, timeout: .seconds(15))
        guard answer["ok"]?.bool == true, answer["applied"]?["ui_meta_conflicts"]?[Self.key] == nil,
              answer["applied"]?["ui_meta"]?.bool == true,
              answer["applied"]?["ui_meta_revisions"]?[Self.key] == .number(Double(revision + 1))
        else { throw Failure.conflict }
        var saved = self
        saved.revision += 1
        return saved
    }
}
