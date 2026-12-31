import Foundation

/// Evidence for one ordinary prompt. A missing row is not a negative acknowledgement.
nonisolated enum SendDelivery: Hashable, Sendable {
    case notSubmitted, awaitingProof, settled, refused, unknown

    // A local refusal proves the RPC did not leave the device, but only a temporary transport
    // failure grants permission to try again. Never infer it from server codes or display text.
    static func retryableTransport(_ error: RPCError) -> Bool {
        switch error.localRefusal {
        case .offline, .paused, .socketDead, .unreachable, .timeout, .tailscaleOff, .unavailable,
             .heldUnreachable, .heldTimeout, .ssh(.unreachable), .ssh(.timeout): true
        default: false
        }
    }

    static func failure(_ error: Error) -> Self {
        guard let rpc = error as? RPCError else { return .awaitingProof }
        if rpc.isNotConnected { return .notSubmitted }
        if payloadConflict(rpc) || rpc.isTimeout || rpc.isConnectionLost || rpc.code == -32603 || rpc.code >= 5000
            || LiveChatSession.isOwnerUnconfirmed(rpc) { return .awaitingProof }
        return .refused
    }

    static func payloadConflict(_ error: RPCError) -> Bool {
        error.code == 4001 && error.data?["reason"]?.string == "admission_conflict"
            && error.data?["field"]?.string == "request_id"
            && error.data?["detail"]?.string == "this request id was already admitted with another payload"
    }

    /// The gateway itself said no: not a lost answer, a busy disk or a request that never left.
    static func isDefinite(_ error: Error) -> Bool {
        guard let rpc = error as? RPCError, rpc.localRefusal == nil else { return false }
        return failure(rpc) == .refused && rpc.data?["reason"]?.string != "admission_conflict"
    }

    static func visibleInputs(_ row: JSONValue) -> [String] {
        guard row["role"]?.string == "user", let id = HistoryPage.rowId(row), id > 0,
              !["hidden", "internal"].contains(row["display_kind"]?.string ?? ""),
              row["display_metadata"]?.looseObject?["model_only"]?.isTruthy != true, row["row_kind"]?.string != "compaction",
              row["truncated"]?.isTruthy != true, row["archived"]?.isTruthy != true else { return [] }
        var ids = Hydration.submissionIds(row)
        // Both history routes can expose joined IDs. Preserve wire spelling, including whitespace.
        let metadataInput = row["display_metadata"]?.looseObject?["input_id"]
        for value in [metadataInput] + (row["submission_ids"]?.array ?? []).map(Optional.some) {
            if let id = value?.nonEmptyString, !ids.contains(id) { ids.append(id) }
        }
        return ids
    }

    static func scoped(_ value: JSONValue, session: String, profile: String) -> Bool {
        guard let ref = value["ref"], ref["session_id"]?.string == session else { return false }
        return ref["profile_id"] == nil || ref["profile_id"]?.string == profile
    }

    static func receipt(_ value: JSONValue, admission: String, session: String, profile: String) -> Self {
        guard value["admission_id"]?.nonEmptyString == admission, scoped(value, session: session, profile: profile) else { return .unknown }
        switch value["status"]?.string {
        case "queued", "started": return .settled
        case "terminal":
            guard let outcome = value["outcome"]?.nonEmptyString,
                  ["completed", "failed", "interrupted", "steered"].contains(outcome) else { return .unknown }
            if outcome == "interrupted", let steer = value["steer_evidence"]?.string, steer != "consumed" { return .unknown }
            return .settled
        default: return .unknown
        }
    }
}

/// A restored bubble gets a fresh watcher. Only the original journal can authorize a write.
struct DeliveryWatch {
    let input: String
    let stored: String
    var holdsQueue: Bool
    let runtime: String?
    let expires: ContinuousClock.Instant
    var step = 0
    var needsSubscription = false
    let start = ContinuousClock.now
}

extension LiveChatSession {
    var deliverySignedIn: Bool {
        if case .signedOut = connection { return false }
        if case .signedOut = client.connectionState { return false }
        return true
    }

    var deliveryHeld: Bool {
        retryHeld || deliveryWatches.values.contains { $0.holdsQueue }
    }

    /// Only a binding for this logical session or the page fetched for it may move the read tip.
    /// A changed read address by itself never grants permission to replay.
    func readsDeliveryLineage(of owner: String) -> Bool {
        guard storedSessionId == owner, let readSessionId else { return false }
        if readSessionId == owner { return true }
        return runtimeSessionId == owner && deliveryTip?.owner == owner && deliveryTip?.id == readSessionId
    }

