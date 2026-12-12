// The local FIFO contains work HQ still owes Hermes. The authority's pending list contains work
// Hermes already owns. Never drain a snapshot back into prompt.submit.
import Foundation

extension LiveChatSession {
    var serverQueuedMessages: [QueuedMessage] {
        // The foreground prompt can appear in pending briefly before message.start. Its optimistic
        // bubble is already in the transcript. Never show a second copy or offer to steer it.
        let foreground = turn.busy ? turn.userAnchorId.map { "hq-" + $0 } : nil
        return PendingAdmissions.queuedMessages(from: serverAdmissions.filter { $0.inputId != foreground })
    }

    func isServerQueueItem(_ id: String) -> Bool {
        serverAdmissions.contains { $0.id == id }
    }

    /// Use the exact same key as beginSend when a locally queued row drains after a reconnect.
    private static func queuedInputId(_ id: String) -> String { "hq-local-user-" + id }

    func applyServerQueue(from snapshot: JSONValue) {
        guard ModelMutation.isAuthority(client) else { return }
        if snapshot["running"]?.bool == true, let generation = snapshot["execution_generation"]?.int {
            activeExecutionGeneration = generation
        }
        applyQueueHeld(from: snapshot)
        guard let pending = snapshot["pending"], pending.array != nil else { return }
        serverQueueRevision &+= 1
        let rows = PendingAdmissions.parse(pending)
        if snapshot["running"]?.bool == true,
           let active = rows.first(where: { $0.status == "started" && !$0.steering }) {
            activeAdmissionId = active.id
            activeExecutionGeneration = active.executionGeneration ?? activeExecutionGeneration
        }
        // The notification can precede (or replace) the RPC response. The same words typed twice
        // are two different inputs: match only by submission ID, never text.
        let inputs = Set(rows.map(\.inputId).filter { !$0.isEmpty })
        if !inputs.isEmpty {
            queuedMessages.removeAll { inputs.contains(Self.queuedInputId($0.id)) }
            for input in inputs where input.hasPrefix("hq-local-user-queued-") {
                let local = String(input.dropFirst(3))
                // During reopen the snapshot can arrive before restoration of the Check bubble.
                clearLostSend(local)
                if let i = indexById[local], messages[i].error == Self.unconfirmedMark {
                    removeMessage(local)
                }
            }
        }
        let next = rows.filter { !$0.isHidden && ($0.isQueued || $0.steering) }
        if serverAdmissions != next {
            serverAdmissions = next
            changes.markState()
            scheduleFlush()
        }
    }

    func enqueueAfterFailedSteer(_ item: QueuedMessage) {
        queuedMessages.append(item)
        if !serverQueueHeld { unparkQueue() }
        changes.markState()
        scheduleFlush()
        if turn.busy { onNotice?(SteerRule.failedNotice) }
        drainQueueHead()
    }

    /// Once the original turn is live, hand eligible queued text to a gateway that can also hold
    /// the queue on Stop. Older gateways, attachments and local-only requests keep the existing FIFO.
    func submitWhileBusyIfSupported(_ item: QueuedMessage) {
        guard ModelMutation.isAuthority(client), queueHoldSupported, !serverQueueHeld, refusedBusyQueueId != item.id,
              turn.turnLive, !turn.stopTerminalPending, !turn.interrupted, !turn.submitHeld,
              turn.waitingForOwner == nil, turn.preparingSendId == nil, let rid = runtimeSessionId,
              item.display == nil, SteerRule.steerable(item), !CardWire.isAnswer(item.text) else { return }
        let input = Self.queuedInputId(item.id)
        var params: [String: JSONValue] = ["session_id": .string(rid), "text": .string(item.text),
                                           "queued": true, "submission_id": .string(input)]
        if let profileParam { params["profile"] = .string(profileParam) }
        let epoch = stopEpoch
        submittingQueueId = item.id
        steeringIds.insert(item.id)
        changes.markState()
        scheduleFlush()
        Task {
            var advance = false
            defer {
                submittingQueueId = nil
                queueTransitionsDuringSubmit.removeAll()
                steeringIds.remove(item.id)
                changes.markState()
                scheduleFlush()
                if !turn.busy || advance { drainQueueHead() }
            }
            guard epoch == stopEpoch, !isQueueParked, !serverQueueHeld, runtimeSessionId == rid,
                  queuedMessages.first?.id == item.id, ModelMutation.isAuthority(client) else { return }
            do {
                let result = try await client.call("prompt.submit", .object(params), timeout: .seconds(20))
                advance = true
                // A newer snapshot may already have shown this admission starting or completing.
                guard queuedMessages.contains(where: { $0.id == item.id }) else { return }
                guard let id = result["admission_id"]?.nonEmptyString, let status = result["status"]?.string,
                      ["queued", "started", "terminal"].contains(status) else {
                    unconfirmedQueueSubmission(item)
                    return
                }
                queuedMessages.removeAll { $0.id == item.id }
                if status == "queued", !isServerQueueItem(id), !queueTransitionsDuringSubmit.contains(id), runtimeSessionId == rid {
                    serverAdmissions.append(PendingAdmission(admissionId: id, sequence: result["sequence"]?.int ?? 0,
                                                             inputId: input, text: item.text))
                } else if status == "terminal" {
                    probeTailSoon()
                }
            } catch {
                guard queuedMessages.contains(where: { $0.id == item.id }) else { advance = true; return }
                // A definite refusal (including a full FIFO) stays local. Retry after the turn.
                if let rpc = error as? RPCError, !rpc.isTimeout, !rpc.isConnectionLost, !Self.isOwnerUnconfirmed(rpc),
                   rpc.code != -32603, rpc.code < 5000 || rpc.isNotConnected {
                    if turn.busy { refusedBusyQueueId = item.id }
                    return
                }
                unconfirmedQueueSubmission(item)
                advance = true
            }
        }
    }

