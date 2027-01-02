import Foundation

extension LiveChatSession {
    /// Display only: neither the read watermark nor the join target moves until backfill lands.
    struct HistoryPreview {
        let reach: ([JSONValue]) -> Bool
        let seen: Date?
        let ids: Set<String>
    }

    /// Stop at the first unfinished turn. A folded assistant can already have text during
    /// tool use; only a separate final after all matching results closes the turn.
    private static func previewEnd(_ rows: [JSONValue]) -> Int {
        let starts = rows.indices.filter { isTurnStart(rows[$0]) }
        for (start, end) in zip(starts, starts.dropFirst() + [rows.endIndex]) {
            let final = rows[end - 1]
            guard rows[start]["role"]?.string == "user", final["role"]?.string == "assistant",
                  final["tool_calls"]?.array?.isEmpty != false,
                  final["finish_reason"]?.string.map({ ["stop", "end_turn", "completed"].contains($0) }) ?? true,
                  !Hydration.text(from: final["content"] ?? .null).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return start }
            var pending = Set<String>()
            for row in rows[start..<end] {
                for call in row["tool_calls"]?.array ?? [] {
                    guard let id = call["id"]?.nonEmptyString, pending.insert(id).inserted else { return start }
                }
                if row["role"]?.string == "tool" {
                    guard let id = row["tool_call_id"]?.nonEmptyString, pending.remove(id) != nil else { return start }
                }
            }
            guard pending.isEmpty else { return start }
        }
        return rows.endIndex
    }

    func finishHistoryPreview() {
        guard let preview = historyPreview else { return }
        historyPreview = nil
        // Invalidate thread layout even when the answer itself didn't change.
        if let id = messages.last(where: { preview.ids.contains($0.id) })?.id { changes.update(id) }
    }

    /// The small read already contains new turns, but may start halfway through an older reply.
    /// Append only turns starting beyond everything shown. Don't advance paging, seen state or the
    /// cache until the larger read joins them; a concurrent refresh must reach the same old prompt.
    func previewNewTurns(_ page: HistoryPage, stored: String, isCurrent: () -> Bool) async {
        let through = OpenJoint.savedThrough(messages, meta: metaById)
        guard observing, parking, !account.isOpenClaw, historyPreview == nil, !turn.busy,
              page.isLatestTail, page.sessionId == stored, (page.profile ?? profile) == profile,
              through != nil || messages.isEmpty,
              let start = page.rows.firstIndex(where: Self.isTurnStart) else { return }
        let suffix = Array(page.rows[start...])
        var previous = through ?? 0
        for row in suffix {
            guard let id = HistoryPage.rowId(row), id > previous else { return }
            previous = id
        }
        let end = Self.previewEnd(suffix)
        guard end > 0 else { return }
        let preview = await Self.foldOffMain(Array(suffix[..<end]), accountId: account.id,
                                             threadFirstUserRow: menus.isThread ? threadFirstUserRow : nil)
        guard !Task.isCancelled, isCurrent(), observing, parking, readSessionId == stored,
              historyPreview == nil, !turn.busy, turn.streamId == nil,
              preview.messages.first?.role == .user, preview.messages.last?.role == .assistant,
              preview.messages.allSatisfy({ message in
                  !message.isPending && !message.isStreaming && message.error == nil &&
                  (message.role != .assistant || (preview.meta[message.id]?.durableComplete == true && !message.plainText.isEmpty))
              }),
              messages.allSatisfy({ !$0.isLocal && !($0.isPending || $0.isStreaming) }),
              OpenJoint.savedThrough(messages, meta: metaById) == through else { return }
        historyPreview = HistoryPreview(reach: tailReach(), seen: seenThrough, ids: Set(preview.messages.map(\.id)))
        replaceTranscript(with: preview, replaceAll: through == nil)
        if through == nil {
            changes.markState(); scheduleFlush()
            ChatPerf.mark("chat.firstCompleteTail")
        }
        AppLog.trace("history", "preview \(logIds): \(preview.messages.count) messages before backfill")
    }
}
