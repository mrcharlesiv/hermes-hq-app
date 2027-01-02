import Foundation

/// One owner per live client, shared only by its list and chat readers. A short
/// navigation gap must not turn a single sweep into another read of every Bot.
@MainActor final class HelperRosterReads {
    private let client: any GatewayClient
    private var reading: [String: (UUID, Task<JSONValue, Error>)] = [:]
    private var fresh: [String: (ContinuousClock.Instant, JSONValue)] = [:]

    init(client: any GatewayClient) { self.client = client }

    // A list read already in flight (or cached) cannot disprove a newer event.
    // Existing waiters keep their task; their chat version still fences the result.
    func invalidate(_ profile: String) {
        let name = profile.isEmpty ? "default" : profile
        fresh[name] = nil
        reading[name] = nil
    }

    func read(_ profile: String, timeout: Duration) async throws -> JSONValue {
        let name = profile.isEmpty ? "default" : profile
        if let (_, task) = reading[name] { return try await task.value }
        if let (at, result) = fresh[name], ContinuousClock.now - at < .seconds(3) { return result }
        let task = Task { [client] in
            let params: JSONValue = name == "default" ? [:] : ["profile": .string(name)]
            return try await client.call("subagent.roster", params, timeout: timeout)
        }
        let token = UUID()
        reading[name] = (token, task)
        defer { if reading[name]?.0 == token { reading[name] = nil } }
        let result = try await task.value
        if reading[name]?.0 == token, result["sessions"]?.array != nil { fresh[name] = (.now, result) }
        return result
    }
}
