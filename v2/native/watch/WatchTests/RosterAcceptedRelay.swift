import Foundation
@testable import HermesWatch

/// Synthetic transport admission for roster tests: no phone, radio or gateway writes.
@MainActor struct RosterAcceptedRelay: WatchRelay {
    func send(_ message: WatchRelayMessage) async throws {}
}
