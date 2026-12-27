/// What a chat draws in glass. Rows that repeat (including settled request cards) are plain: glass is worked out again
/// under every one of them while the chat moves. Waiting requests and the fixed controls keep it.
nonisolated struct WatchChatMaterials: Equatable, Sendable {
    enum Surface: CaseIterable { case row, pendingRequest, control }

    func usesGlass(_ surface: Surface) -> Bool { surface != .row }
}
