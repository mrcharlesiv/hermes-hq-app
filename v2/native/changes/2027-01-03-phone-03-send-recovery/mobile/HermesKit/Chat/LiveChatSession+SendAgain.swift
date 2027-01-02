import Foundation

// HQ may send an unconfirmed message again by itself for an hour (`ShareDelivery.resendLimit`). After that only the
// person's Send Again does, and it looks before it sends: a second copy must never run.
extension LiveChatSession {
    /// The first request, for Send Again: under its own ID, a gateway that already took it answers instead of running it twice.
    func savedRequest(_ id: String) -> LostSends.Entry.Replay? {
        guard let entry = lostSendEntry(id), entry.ordinary == true, let request = entry.again,
              request.account == account.id, client.account.id == account.id, request.login == deliveryLogin(),
              request.profile == profile, request.target == storedSessionId,
              request.params["submission_id"]?.nonEmptyString == entry.submission else { return nil }
        return Date().timeIntervalSince(entry.at) < Self.admissionRetention - LostSends.clockSkewTolerance ? request : nil
    }

    /// Whether the words alone are the whole message, and this chat may send them as a new one.
    func sendsWordsAgain(_ id: String) -> Bool {
        lostSendEntry(id)?.files != true && !usesLinkedDraft
    }

    func offersSendAgain(_ id: String) -> Bool {
        guard let index = indexById[id], messages[index].delivery == .unknown, !account.locallyReadOnly,
              let entry = lostSendEntry(id), entry.ordinary == true, entry.payloadConflict != true, entry.refused != true else { return false }
        return savedRequest(id) != nil || sendsWordsAgain(id)
    }

    /// HQ stopped trying: the bubble says so.
    func showUndelivered(_ id: String) {
        let refused = lostSendEntry(id)?.refused == true
        updateMessage(id) { $0.delivery = refused ? .refused : .unknown; $0.isPending = false; $0.sendsAgain = false }
        if offersSendAgain(id) { updateMessage(id) { $0.sendsAgain = true } }
    }

    /// Sends older than the hour lose their permission before the chat draws them. Returns the ones retired now: each
    /// still gets one read-only look.
    func retireOldSends(chatId: String) -> Set<String> {
        guard let lostSends else { return [] }
        var retired = Set<String>()
        for entry in lostSends.entries(accountId: account.id, profile: profile, chatId: chatId)
        where entry.ordinary == true && entry.gaveUp != true && !ShareDelivery.mayResend(entry.at)
            && indexById[lostAliases[entry.submission] ?? entry.id] == nil
            && submittingQueueId.map({ "hq-local-user-" + $0 != entry.submission }) ?? true
            && lostSends.available(entry.submission, chatId: chatId, to: self) {
            lostSends.giveUp(accountId: account.id, profile: profile, chatId: chatId, input: entry.submission)
            retired.insert(entry.submission)
        }
        return retired
    }

    private func maySend(_ id: String, _ request: LostSends.Entry.Replay) -> Bool {
        isLive && !chatGone && deliveryOwner() && deliverySignedIn && !account.locallyReadOnly && !client.isShutDown
            && connection == .ready && client.connectionState == .ready && ModelMutation.isAuthority(client)
            && indexById[id].map { messages[$0].delivery == .awaitingProof } == true && savedRequest(id) == request
    }

    /// The person pressed Send Again. HQ doesn't repeat this by itself: without an answer the bubble offers it once more.
    func resendExactly(_ id: String, _ request: LostSends.Entry.Replay) {
        guard let transport = client as? any ExactPromptClient, !sendAgainChecking.contains(id) else { return }
        guard !turn.busy || request.params["queued"]?.bool == true else { onNotice?("Wait for the reply to finish."); return }
        AppLog.trace("send", "send again \(AppLog.tag(id)) in \(logIds): the first request, under its own submission id")
        sendAgainChecking.insert(id)
        deliveryWatches[id] = nil
        updateMessage(id) { $0.delivery = .awaitingProof; $0.sendsAgain = false }
        changes.markState()
        scheduleFlush()
        Task { [weak self] in
            guard let self else { return }
            var outcome = ReplayOutcome.open, unsubscribed = false, allowed = true
            if let validateLinkedSend { allowed = (try? await validateLinkedSend()) == true }
            if allowed {
                outcome = await Self.replayOutcome(request.params, on: transport, session: request.target, profile: profile,
                                                   resumeRequired: { unsubscribed = true }) { maySend(id, request) }
            }
            sendAgainChecking.remove(id)
            // The chat may have read its stored row meanwhile.
            guard let index = indexById[id], messages[index].delivery == .awaitingProof else { return }
            switch outcome {
            case .settled:
                if isHistoricalPlaceholder(id) { removeMessage(id) } else { updateMessage(id) { $0.error = nil; $0.delivery = nil } }
                clearLostSend(id)
                sendPoints[id] = nil
                sentRecords[id] = nil
                checkedThrough[id] = nil
                startRefresh(force: true)
            case .conflict:
                if let entry = lostSendEntry(id) {
                    lostSends?.endReplay(accountId: account.id, profile: profile, chatId: request.target, input: entry.submission, refused: false)
                }
                showUndelivered(id)
            case .refused where !unsubscribed:
                showUndelivered(id)
                onNotice?(hqText("HQ couldn’t send this message."))
            case .refused, .open:
                showUndelivered(id)
                onNotice?("Couldn’t check right now. Try again in a moment.")
            }
            changes.markState()
            scheduleFlush()
        }
    }
}
