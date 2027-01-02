/// The action and any retry belong to the same selected route, even while the list is filtered.
nonisolated struct ShareRecipient: Sendable {
    private(set) var selection: ShareDestination?
    var failure: ShareFailure?

    var retry: Bool { failure?.retryable == true }
    var actionLabel: String {
        guard let selection else { return "Select a chat to send" }
        return (retry ? "Try again · " : "Send to ") + selection.label
    }

    mutating func choose(_ destination: ShareDestination) -> Bool {
        guard destination.bot.canReceive, selection?.id != destination.id else { return false }
        selection = destination
        failure = nil
        return true
    }
}