    func bindDeliveryPage(_ page: HistoryPage) {
        guard let id = page.sessionId, !id.isEmpty else { return }
        pageSessionId = id
        if let owner = storedSessionId, resolvedStoredId == nil, page.profile == nil || page.profile == profile {
            deliveryTip = (owner, id)
        }
    }

    func checksOrdinarySend(_ text: String) -> Bool {
        lostSends != nil && !account.isOpenClaw
            && (usesLinkedDraft ? validateLinkedSend != nil : ModelMutation.isAuthority(client))
            && !voiceHold && !VoiceChatRecord.isRecord(text) && !CardWire.isAnswer(text)
            && PhoneResultMessage.bubble(forStored: text) == nil && !SteerRule.isSlashCommand(ChatText.trimmed(text))
    }

    // A linked chat must still belong to this Bot before staging bytes and again
    // before prompt.submit. Losing the answer to this read is not a lost submit.
    func sourceStillAccepts(_ claim: SendRetry) async -> Bool {
        guard let validateLinkedSend else { return true }
        guard claim.owns(self) else { retireRetry(claim, edit: true, pause: true); return false }
        do {
            if try await validateLinkedSend(), claim.owns(self) { return true }
        } catch {
            linkedPreflightFailed(claim, error: error)
            return false
        }
        retireRetry(claim, edit: true, pause: true)
        return false
    }

    func linkedPreflightFailed(_ claim: SendRetry, error: Error) {
        guard claim.phase == .preparing else { return }
        let rpc = (error as? GatewayFailure).map { RPCError.notSent($0) } ?? (error as? RPCError)
        if let rpc, rpc.isTimeout || rpc.isConnectionLost || SendDelivery.retryableTransport(rpc) {
            waitToRetry(claim)
        } else {
            retireRetry(claim, edit: true, pause: true)
        }
    }

    // Freeze the actual authority frame, not the bubble (which may be only a title).
    // Canonical authority addresses the stored session directly. Never retarget an alias.
    @discardableResult func recordDispatch(_ id: String, input: String, text: String, point: SendPoint,
                                         params: JSONValue? = nil) -> LostSends.Entry? {
        guard deliveryOwner(), !chatGone, let chat = storedSessionId ?? readSessionId else { return nil }
        var entry = LostSends.Entry(id: id, text: ChatText.trimmed(text).isEmpty ? hqText("Attachment") : text,
                                    at: point.at, after: point.row, afterAt: point.rowAt, inputId: input, ordinary: true)
        if let params, let transport = client as? any ExactPromptClient, ModelMutation.isAuthority(client),
           let login = deliveryLogin(), !login.isEmpty, login != "legacy", deliverySignedIn,
           account.id == client.account.id, readsDeliveryLineage(of: chat),
           params["session_id"]?.string == chat, params["submission_id"]?.nonEmptyString == input,
           params["profile"]?.string == profileParam, !withdrawingIds.contains(id) {
            entry.replay = .init(account: account.id, login: login, profile: profile, target: chat,
                                 params: transport.freezePrompt(params))
        }
        guard let lostSends, lostSends.available(input, chatId: chat, to: self),
              lostSends.note(accountId: account.id, profile: profile, chatId: chat, entry: entry, immediate: true),
              lostSends.available(input, chatId: chat, to: self, claim: true) else { return nil }
        return entry
    }

    func submitRecorded(_ frozen: JSONValue?, params: JSONValue, timeout: Duration) async throws -> JSONValue {
        if let frozen, let transport = client as? any ExactPromptClient {
            return try await transport.submitExact(frozen, timeout: timeout)
        }
        return try await client.call("prompt.submit", params, timeout: timeout)
    }

    func revokeReplay(_ id: String? = nil) {
        guard let chat = storedSessionId else { return }
        guard let lostSends else { return }
        for entry in lostSends.entries(accountId: account.id, profile: profile, chatId: chat) where entry.replay != nil {
            guard id == nil || (lostAliases[entry.submission] ?? entry.id) == id,
                  lostSends.available(entry.submission, chatId: chat, to: self) else { continue }
            lostSends.revokeReplay(accountId: account.id, profile: profile, chatId: chat, input: entry.submission)
        }
    }

