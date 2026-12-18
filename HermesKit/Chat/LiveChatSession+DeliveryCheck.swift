// "Delivery unconfirmed" (docs/spec/04-send-stream-stop.md §2.5, docs/spec/3x-sessions.md §9.4): the read-only look in the
// stored chat that clears a mark Hermes already holds, and what Send Again does with it. Never resends by itself.
//
// One rule decides whether a stored row is a send: `SendPoint.judge` (the same one `storedCopy` uses): past the rows the
// chat showed when the send was made, and written after the newest row the gateway itself stamped (its own clock, so a
// gateway clock behind the phone's changes nothing). A row with the send's words past those rows whose time can't be
// trusted is "couldn't tell", never "not stored". Each stored row answers at most one send, the oldest send first, so two
// lost "yes" with one stored row clear one mark, and an earlier "yes" whose answer carried no row number is not taken
// for the proof of a later one.

import Foundation

/// What the stored chat says about one send.
nonisolated enum DeliveryVerdict: Sendable, Equatable {
    case delivered(row: Int?)   // Hermes holds it (row: its stored row id, nil when its copy is already shown)
    case absent                 // the stored chat was read back to the send's point and it is not there
    case unknown                // couldn't tell: no read, or the read never reached the send's point
}

/// The answer of one read of the stored chat for a set of sends.
struct DeliverySettlement {
    var verdicts: [String: DeliveryVerdict]
    /// A page could not be read (a failed read is worth trying again; a read that hit the page cap is not).
    var readFailed: Bool
}

extension LiveChatSession {
    /// Reads of the stored chat at a mark: first page, then pages this size, up to `maxPages` in all.
    nonisolated static let deliveryPageRows = 120
    nonisolated static let deliveryMaxPages = 25
    nonisolated static let reconcileRetries = 2
    /// A mark older than this is read for in the stored chat only at a reconnect's end (once), or when asked for with Check
    /// and Send Again: reading far back on every tail read costs more than it is worth. The free look at what the chat already
    /// shows (step 1 of `settle`) is never held to it.
    nonisolated static let autoReconcileWindow: TimeInterval = 600
    /// A Send Again press that waits for the link is dropped after this.
    nonisolated static let sendAgainHoldSeconds = 120
    /// How long the gateway keeps an admission its submission id can replay: for the life of its chat, and seven days after
    /// the chat is deleted (`RETRY_HORIZON_S`). A send older than a week reads the stored chat instead.
    nonisolated static let admissionRetention: TimeInterval = 7 * 86_400

    // MARK: What is waiting for a stored row

    /// Where a send was made: kept at send time, else the point its kept entry has, else its own time.
    func sendPointOf(_ message: ChatMessage) -> SendPoint {
        if let point = sendPoints[message.id] { return point }
        if let entry = lostSendEntry(message.id) { return SendPoint(row: entry.after, at: entry.at, rowAt: entry.afterAt) }
        return SendPoint(row: nil, at: message.timestamp ?? Date())
    }

    private var markedSendIds: [String] {
        messages.filter { $0.role == .user && $0.isLocal && $0.error == Self.unconfirmedMark }.map(\.id)
    }

    private struct Waiting {
        var id: String
        var words: String
        var point: SendPoint
        /// Read for in the stored chat now (a mark inside the window, or an old one at a reconnect's end, once).
        var marked: Bool
        /// A mark kept out of the read (too old): only the on-screen twin can settle it, and the read need not reach it.
        var stale: Bool
        /// The newest stored row an earlier read found this send's words not in (rows up to it need no second look).
        var checked: Int
    }

