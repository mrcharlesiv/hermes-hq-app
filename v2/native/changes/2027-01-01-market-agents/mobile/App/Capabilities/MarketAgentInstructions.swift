import CryptoKit
import Foundation

/// An older gateway can create a fresh Bot. Only HQ's bundled release list can
/// select its source and the exact instruction text we accept at review time.
nonisolated struct MarketAgentInstructions: Decodable, Sendable {
    struct Release: Decodable, Sendable {
        let version, tier, sha256: String
    }

    let revision: String
    let agents: [String: Release]

    static let published: Self? = {
        guard let url = Bundle.main.url(forResource: "agentInstructions", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    func release(for entry: MarketAgent) -> Release? {
        guard entry.reviewed, entry.bundledSource, let pin = agents[entry.id],
              pin.version == entry.version, pin.tier == entry.tier else { return nil }
        return pin
    }

    @concurrent func read(_ entry: MarketAgent,
                          download: @Sendable (URL, Int) async throws -> Data) async throws -> String {
        let limit = 64 << 10
        guard let pin = release(for: entry),
              let url = URL(string: "https://raw.githubusercontent.com/NousResearch/hermes-agent/\(revision)/agent-catalog/bundled/\(entry.id)/SOUL.md")
        else { throw ProfilesFailure.unreadable }
        let bytes = try await download(url, limit)
        guard bytes.count <= limit, SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == pin.sha256,
              let text = String(data: bytes, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw ProfilesFailure.unreadable }
        return text
    }
}
