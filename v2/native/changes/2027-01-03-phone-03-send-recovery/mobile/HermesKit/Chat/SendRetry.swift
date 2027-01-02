import Foundation

nonisolated enum SendRetryAction: String, Sendable {
    case cancel = "Cancel", edit = "Edit", again = "Send Again", dismiss = "Dismiss"

    var title: String { hqText(rawValue) }
}

/// One memory-only permit for an ordinary send the transport did NOT submit. Never reconstruct it
/// from a stored row or display words. Only the item (not its permit) lives in the queue stash.
@MainActor final class SendRetry {
    enum Phase { case waiting, preparing, exhausted, retired }
    let created = ContinuousClock.now
    let item: QueuedMessage
    // QueuedMessage.bubbleID restores the prefix. Keep the same wire submission ID after a manual Resume.
    var parkedItem: QueuedMessage {
        QueuedMessage(id: String(item.id.dropFirst("local-user-".count)), text: item.text,
                      attachments: item.attachments, display: item.display, reply: item.reply)
    }
    let queued: Bool
    let auto: Bool
    let context: String?
    let epoch: Int
    let generation: Int
    let scope: String
    let runtime: String?
    weak var center: AttachmentCenter?
    let leases: [AttachmentStaging.Lease]
    var staged: [String: DraftAttachment.Upload] = [:]
    var partial = AttachedSend()
    var completed = 0
    var transient = false
    var phase = Phase.preparing
    var start: ContinuousClock.Instant?
    var step = 0
    var timer: Task<Void, Never>?

    init(_ chat: LiveChatSession, item: QueuedMessage, queued: Bool, auto: Bool, context: String?) {
        self.item = item
        self.queued = queued
        self.auto = auto
        self.context = context
        epoch = chat.stopEpoch
        generation = chat.retryGeneration
        scope = chat.layoutScope
        runtime = chat.runtimeSessionId
        let files = chat.liveAttachmentCenter
        center = files
        leases = item.attachments.filter { !$0.isLink }.compactMap { files?.staging.lease($0.id) }
    }

    // A transfer can still be in progress when its first deadline expires. Join it only until the
    // next scheduled check, not for four more full upload timeouts.
    func nextUploadCheck(_ chat: LiveChatSession) -> ContinuousClock.Instant? {
        guard let start else { return nil }
        return chat.retryTimes.indices.contains(step) ? start + chat.retryTimes[step] : .now
    }

    func bindingMatches(_ chat: LiveChatSession) -> Bool {
        generation == chat.retryGeneration && chat.deliverySignedIn && chat.deliveryOwner()
            && !chat.chatGone && !chat.account.locallyReadOnly && chat.layoutScope == scope
            // A linked item is stashed before even its first resume. Any change *from* a bound
            // runtime still revokes the permit via retryGeneration, including a change back to nil.
            && (chat.runtimeSessionId == runtime || (runtime == nil && chat.validateLinkedSend != nil))
    }

    func canPrepare(_ chat: LiveChatSession) -> Bool {
        start == nil ? bindingMatches(chat) : owns(chat)
    }

    func owns(_ chat: LiveChatSession) -> Bool {
        guard phase != .retired, !Task.isCancelled, bindingMatches(chat), chat.isLive, chat.stopEpoch == epoch,
              chat.checksOrdinarySend(item.text), chat.indexById[item.id] != nil,
              !chat.withdrawingIds.contains(item.id) else { return false }
        if item.attachments.isEmpty { return true }
        guard let center, center === chat.liveAttachmentCenter, center.client === chat.client,
              leases.count == item.attachments.filter({ !$0.isLink }).count, leases.allSatisfy(\.canPublish) else { return false }
        return staged.allSatisfy { center.items[$0.key]?.upload == $0.value }
            && item.attachments.allSatisfy { center.stillOwns($0, profile: chat.profile) }
    }
}

extension LiveChatSession {
    var retryHeld: Bool { sendRetries.values.contains { $0.phase == .waiting || $0.phase == .preparing } }

    var retainedRetries: [SendRetry] {
        sendRetries.values.sorted { $0.created < $1.created }
    }

    // Only on departure, after any unrelated live FIFO has drained, or when the account leaves.
    // Keep references staged, remove the bubble and timer, never put these words in the draft.
    func parkRetainedRetries() {
        guard keepsQueue, !sendRetries.isEmpty else { return }
        let claims = retainedRetries
        for claim in claims { removeRetryBubble(claim) }
        adoptStashedQueue(claims.map(\.parkedItem) + queuedMessages, parked: true)
        saveQueueAfterTransfer()
    }

    // A runtime can disappear and be rebound under the same name before a suspended upload returns.
    func invalidateRetryBinding() {
        retryGeneration += 1
        if deliveryHeld { parkQueue() }
        if !deliverySignedIn || !deliveryOwner() { parkRetainedRetries() }
        for claim in sendRetries.values { retireRetry(claim, edit: true, pause: true) }
    }