    /// This screen's sends that no stored row has been matched to yet, oldest first: the marked ones (all of them, for the
    /// free on-screen twin match; the window only decides which are read for), and the earlier ones with no row number of
    /// their own (they may hold the stored rows a marked send's words would also match).
    private func waitingSends(including wanted: Set<String>, readOld: Bool) -> [Waiting] {
        messages.compactMap { message in
            guard message.role == .user, message.isLocal, message.rowId == nil else { return nil }
            let point = sendPointOf(message)
            let isMark = message.error == Self.unconfirmedMark
            guard isMark || wanted.contains(message.id) || (sendPoints[message.id] != nil && message.error == nil) else { return nil }
            let recent = Date().timeIntervalSince(point.at) < Self.autoReconcileWindow
            let reads = isMark && (recent || (readOld && checkedThrough[message.id] == nil))
            let sentText = Self.sentTitles.prompt(forTitle: message.plainText) ?? message.plainText     // [presence]
            return Waiting(id: message.id, words: Hydration.userDisplayKey(sentText), point: point, marked: reads,
                           stale: isMark && !reads && !wanted.contains(message.id), checked: checkedThrough[message.id] ?? 0)
        }
    }

    // MARK: The read

    /// The stored user rows from the newest back to the oldest send point asked for, paged by `next_cursor` /
    /// `next_offset` until a row at or before that point appears or the chat has no more. `complete`: the rows reach it.
    /// `failed`: a page could not be read. nil: no page could be read. A page holds tool rows too (and the performance
    /// route's is capped by bytes), so one page can hold fewer rows than asked and none of the user's.
    private func readStoredRows(stored: String, covers: ([JSONValue]) -> Bool) async -> (rows: [JSONValue], complete: Bool, failed: Bool)? {
        var request = HistoryRequest(storedSessionId: stored, profile: profileParam, limit: 24)
        var rows: [JSONValue] = []
        var pages = 0
        while true {
            guard let (page, usedPlugin) = try? await HistoryAPI.fetch(client: client, request: request, features: perfFeatures) else {
                AppLog.note("send", "check delivery in \(logIds): read failed after \(pages) page(s), couldn't tell")
                return pages == 0 ? nil : (rows, false, true)
            }
            pages += 1
            rows += page.rows
            if covers(rows) { return (rows, true, false) }
            guard page.possiblyTruncated else { return (rows, true, false) }   // the whole chat was read
            guard pages < Self.deliveryMaxPages else { break }
            // The plugin route pages by offset only; the core route also gives an opaque cursor.
            if !usedPlugin, let cursor = page.pagination?.nextCursor, cursor != request.beforeCursor {
                request.beforeCursor = cursor
                request.offset = 0
            } else if page.nextOffset > request.offset {
                request.beforeCursor = nil
                request.offset = page.nextOffset
            } else {
                break
            }
            request.limit = Self.deliveryPageRows
        }
        AppLog.note("send", "check delivery in \(logIds): \(pages) pages read and the send's point not reached, couldn't tell")
        return (rows, false, false)
    }