    private func replayable(_ id: String, session: String) -> LostSends.Entry.Replay? {
        guard ownsDelivery(id, session: session), !client.isShutDown, !account.locallyReadOnly,
              connection == .ready, client.connectionState == .ready, ModelMutation.isAuthority(client),
              !withdrawingIds.contains(id), !withdrawnSends.contains(id), !serverQueueHeld,
              !keepsQueue || queueStash.owns(accountId: account.id, scope: layoutScope, owner: self),
              let entry = lostSendEntry(id), entry.ordinary == true, entry.admission == nil, let request = entry.replay,
              request.account == account.id, client.account.id == account.id, request.login == deliveryLogin(),
              request.profile == profile, request.target == session, readsDeliveryLineage(of: session),
              request.params["session_id"]?.string == session, request.params["profile"]?.string == profileParam,
              request.params["submission_id"]?.nonEmptyString == entry.inputId,
              let text = request.params["text"]?.string, checksOrdinarySend(text) else { return nil }
        let age = Date().timeIntervalSince(entry.at)
        return age >= 0 && age < Self.admissionRetention - LostSends.clockSkewTolerance ? request : nil
    }

    // Called only by the coalesced reader. The response is a receipt of this exact RPC,
    // never a new optimistic turn. Failure cannot establish that the original was refused.
    func replayReceipt(_ id: String, session: String?) async -> Bool {
        guard let session, let transport = client as? any ExactPromptClient,
              let request = replayable(id, session: session) else { return false }
        if let validateLinkedSend {
            guard (try? await validateLinkedSend()) == true, replayable(id, session: session) == request else { return false }
        }
        deliveryWatches[id]?.needsSubscription = false
        let outcome = await Self.replayOutcome(request.params, on: transport, session: session, profile: profile,
                                                resumeRequired: { self.deliveryWatches[id]?.needsSubscription = true }) {
            replayable(id, session: session) == request
        }
        if let claim = deliveryWatches[id] {
            switch outcome {
            case .conflict, .refused(neverTaken: true):
                lostSends?.endReplay(accountId: account.id, profile: profile, chatId: claim.stored,
                                     input: claim.input, refused: outcome != .conflict)
            case .refused(neverTaken: false) where !claim.needsSubscription:
                revokeReplay(id)
            default: break
            }
        }
        return outcome == .settled
    }

    /// `refused(neverTaken:)`: the gateway said no. `neverTaken` only for refusals it makes after looking the
    /// request up, so an admitted copy would have answered instead.
    nonisolated enum ReplayOutcome: Equatable { case settled, refused(neverTaken: Bool), conflict, open }

    static func replayOutcome(_ params: JSONValue, on transport: any ExactPromptClient, session: String,
                              profile: String, resumeRequired: () -> Void = {},
                              current: () -> Bool) async -> ReplayOutcome {
        guard current() else { return .open }
        do {
            let result = try await transport.submitExact(params, timeout: .seconds(5))
            guard current(), result["input_id"] == nil || result["input_id"]?.string == params["submission_id"]?.string,
                  let admission = result["admission_id"]?.nonEmptyString else { return .open }
            return SendDelivery.receipt(result, admission: admission, session: session, profile: profile) == .settled ? .settled : .open
        } catch let error as RPCError {
            guard current() else { return .open }
            // On a fresh socket the ready event can beat session.activate. This refusal
            // precedes the admission lookup; the chat's normal reconnect is the wake.
            if error.data?["reason"]?.string == "permission_denied", error.data?["field"]?.string == "subscription",
               error.data?["detail"]?.string == "resume required" { resumeRequired() }
            if SendDelivery.payloadConflict(error) { return .conflict }
            guard SendDelivery.isDefinite(error) else { return .open }
            // A full queue, or files that are gone (`admit_attachments` reconciles an admitted request first).
            return .refused(neverTaken: ["queue_full", "invalid_params"].contains(error.data?["reason"]?.string ?? ""))
        } catch { return .open }
    }

