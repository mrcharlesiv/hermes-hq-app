import Foundation

extension LiveChatSession {
    struct LinkedReply: Equatable {
        let runtime: String
        let generation: Int
        let admission: String?
        let started: Date?
    }

    // The source account check can outlive a turn. Only correct the reply
    // visible at Send, and never let the socket fill in a newer generation.
    var linkedReply: LinkedReply? {
        guard turn.busy, turn.turnLive, let runtimeSessionId,
              let generation = activeExecutionGeneration, generation > 0 else { return nil }
        return LinkedReply(runtime: runtimeSessionId, generation: generation,
                           admission: activeAdmissionId, started: turn.turnStartedAt)
    }

    // A linked draft belongs to its source account. Only offer a busy send where
    // Hermes can take the message now and report it by its stable input ID.
    var acceptsLinkedFollowUp: Bool {
        usesLinkedDraft && !linkedDeliveryClosed && !account.locallyReadOnly && !account.isOpenClaw
            && ModelMutation.isAuthority(client) && queueHoldSupported && runtimeSessionId != nil
            && turn.busy && turn.turnLive && !turn.interrupted && !turn.stopTerminalPending
            && !turn.submitHeld && turn.waitingForOwner == nil && turn.preparingSendId == nil
            && !serverQueueHeld && !isQueueParked && queuedMessages.isEmpty && prompts.isEmpty
    }

    func mayDeliverLinked(_ row: String) -> Bool {
        !linkedDeliveryClosed && !account.locallyReadOnly && linkedSubmission == row && linkedCanSubmit?() == true
    }

    /// The linked composer waits for one exact receipt, even across Back.
    func startLinkedFollowUp(_ text: String, mode: SendWhileBusy, target: LinkedReply?) -> String {
        let auto = mode == .auto
        let item = QueuedMessage(id: nextQueuedId(inline: true, auto: auto), text: text)
        if mode != .queue, let target, target == linkedReply, !(auto && turn.reportingHelper), serverQueuedMessages.isEmpty,
           steersTyped(text, display: nil, attachments: []) {
            let steer = beginSteer(shown: text, queuedId: item.id, auto: auto)
            typedSteerChain = steerTask { [self] in
                guard await finishSteer(steer, text: text) == .failed else { return }
                guard linkedSubmission == steer.localId else { return }
                guard stopEpoch == steer.stopEpoch, mayDeliverLinked(steer.localId),
                      !turn.busy || acceptsLinkedFollowUp else {
                    onDraftReturned?(text, "Check the linked chat before sending.")
                    return
                }
                enqueueAfterFailedSteer(item)
            }
        } else {
            enqueueAfterFailedSteer(item)
        }
        return item.bubbleID
    }

    /// A refused linked send goes back to the source draft. It must never drain
    /// from a local queue after the owner leaves or access is withdrawn.
    func returnUnsentLinked(_ item: QueuedMessage) {
        guard linkedSubmission == item.bubbleID, let index = queuedMessages.firstIndex(where: { $0.id == item.id }) else { return }
        queuedMessages.remove(at: index)
        onDraftReturned?(item.text, "Check the linked chat before sending.")
    }
}