    /// Transfer the bubble out of the running turn. There is no request in flight here.
    func waitToRetry(_ claim: SendRetry) {
        let id = claim.item.id
        if claim.phase == .preparing {
            guard claim.owns(self), !turn.turnLive, !turn.sawAssistantPayload,
                  turn.userAnchorId == nil || turn.userAnchorId == id else {
                retireRetry(claim, edit: true, pause: true)
                return
            }
            sendRetries[id] = claim
            // Reverse handoff after a proven non-dispatch: never clear the journal before the
            // words, quote and attachment references are on disk again.
            if lostSendEntry(id) != nil { clearLostSend(id) }
            else if ownsStashedQueue, !stashQueue(immediate: true) { claim.step = retryTimes.count }
            claim.start = claim.start ?? .now
            if turn.userAnchorId == id {
                turn.userAnchorId = nil
                awaitingTurnComplete = false
                settleFlags()
            }
        }
        let waiting = retryTimes.indices.contains(claim.step)
        claim.phase = waiting ? .waiting : .exhausted
        updateMessage(id) { m in m.delivery = .notSubmitted; m.isPending = waiting; m.error = nil }
        changes.markState()
        scheduleFlush()
        guard waiting, let start = claim.start else {
            drainQueueHead()
            return
        }
        let deadline = start + retryTimes[claim.step]
        claim.timer = Task { [weak self, weak claim] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled, let claim else { return }
            self?.takeRetry(claim, timed: true)
        }
    }

    func wakeRetries() {
        for claim in sendRetries.values where claim.phase == .waiting { takeRetry(claim, timed: false) }
    }

    private func takeRetry(_ claim: SendRetry, timed: Bool, manual: Bool = false) {
        let item = claim.item
        guard sendRetries[item.id] === claim, claim.phase == (manual ? .exhausted : .waiting) else { return }
        guard claim.owns(self) else { retireRetry(claim, edit: true, pause: true); return }
        // The app can be away for hours between two tries.
        if !manual, let start = claim.start, .now - start >= .seconds(ShareDelivery.resendLimit) {
            claim.timer?.cancel()
            claim.step = retryTimes.count
            waitToRetry(claim)
            return
        }
        if manual && (turn.busy || deliveryHeld || submittingQueueId != nil) { onNotice?(hqText("Wait for the reply to finish.")); return }
        if manual { claim.start = .now; claim.step = 0 }
        if timed { claim.step += 1 }
        guard case .ready = connection, case .ready = client.connectionState, !turn.busy, !serverQueueHeld,
              !isQueueParked || manual, !parking else {
            if timed || manual { waitToRetry(claim) }
            return
        }
        if !timed { claim.timer?.cancel() }
        claim.timer = nil
        claim.phase = .preparing
        claim.transient = false
        removeMessage(item.id)
        beginSend(item.text, display: item.display, queued: claim.queued, attachments: item.attachments,
                  carriedContextNote: claim.context, auto: claim.auto, reply: item.reply, resending: item.id)
        updateMessage(item.id) { $0.delivery = .notSubmitted }
    }

    /// Only the visible action for this exact state can win. A late Cancel cannot cancel a submitted RPC.
    func retryAction(_ action: SendRetryAction, id: String) {
        if let i = indexById[id], messages[i].delivery == .unknown {
            if action == .again { sendAgain(id) } else if action == .dismiss { deleteUndelivered(id) }
            return
        }
        guard let claim = sendRetries[id], let i = indexById[id], messages[i].delivery == .notSubmitted else { return }
        switch action {
        case .dismiss: return
        case .again: takeRetry(claim, timed: false, manual: true)
        case .cancel, .edit:
            guard claim.phase != .exhausted else { return }
            retireRetry(claim, edit: action == .edit, pause: false)
        }
    }

    private func removeRetryBubble(_ claim: SendRetry) {
        let item = claim.item
        claim.timer?.cancel()
        claim.phase = .retired
        sendRetries[item.id] = nil
        if let ids = inFlightAttachments[item.id] { claim.center?.interruptWaits(ids) }
        if turn.userAnchorId == item.id && !turn.turnLive && !turn.sawAssistantPayload {
            turn.userAnchorId = nil
            awaitingTurnComplete = false
            settleFlags()
        }
        removeMessage(item.id)
        sentRecords[item.id] = nil
        sendPoints[item.id] = nil
        replySends[item.id] = nil
        changes.markState()
        scheduleFlush()
    }

    func retireRetry(_ claim: SendRetry, edit: Bool, pause: Bool) {
        guard claim.phase != .retired else { return }
        // A foreground wake may observe the account change before abandonAwayDrain runs.
        // A proven local refusal can arrive after dispatch removed the permit. Hand
        // the words back to the original stash before the dispatch journal is cleared.
        if keepsQueue, !deliverySignedIn || !deliveryOwner(), claim.scope == layoutScope,
           queueStash.owns(accountId: account.id, scope: layoutScope, owner: self) {
            sendRetries[claim.item.id] = claim
            parkRetainedRetries()
            return
        }
        let item = claim.item
        revokeReplay(item.id)
        if ownsStashedQueue, !stashQueue(immediate: true, excluding: item.id) {
            sendRetries[item.id] = claim
            parkRetainedRetries()
            return
        }
        removeRetryBubble(claim)
        if pause { parkQueue() }
        clearLostSend(item.id)
        guard deliverySignedIn, deliveryOwner(), !chatGone, layoutScope == claim.scope else { return }
        if let context = claim.context { restoreThreadContextNote?(context) }
        let valid = item.attachments.filter { file in
            guard let center = claim.center, center === liveAttachmentCenter, center.client === client,
                  center.stillOwns(file, profile: profile), file.isLink || claim.leases.allSatisfy(\.canPublish) else { return false }
            return claim.staged[file.id].map { center.items[file.id]?.upload == $0 } ?? true
        }
        if edit {
            let words = item.display ?? item.text
            let draft = item.reply?.quoting(words) ?? words
            if !valid.isEmpty { returnAttachments(valid, text: draft) } else { returnWordsToDraft(draft) }
            onDraftReturned?(draft, pause ? hqText("Stopped before sending") : "")
        } else {
            claim.center?.release(valid.map(\.id))
        }
        if !pause { drainQueueHead() }
    }
}
