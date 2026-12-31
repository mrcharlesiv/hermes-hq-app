import Foundation

/// A canonical prompt is frozen *after* adaptation. An exact write must never fall
/// through the plain helper (which would strip submission_id) after a reconnect.
nonisolated protocol ExactPromptClient: GatewayClient {
    func freezePrompt(_ params: JSONValue) -> JSONValue
    func submitExact(_ params: JSONValue, timeout: Duration) async throws -> JSONValue
}