    /// Whether `rows` (a read from the newest end) reach back to a send's point: a row at or before the newest row it was
    /// sent below (or one an earlier read already went through), or one the gateway wrote no later than the newest row it
    /// stamped when the send was made. Only a send that knew no row at all falls back to the phone's clock.
    private static func reaches(_ point: SendPoint, checked: Int, _ rows: [JSONValue]) -> Bool {
        let floorRow = max(point.row ?? 0, checked)
        if floorRow > 0 { return rows.contains { (HistoryPage.rowId($0) ?? Int.max) <= floorRow } }
        func written(_ row: JSONValue) -> Double? { row["timestamp"]?.double.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } }
        if let rowAt = point.rowAt {
            return rows.contains { written($0).map { $0 <= rowAt.timeIntervalSince1970 } ?? false }
        }
        guard point.row == nil else { return false }
        let floor = point.at.addingTimeInterval(-LostSends.clockSkewTolerance).timeIntervalSince1970
        return rows.contains { written($0).map { $0 < floor } ?? false }
    }

    // MARK: Settling

    /// Looks for each of `wanted` (sends of this screen) in the stored chat with one read, and clears the marks Hermes
    /// holds. Read-only: nothing is sent.
    func settleDeliveries(_ wanted: Set<String>) async -> [String: DeliveryVerdict] {
        await settle(wanted).verdicts
    }

    func settle(_ wanted: Set<String>, readOld: Bool = false) async -> DeliverySettlement {
        var verdicts: [String: DeliveryVerdict] = [:]
        let waiting = waitingSends(including: wanted, readOld: readOld)
        guard !(wanted.isEmpty && waiting.isEmpty) else { return DeliverySettlement(verdicts: verdicts, readFailed: false) }
        guard let stored = readSessionId else {
            AppLog.note("send", "check delivery in \(logIds): no stored chat id to look in")
            return DeliverySettlement(verdicts: Dictionary(uniqueKeysWithValues: wanted.map { ($0, .unknown) }), readFailed: false)
        }
        var taken = Set(messages.compactMap { $0.role == .user ? $0.rowId : nil })    // rows a bubble already shows
        var delivered: [String: (row: Int?, twin: ChatMessage?)] = [:]
        var copies = Set<Int>()
        var open: [Waiting] = []
        var readFailed = false
        // 1. A Hermes copy of the send already drawn (a stored row on screen with the same words past its point).
        for send in waiting {
            guard let message = indexById[send.id].map({ messages[$0] }) else { continue }
            let text = Self.sentTitles.prompt(forTitle: message.plainText) ?? message.plainText
            if let copy = storedCopy(of: text, after: send.point.row, since: send.point.at, rowAt: send.point.rowAt, skipping: copies) {
                if let row = copy.rowId { copies.insert(row) }
                delivered[send.id] = (copy.rowId, copy)
            } else {
                open.append(send)
            }
        }
        // 2. The stored chat, read once for them all.
        var complete = false
        var rows: [JSONValue] = []
        if open.contains(where: { wanted.contains($0.id) || $0.marked }) {
            let sends = open.filter { !$0.stale }
            if let read = await readStoredRows(stored: stored, covers: { rows in sends.allSatisfy { Self.reaches($0.point, checked: $0.checked, rows) } }) {
                rows = read.rows
                complete = read.complete
                readFailed = read.failed
            } else {
                rows = []
                readFailed = true
            }
            // An old mark's one read is spent whatever came of it (cap, failure, absent): it is not read again at every reconnect.
            for send in open where send.marked && Date().timeIntervalSince(send.point.at) >= Self.autoReconcileWindow {
                checkedThrough[send.id] = checkedThrough[send.id] ?? 0
            }
            let fetched = !rows.isEmpty || complete
            let newest = rows.compactMap { HistoryPage.rowId($0) }.max()
            let users: [(id: Int, words: String, at: Date?)] = rows.compactMap { row in
                guard row["role"]?.string == "user", let id = HistoryPage.rowId(row) else { return nil }
                let words = Hydration.userDisplayKey(Hydration.displayContent(role: "user", content: row["content"]))     // [attachments]
                return (id, words, row["timestamp"]?.double.flatMap { $0.isFinite && $0 > 0 ? Date(timeIntervalSince1970: $0) : nil })
            }.sorted { $0.id < $1.id }
            for send in open {
                var match: Int?
                var doubtful = false
                for user in users where user.words == send.words && !taken.contains(user.id) {
                    switch send.point.judge(row: user.id, timestamp: user.at) {
                    case .yes: match = user.id
                    case .doubtful: doubtful = true
                    case .no: break
                    }
                    if match != nil { break }
                }
                if let match {
                    taken.insert(match)
                    delivered[send.id] = (match, nil)
                } else if doubtful {
                    // The words are stored past the rows this send knew, but their time can't be held against the send's
                    // (a gateway clock behind the phone's): never "not stored", so Send Again asks instead of resending.
                    AppLog.note("send", "check delivery \(AppLog.tag(send.id)) in \(logIds): the words are stored past the send's rows but their time doesn't fit, couldn't tell")
                    verdicts[send.id] = .unknown
                } else if fetched, complete || Self.reaches(send.point, checked: send.checked, rows) {
                    verdicts[send.id] = .absent
                    if let newest { checkedThrough[send.id] = max(checkedThrough[send.id] ?? 0, newest) }
                } else {
                    verdicts[send.id] = .unknown
                }
            }
        } else {
            for send in open { verdicts[send.id] = .unknown }
        }
        // 3. Apply: a send that still stands as it was.
        for (id, found) in delivered {
            guard let index = indexById[id], messages[index].error != nil || wanted.contains(id) else { continue }
            let marked = messages[index].error == Self.unconfirmedMark
            if let twin = found.twin, indexById[twin.id] != nil {       // the copy may be gone while the read ran
                AppLog.note("send", "send \(AppLog.tag(id)) in \(logIds): Hermes' copy (row \(found.row.map(String.init) ?? "-")) is already shown; unconfirmed mark and its twin bubble go")
                if turn.userAnchorId == id { turn.userAnchorId = twin.id }
                removeMessage(id)
            } else {
                AppLog.trace("send", "check delivery \(AppLog.tag(id)) in \(logIds): delivered as row \(found.row.map(String.init) ?? "-") (mark cleared)")
                updateMessage(id) { m in m.error = nil; m.rowId = found.row ?? m.rowId }
                if marked { startRefresh(force: true) }
            }
            sendPoints[id] = nil
            sentRecords[id] = nil
            checkedThrough[id] = nil
            clearLostSend(id)                            // [sessions-m9]
            verdicts[id] = .delivered(row: found.row)
        }
        if !delivered.isEmpty { changes.markState(); scheduleFlush() }
        for id in wanted where verdicts[id] == nil { verdicts[id] = .unknown }
        return DeliverySettlement(verdicts: verdicts, readFailed: readFailed)
    }

    /// The read-only "Check" for a "Delivery unconfirmed" message (04 §2.5): looks for it in the stored transcript.
    /// `true` = delivered (the mark is cleared), `false` = not there, `nil` = couldn't tell. Never resends.
    func checkDelivery(_ messageId: String) async -> Bool? {
        guard indexById[messageId] != nil else { return nil }
        switch await settleDeliveries([messageId])[messageId] ?? .unknown {
        case .delivered: return true
        case .absent: return false
        case .unknown: return nil
        }
    }

    // MARK: When to look

    /// Looks in the stored chat once for every send marked "Delivery unconfirmed" and clears the marks Hermes already
    /// holds (read-only, never resends). Runs when a mark is drawn, when a reconnect ends, when a turn ends and after a
    /// tail read: any can come after the others. Every mark gets the free look at what the chat already shows; the read of
    /// the stored chat is for marks inside `autoReconcileWindow`, and, at a reconnect's end (`reconnectEnd`), once for an
    /// older one too. A mark whose read FAILED is tried again, a few times, by one retry that the next look replaces; a
    /// read that only stopped at the page cap is not repeated. At a reconnect's end the Send Again presses that waited for
    /// the link are carried out too, once the link is up.
    func reconcileUnconfirmedSends(retries: Int = LiveChatSession.reconcileRetries, reconnectEnd: Bool = false) {
        sendPoints = sendPoints.filter { indexById[$0.key] != nil }
        sentRecords = sentRecords.filter { indexById[$0.key] != nil }
        checkedThrough = checkedThrough.filter { indexById[$0.key] != nil }
        let owed = reconnectEnd && !linkIsAway ? pendingSendAgain : []
        owed.forEach { releaseSendAgainHold($0, notify: false) }          // the bubble's state goes on from here
        let todo = markedSendIds.filter { reconcilingSends.insert($0).inserted }
        // Send Again waiting on the link: an authority gateway replays the same admission (no look needed).
        var checking: [String] = []
        for id in owed {
            if let index = indexById[id], messages[index].error != nil {
                if canResubmitSameAdmission(id) { onSendAgainChecking?(id, false); resend(id) } else { checking.append(id) }
            } else {
                // Settled while it waited (the stored chat held it: another read cleared the mark).
                onSendAgainChecking?(id, false)
                finishSendAgain(id, .delivered(row: nil))
            }
        }
        guard !todo.isEmpty || !checking.isEmpty else { return }
        reconcileRetryTask?.cancel()                    // this look replaces a retry that was waiting
        reconcileRetryTask = nil
        checking.forEach { sendAgainChecking.insert($0) }          // its bubble already says it is checking
        let watching = observing
        Task { [weak self] in
            guard let self else { return }
            let settlement = await self.settle(Set(checking), readOld: reconnectEnd)
            let verdicts = settlement.verdicts
            self.reconcilingSends.subtract(todo)
            for id in todo {
                if case .delivered = verdicts[id] ?? .unknown {
                    AppLog.note("send", "send \(AppLog.tag(id)): the stored chat holds it after all; unconfirmed mark cleared")
                }
            }
            for id in checking {
                self.sendAgainChecking.remove(id)
                self.onSendAgainChecking?(id, false)
                if watching && !self.observing { continue }                // the chat closed during the read: nothing is sent or held
                self.finishSendAgain(id, verdicts[id] ?? .unknown)
            }
            let unsettled = todo.filter { id in
                verdicts[id] == .unknown && self.indexById[id].map { self.messages[$0].error == Self.unconfirmedMark } == true
            }
            if settlement.readFailed, !unsettled.isEmpty, retries > 0 { self.scheduleReconcileRetry(retries - 1) }
        }
    }

    /// One retry at a time: a new one replaces the one waiting, and it holds the chat only weakly.
    private func scheduleReconcileRetry(_ retries: Int) {
        reconcileRetryTask?.cancel()
        reconcileRetryCount += 1
        let delay = reconcileRetryDelay
        reconcileRetryTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.reconcileRetryTask = nil
            self.reconcileUnconfirmedSends(retries: retries)
        }
    }

    /// A turn ended. Its end names the stored row of the prompt it answered (`persisted_turn.user_row_id`): when the
    /// turn is a marked send's own, that is the exact row, no words to compare. It counts only as the end of that send's
    /// own turn: behind a Stop it is the stopped send's turn, and only for a row past the rows the send was made below (an
    /// older or another turn's end names an older row). Any other mark is looked for in the chat, now that the turn's rows
    /// are stored.
    func settleMarksAtTurnEnd(userRow: Int?) {
        guard !markedSendIds.isEmpty else { return }
        if let userRow, let anchor = turn.submitHeld ? turn.stoppedAnchorId : turn.userAnchorId, let index = indexById[anchor], messages[index].isLocal,
           messages[index].error == Self.unconfirmedMark, messages[index].rowId == nil,
           userRow > (sendPointOf(messages[index]).row ?? 0),
           !messages.contains(where: { $0.role == .user && $0.rowId == userRow }) {
            AppLog.note("send", "send \(AppLog.tag(anchor)) in \(logIds): its turn ended naming user row \(userRow); unconfirmed mark cleared")
            updateMessage(anchor) { m in m.error = nil; m.rowId = userRow }
            sendPoints[anchor] = nil
            sentRecords[anchor] = nil
            checkedThrough[anchor] = nil
            clearLostSend(anchor)
        }
        reconcileUnconfirmedSends()
    }

    // MARK: Send Again

    /// Whether the link is away for now (a reconnect will end it): a look or a send made now would never go out.
    var linkIsAway: Bool {
        switch connection {
        case .connecting, .reconnecting, .offline: return true
        case .ready, .signedOut: return false
        }
    }

    /// An authority gateway keeps one admission per submission id: sending the same words again under the original id
    /// replays that admission whether or not the first copy arrived (before its busy checks: `admit_session_input` answers
    /// an exact retry from the stored row first), so no look is needed (and none can mislead). The row outlives the send by
    /// the life of its chat, so only a send older than the retention is read for instead.
    func canResubmitSameAdmission(_ messageId: String) -> Bool {
        guard ModelMutation.isAuthority(client), sentRecords[messageId] != nil, let index = indexById[messageId] else { return false }
        return Date().timeIntervalSince(sendPointOf(messages[index]).at) < Self.admissionRetention
    }

    // MARK: A Send Again that waits

    /// What the bubble of a held Send Again says, by message id.
    var heldSendAgain: [String: String] {
        Dictionary(uniqueKeysWithValues: pendingSendAgain.map { ($0, AttachmentUploadError.waitingForConnection) })
    }

    /// The press is kept for the link (carried out when the reconnect ends and the link is up). It expires after two
    /// minutes; a tap on the bubble, a delete or leaving the chat cancels it.
    func holdSendAgain(_ messageId: String) {
        AppLog.note("send", "send again \(AppLog.tag(messageId)) in \(logIds): link away, kept until it is back")
        if !pendingSendAgain.contains(messageId) { pendingSendAgain.append(messageId) }
        sendAgainExpiry[messageId]?.cancel()
        let limit = sendAgainHoldLimit
        sendAgainExpiry[messageId] = Task { [weak self] in
            try? await Task.sleep(for: limit)
            guard !Task.isCancelled, let self, self.pendingSendAgain.contains(messageId) else { return }
            AppLog.note("send", "send again \(AppLog.tag(messageId)) in \(self.logIds): waited too long, dropped")
            self.releaseSendAgainHold(messageId)
            self.onNotice?("Send Again didn’t go out. Try it again.")
        }
        onSendAgainChecking?(messageId, true)
        onNotice?(AttachmentUploadError.waitingForConnection)
    }

    /// The hold ends (carried out, cancelled, expired): the bubble goes back to "Delivery Unconfirmed · Check".
    func releaseSendAgainHold(_ messageId: String, notify: Bool = true) {
        sendAgainExpiry[messageId]?.cancel()
        sendAgainExpiry[messageId] = nil
        guard pendingSendAgain.contains(messageId) else { return }
        pendingSendAgain.removeAll { $0 == messageId }
        if notify { onSendAgainChecking?(messageId, false) }
    }

    /// A tap on the waiting bubble: the press is dropped.
    func cancelSendAgain(_ messageId: String) {
        guard pendingSendAgain.contains(messageId) else { return }
        AppLog.note("send", "send again \(AppLog.tag(messageId)) in \(logIds): cancelled by the person")
        releaseSendAgainHold(messageId)
    }

    /// The chat left the screen: nothing it waits for is carried out unseen.
    func dropHeldSendAgain() {
        for id in pendingSendAgain { releaseSendAgainHold(id) }
    }

    /// The answer to a Send Again that looked first (or waited for the link to).
    func finishSendAgain(_ messageId: String, _ verdict: DeliveryVerdict) {
        switch verdict {
        case .delivered:
            AppLog.note("send", "send again \(AppLog.tag(messageId)) in \(logIds): the stored chat holds it, not sent again")
            // Said only while its bubble is still there and its mark is gone; a bubble that was replaced by Hermes' own
            // copy (or deleted) says nothing.
            if let index = indexById[messageId], messages[index].error == nil {
                onNotice?("\(HostWord.sentence) already has this message.")
            }
        case .absent:
            resend(messageId)
        case .unknown:
            guard let index = indexById[messageId], messages[index].error != nil else { return }   // gone meanwhile
            if linkIsAway {
                holdSendAgain(messageId)
            } else if let ask = onSendAgainUncheckable {
                AppLog.note("send", "send again \(AppLog.tag(messageId)) in \(logIds): couldn't check the stored chat, asking")
                ask(messageId)
            } else {
                AppLog.note("send", "send again \(AppLog.tag(messageId)) in \(logIds): couldn't check the stored chat, not sent")
                onNotice?("Couldn’t check right now. Try again in a moment.")
            }
        }
    }
}