    func watchDelivery(_ id: String, restored: Bool = false) {
        guard let entry = lostSendEntry(id), entry.ordinary == true,
              let stored = storedSessionId ?? readSessionId, readSessionId != nil else {
            updateMessage(id) { $0.delivery = .unknown; $0.isPending = false }
            changes.markState()
            scheduleFlush()
            return
        }
        // A restored FIFO stays parked. A fresh message typed during a recoverable
        // admission still waits behind it, without inheriting an upload retry claim.
        let pending = entry.replay.map { $0.target == stored && $0.login == deliveryLogin() } ?? false
        let remaining = Self.admissionRetention - LostSends.clockSkewTolerance - Date().timeIntervalSince(entry.at)
        // A known receipt may become readable after relaunch. Check it once on
        // open, never restart an exhausted ladder or revive its FIFO/write grant.
        let readOnly = restored && entry.gaveUp == true
        deliveryWatches[id] = DeliveryWatch(input: entry.submission, stored: stored, holdsQueue: !readOnly && (!restored || pending),
                                            runtime: runtimeSessionId, expires: .now + .seconds(max(0, min(remaining, Self.admissionRetention))),
                                            step: readOnly ? deliveryTimes.count : 0)
        scheduleDeliveryChecks(wake: readOnly)
    }

    // Only a positive reply to the original call takes the normal acknowledgement path.
    // If just its admission survived, keep that for prompt.receipt, never a different chat's.
    func acceptedSubmit(_ result: JSONValue, session: String, input: String, queued: Bool = false) -> Bool {
        guard result["ref"] == nil || SendDelivery.scoped(result, session: session, profile: profile),
              result["input_id"] == nil || result["input_id"]?.string == input else { return false }
        switch result["status"]?.string {
        case "started", "queued": return true
        case "streaming" where !queued: return true
        case "terminal" where result["outcome"]?.string == "completed": return true
        default:
            if let id = result["admission_id"]?.nonEmptyString, runtimeSessionId == session {
                rememberAdmissions([["input_id": .string(input), "admission_id": .string(id)]])
            }
            return false
        }
    }

    // A snapshot can identify an admission, but never proves that the message arrived.
    func rememberAdmissions(_ pending: JSONValue) {
        guard validateLinkedSend == nil || deliveryOwner() else { return }
        guard let session = runtimeSessionId, let lostSends, let chat = storedSessionId ?? readSessionId else { return }
        for row in pending.array ?? [] {
            guard let input = row["input_id"]?.nonEmptyString, let admission = row["admission_id"]?.nonEmptyString,
                  row["ref"] == nil || SendDelivery.scoped(row, session: session, profile: profile),
                  let id = restoredSubmission(input), var entry = lostSendEntry(id), entry.ordinary == true,
                  entry.payloadConflict != true, entry.refused != true, entry.admission == nil else { continue }
            entry.admission = admission
            lostSends.note(accountId: account.id, profile: profile, chatId: chat, entry: entry)
            // The snapshot may be the only source of the receipt key before suspension.
            lostSends.flush(accountId: account.id)
        }
    }

    func ownsDelivery(_ id: String, session: String?) -> Bool {
        guard !Task.isCancelled, isLive, !chatGone, deliveryOwner(), deliverySignedIn,
              !withdrawingIds.contains(id), runtimeSessionId == session, let claim = deliveryWatches[id], readsDeliveryLineage(of: claim.stored),
              let index = indexById[id], messages[index].delivery != nil,
              let entry = lostSendEntry(id), entry.submission == claim.input,
              lostSends?.available(claim.input, chatId: claim.stored, to: self) == true else { return false }
        return entry.replay.map { $0.login == deliveryLogin() } ?? true
    }

    func hasReceipt(_ id: String, session: String?) async -> Bool {
        guard let session, let claim = deliveryWatches[id], claim.runtime == nil || claim.runtime == session,
              let admission = lostSendEntry(id)?.admission, ownsDelivery(id, session: session) else { return false }
        var params: [String: JSONValue] = ["session_id": .string(session), "admission_id": .string(admission)]
        if let profileParam { params["profile"] = .string(profileParam) }
        guard let result = try? await client.call("prompt.receipt", .object(params), timeout: .seconds(4)) else { return false }
        return SendDelivery.receipt(result, admission: admission, session: session, profile: profile) == .settled
    }

    // Ownership gates I/O, never the deadline. After the ladder only a real wake can
    // spend a deferred last chance. Expiry itself is local and does not poll the gateway.
    private func nextDeliveryCheck(_ id: String, _ watch: DeliveryWatch) -> ContinuousClock.Instant? {
        guard let i = indexById[id], messages[i].delivery == .awaitingProof else { return nil }
        guard deliveryTimes.indices.contains(watch.step) else { return watch.expires }
        return min(watch.expires, watch.start + deliveryTimes[watch.step])
    }

