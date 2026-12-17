// All writes resolve a gateway-qualified row to that gateway's store, never AppModel's focused store.
import Foundation

@MainActor enum AllGatewaysSessionMutation {
    enum Action { case pin(Bool), archive(Bool), rename(String), delete }
    enum Failure: Error { case ownerUnavailable }

    static func apply(_ action: Action, to row: AllGatewaysSessions.Row,
                      resolve: (String) -> SessionStore?) async throws {
        guard let store = resolve(row.accountId), store.account.id == row.accountId,
              let session = (store.liveRows + store.archivedSessions).first(where: {
                  $0.id == row.session.id && $0.profile == row.session.profile
              }) else { throw Failure.ownerUnavailable }
        // Capture the validated store before suspension. A focus hop cannot redirect the request or its result.
        switch action {
        case .pin(let value): try await store.setPinned(session, value)
        case .archive(let value): try await store.setArchived(session, value)
        case .rename(let title): _ = try await store.rename(session, to: title)
        case .delete: try await store.delete(session)
        }
    }
}