    /// An ambiguous result must never become a fresh turn or settle the reply ahead of it.
    private func unconfirmedQueueSubmission(_ item: QueuedMessage) {
        queuedMessages.removeAll { $0.id == item.id }
        let id = "local-user-" + item.id
        var bubble = ChatMessage(id: id, role: .user, parts: [.text(item.text)], timestamp: Date(), rowId: nil)
        bubble.error = Self.unconfirmedMark
        appendMessage(bubble)
        noteLostSend(id, memo: false)
    }

    /// Some completions describe a queue action only. They must not seal another message's stream.
    func consumeQueueEvent(_ event: GatewayEvent) -> Bool {
        guard ModelMutation.isAuthority(client) else { return false }
        let id = event.admissionId ?? event.payload["admission_id"]?.nonEmptyString
        if let id, submittingQueueId != nil, event.type == "message.start" || event.type == "message.complete" {
            queueTransitionsDuringSubmit.insert(id)
        }
        switch event.type {
        case "message.start":
            activeAdmissionId = id
            activeExecutionGeneration = event.generation ?? event.payload["execution_generation"]?.int
            if let id, isServerQueueItem(id) {
                if turn.interrupted && !turn.submitHeld {
                    stopTerminalReached()
                    turn.interrupted = false
                }
                serverAdmissions.removeAll { $0.id == id }
                changes.markState()
            }
        case "message.complete":
            guard let id else { return false }
            let outcome = event.payload["outcome"]?.string
            let queueOnly = outcome == "steered" || (outcome == "cancelled" && event.generation == nil && activeAdmissionId != id)
            if isServerQueueItem(id) {
                serverAdmissions.removeAll { $0.id == id }
                changes.markState()
            }
            if queueOnly || (activeAdmissionId != nil && id != activeAdmissionId) { return true }
            activeAdmissionId = nil
        default: break
        }
        return false
    }

    func canSteerServerQueued(_ id: String) -> Bool {
        turn.busy && turn.turnLive && prompts.isEmpty && !turn.interrupted && !turn.stopTerminalPending
            && !serverQueueHeld && !isQueueParked && !steeringIds.contains(id)
            && serverAdmissions.contains { $0.id == id && $0.canSteer && $0.isQueued && !$0.automation && !$0.steering }
    }

    func canDiscardQueued(_ id: String) -> Bool {
        guard !steeringIds.contains(id) else { return false }
        if let row = serverAdmissions.first(where: { $0.id == id }) {
            return row.isQueued && !row.steering && !row.automation && row.inputId.hasPrefix("hq-local-user-")
        }
        return queuedMessages.contains { $0.id == id }
    }

    func discardServerQueued(_ id: String) {
        guard canDiscardQueued(id) else { return }
        Task { _ = await controlServerQueue(id, steer: false) }
    }

    func steerServerQueued(_ id: String) async -> Bool {
        await controlServerQueue(id, steer: true)
    }

    private func controlServerQueue(_ id: String, steer: Bool) async -> Bool {
        guard let rid = runtimeSessionId, ModelMutation.isAuthority(client), isServerQueueItem(id),
              steer ? canSteerServerQueued(id) : canDiscardQueued(id) else { return false }
        var params: [String: JSONValue] = ["session_id": .string(rid), "admission_id": .string(id)]
        if let profileParam { params["profile"] = .string(profileParam) }
        steeringIds.insert(id)
        changes.markState()
        scheduleFlush()
        defer {
            steeringIds.remove(id)
            changes.markState()
            scheduleFlush()
        }
        let revision = serverQueueRevision
        do {
            let result = try await client.call(steer ? "prompt.steer_queued" : "prompt.cancel", .object(params), timeout: .seconds(15))
            guard result["admission_id"]?.string == id else {
                onNotice?("Couldn’t confirm this change. Check the queue.")
                return false
            }
            if revision == serverQueueRevision, runtimeSessionId == rid {
                if result["status"]?.string == "terminal" {
                    serverAdmissions.removeAll { $0.id == id }
                } else if steer, result["status"]?.string == "started",
                          let i = serverAdmissions.firstIndex(where: { $0.id == id }) {
                    serverAdmissions[i].steering = true
                }
            }
            return true
        } catch {
            onNotice?(steer ? "Couldn’t confirm the change to this reply. Check the queue." : "Couldn’t confirm deletion. Check the queue.")
            return false
        }
    }

    func resumeServerQueue() {
        guard serverQueueHeld, !resumingServerQueue, let rid = runtimeSessionId else { return }
        resumingServerQueue = true
        var params: [String: JSONValue] = ["session_id": .string(rid)]
        if let profileParam { params["profile"] = .string(profileParam) }
        let epoch = stopEpoch
        Task {
            defer { resumingServerQueue = false; changes.markState(); scheduleFlush() }
            do {
                _ = try await client.call("prompt.resume_queue", .object(params), timeout: .seconds(15))
                guard runtimeSessionId == rid, epoch == stopEpoch else { return }
                applyQueueHeld(from: ["queue_held": false])
                unparkQueue()
                scheduleQueueDrain(after: .zero)
            } catch {
                if serverQueueHeld { onNotice?("Couldn’t resume the queue. Try again.") }
            }
        }
    }
}