    func scheduleDeliveryChecks(wake: Bool = false) {
        if wake { wakeRetries() }
        guard !deliveryWatches.isEmpty, isLive else { return }
        deliveryWake = deliveryWake || wake
        guard !deliveryReading else { return }
        deliveryTask?.cancel()
        let next = deliveryWatches.compactMap { nextDeliveryCheck($0.key, $0.value) }.min()
        guard let deadline = deliveryWake ? ContinuousClock.now : next else { deliveryTask = nil; return }
        deliveryTask = Task { [weak self] in
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard let self, !Task.isCancelled else { return }
            await self.readDeliveries()
        }
    }

    private enum Check { case ready, deferred, finished }

    private func check(_ id: String, _ claim: DeliveryWatch) -> Check {
        guard !chatGone, deliverySignedIn, storedSessionId == claim.stored,
              let entry = lostSendEntry(id), entry.submission == claim.input, entry.payloadConflict != true, entry.refused != true,
              entry.replay.map({ $0.login == deliveryLogin() }) ?? true,
              !keepsQueue || queueStash.owns(accountId: account.id, scope: layoutScope, owner: self) else { return .finished }
        if entry.gaveUp != true, claim.expires <= .now { return .finished }
        if runtimeSessionId == nil, entry.replay != nil || entry.admission != nil { return .deferred }
        guard readsDeliveryLineage(of: claim.stored) else { return .finished }
        guard deliveryOwner(), connection == .ready, client.connectionState == .ready,
              !client.isShutDown, !withdrawingIds.contains(id) else { return .deferred }
        return .ready
    }

    private func finishChecking(_ id: String, claim: DeliveryWatch) {
        if claim.holdsQueue, !ownsDelivery(id, session: runtimeSessionId) || (claim.runtime != nil && claim.runtime != runtimeSessionId) {
            // A purge, different owner or runtime replacement revokes this FIFO too.
            parkQueue()
        }
        deliveryWatches[id]?.holdsQueue = false
        deliveryWatches[id]?.step = deliveryTimes.count
        // A replaced screen may retire its own marker, never the successor's write permission.
        if !keepsQueue || queueStash.owns(accountId: account.id, scope: layoutScope, owner: self) {
            lostSends?.giveUp(accountId: account.id, profile: profile, chatId: claim.stored, input: claim.input)
        }
        let refused = lostSendEntry(id)?.refused == true
        updateMessage(id) { $0.delivery = refused ? .refused : .unknown; $0.isPending = false }
        changes.markState()
        scheduleFlush()
    }

    private func readDeliveries() async {
        let session = runtimeSessionId
        let now = ContinuousClock.now + .milliseconds(50)
        let due = Set(deliveryWatches.compactMap { id, watch in
            nextDeliveryCheck(id, watch).map { $0 <= now } == true ? id : nil
        })
        let wanted = deliveryWake ? Set(deliveryWatches.keys) : due
        deliveryWake = false
        let batch = wanted.filter { id in
            guard let claim = deliveryWatches[id], check(id, claim) == .ready else { return false }
            return ownsDelivery(id, session: session)
        }
        let held = deliveryHeld
        deliveryReading = true
        if !batch.isEmpty {
            _ = try? await untilDeadline(.now + deliveryReadBudget, late: { CancellationError() }) { [weak self] in
                _ = await self?.settle(batch, automatic: true)
            }
        }
        deliveryReading = false
        deliveryTask = nil
        guard isLive else { return }
        if Task.isCancelled {
            // A re-open can request a wake before cancellation of the previous reader returns.
            Task { [weak self] in self?.scheduleDeliveryChecks() }
            return
        }
        for id in wanted {
            guard let claim = deliveryWatches[id], let i = indexById[id], messages[i].delivery == .awaitingProof else { continue }
            let state = check(id, claim)
            if due.contains(id), claim.step < deliveryTimes.count { deliveryWatches[id]?.step += 1 }
            if state != .finished {
                guard deliveryWatches[id]?.step == deliveryTimes.count else { continue }
                if state == .deferred || session != runtimeSessionId || !batch.contains(id) { continue }
                if serverQueueHeld || claim.needsSubscription, let entry = lostSendEntry(id),
                   entry.replay != nil, entry.admission == nil { continue }
            }
            finishChecking(id, claim: claim)
        }
        if held && !deliveryHeld, session == runtimeSessionId, deliveryOwner(), deliverySignedIn,
           !keepsQueue || queueStash.owns(accountId: account.id, scope: layoutScope, owner: self) { drainQueueHead() }
        scheduleDeliveryChecks()
        endAwayDrainIfDone()
    }
}
