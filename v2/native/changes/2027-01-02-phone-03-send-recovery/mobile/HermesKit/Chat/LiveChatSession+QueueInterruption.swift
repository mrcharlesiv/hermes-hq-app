import Foundation

extension LiveChatSession {
    func canPromoteLocalMessage(_ id: String) -> Bool {
        !hasWaitingServerMessage && typedSteerCount == 0 && queuedMessages.first(where: { !$0.hidden && $0.automation != true })?.id == id
    }

    func canInterruptForQueuedHead(_ id: String) -> Bool {
        guard case .ready = connection, canDiscardQueued(id),
              (activeExecutionGeneration ?? 0) > 0, !turn.redirectQueued else { return false }
        if isServerQueueItem(id) {
            guard queueHoldSupported, serverAdmissions.first(where: { $0.isQueued && !$0.steering })?.id == id else { return false }
        } else if !canPromoteLocalMessage(id) { return false }
        return turn.busy && turn.turnLive && prompts.isEmpty && !turn.interrupted && !turn.stopTerminalPending
            && !turn.submitHeld && !serverQueueHeld && !isQueueParked && queueEditingId == nil
            && !resumingServerQueue && cancellingQueueIds.isEmpty && steeringIds.isEmpty
    }

    /// Both local and admitted heads use the observed execution, never Stop's retry-on-resume
    /// path. Normal completion drains a local head; an admitted head is never resubmitted.
    func interruptForQueuedHead(_ id: String) {
        guard canInterruptForQueuedHead(id), let rid = runtimeSessionId, let generation = activeExecutionGeneration else { return }
        let admission = activeAdmissionId, epoch = stopEpoch, started = turn.turnStartedAt
        let remote = isServerQueueItem(id)
        steeringIds.insert(id)
        changes.markState()
        scheduleFlush()
        Task {
            defer {
                steeringIds.remove(id)
                changes.markState()
                scheduleFlush()
                if !remote, !turn.busy { drainQueueHead() }
            }
            // Re-evaluate the head, capabilities and turn after the actor hop, excluding our own lock.
            steeringIds.remove(id)
            guard runtimeSessionId == rid, activeExecutionGeneration == generation, activeAdmissionId == admission,
                  epoch == stopEpoch, turn.turnStartedAt == started, isServerQueueItem(id) == remote,
                  canInterruptForQueuedHead(id) else { return }
            steeringIds.insert(id)
            var params: [String: JSONValue] = ["session_id": .string(rid), "execution_generation": .number(Double(generation))]
            if let profileParam { params["profile"] = .string(profileParam) }
            do {
                _ = try await client.call("session.interrupt", .object(params), timeout: .seconds(15))
            } catch {
                if runtimeSessionId == rid { onNotice?(hqText("Couldn’t confirm the stop. Check the queue.")) }
            }
        }
    }
}
