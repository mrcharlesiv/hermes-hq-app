// [bot-reply] The open chat's side of `BotReply`: a bot turn's words are drawn only once its stored row says they are
// for the person. Until then nothing is shown; a read that fails leaves a neutral row with Try Again.

import Foundation

/// The chat screen's way to Try Again on a reply that couldn't be read.
protocol ChatHeldReplyRetrying: AnyObject {
    func retryHeldReply(_ messageId: String)
}

extension LiveChatSession: ChatHeldReplyRetrying {
    struct HeldBotReply {
        var identity: BotReply.Identity
        var storedId: String
        /// The turn's live row, when its tool work keeps it on screen.
        var bubbleId: String?
        /// The newest message when the turn ended: the reply goes under it.
        var after: String?
        var ended: Date
    }

    /// The running turn is one another bot may have started: its words are not drawn as they stream.
    var runsBotCandidate: Bool {
        (turnAdmission ?? activeAdmissionId).map { BotReply.known($0, client: client) != nil } ?? false
    }

    /// A candidate turn ended: its words come off the screen until its stored row is read. `live` is the turn's own
    /// local row, if it drew one.
    func holdBotReply(_ identity: BotReply.Identity, live: String?) {
        var bubble: String?
        if let live, let i = indexById[live], messages[i].isLocal, messages[i].role == .assistant {
            updateMessage(live) { m in
                m.parts.removeAll(where: TranscriptMerge.isText)
                m.isStreaming = false
                LiveChatSession.sealTools(&m, summary: "Result unavailable")
                if m.rowId == nil { m.rowId = identity.finalRow }
            }
            if let j = indexById[live], messages[j].parts.contains(where: TranscriptMerge.isTool) {
                bubble = live
                if let admission = identity.admission { bubbleAdmissions[live] = admission }
            } else {
                removeMessage(live)
            }
        }
        // A read that landed first already holds the stored row: what it drew is the truth.
        guard let stored = readSessionId, !holdsStored(identity.finalRow) else { return }
        localCounter += 1
        let key = "local-held-\(localCounter)"
        heldBotReplies[key] = HeldBotReply(identity: identity, storedId: stored, bubbleId: bubble,
                                           after: messages.last?.id, ended: Date())
        readHeldBotReply(key)
    }

    private func holdsStored(_ row: Int?) -> Bool {
        guard let row else { return false }
        return messages.contains { !$0.isLocal && TranscriptMerge.holds($0, metaById[$0.id], row: row) }
    }

    private func readHeldBotReply(_ key: String) {
        guard let held = heldBotReplies[key] else { return }
        let client = client, profile = profileParam, delays = botReplyDelays
        Task { [weak self] in
            let verdict = await BotReply.read(client: client, profile: profile, storedId: held.storedId,
                                              identity: held.identity, delays: delays)
            self?.settleHeldBotReply(key, verdict)
        }
    }

    private func settleHeldBotReply(_ key: String, _ verdict: BotReply.Verdict) {
        guard let held = heldBotReplies[key], held.storedId == readSessionId else { return }
        defer { changes.markState(); scheduleFlush() }
        switch verdict {
        case .withheld:
            heldBotReplies[key] = nil
            removeMessage(key)
        case .visible(let row, let text):
            heldBotReplies[key] = nil
            removeMessage(key)
            let row = held.identity.finalRow ?? row
            guard !text.isEmpty, !holdsStored(row) else { return }
            onReplyCompleted?(text)
            if let bubble = held.bubbleId, indexById[bubble] != nil {
                updateMessage(bubble) { m in
                    m.parts = TranscriptMerge.mergeFinalText(m.parts, text)
                    m.rowId = m.rowId ?? row
                }
            } else {
                placeHeld(ChatMessage(id: key, role: .assistant, parts: [.text(text)], timestamp: held.ended, rowId: row),
                          after: held.after)
            }
        case .unknown:
            if indexById[key] != nil {
                updateMessage(key) { $0.heldReply = .failed }
            } else if !holdsStored(held.identity.finalRow) {
                var m = ChatMessage(id: key, role: .assistant, parts: [], timestamp: held.ended, rowId: held.identity.finalRow)
                m.heldReply = .failed
                if let admission = held.identity.admission { bubbleAdmissions[key] = admission }
                placeHeld(m, after: held.after)
            }
        }
    }

    private func placeHeld(_ message: ChatMessage, after: String?) {
        insertMessage(message, at: after.flatMap { indexById[$0] }.map { $0 + 1 } ?? messages.count)
    }

    func retryHeldReply(_ messageId: String) {
        guard heldBotReplies[messageId] != nil, let i = indexById[messageId], messages[i].heldReply == .failed else { return }
        updateMessage(messageId) { $0.heldReply = .checking }
        scheduleFlush()
        readHeldBotReply(messageId)
    }
}
