import Foundation

extension LiveChatSession {
    /// A cut commits separately from the next send. Never restore the old transcript on submit refusal.
    func authorityRewind(_ intent: RewindMutation.Intent) async throws {
        guard !turn.busy else { throw MenusError("Wait for this reply to finish before rewinding.") }
        guard !authorityRewinding else { throw MenusError("A rewind is already in progress.") }
        guard let session = runtimeSessionId ?? readSessionId else { throw MenusError.loading }
        authorityRewinding = true
        defer { authorityRewinding = false }
        let receipt = try await RewindMutation.send(client, session: session, profile: profileParam, intent: intent)
        // Refresh from the owner, not a loaded phone page or a stale REST tail. Keep the receipt until this read
        // succeeds: retrying a failed post-commit refresh must NOT cut the preceding user turn as well.
        guard let owner = receipt["session_id"]?.nonEmptyString else { throw MenusError.loading }
        let refreshed: JSONValue
        do {
            refreshed = try await RewindMutation.resume(client, session: owner, profile: profileParam)
        } catch {
            throw MenusError("The rewind was saved, but the chat couldn’t refresh. Try the same action again.")
        }
        bindRuntime(refreshed)
        let rows = refreshed["messages"]?.array ?? []
        let page = HistoryPage(sessionId: refreshed["stored_session_id"]?.nonEmptyString ?? readSessionId ?? owner,
                               profile: profileParam, rows: rows, pagination: nil, requestedLimit: nil,
                               requestedOffset: 0, order: "oldest")
        // Ordinary history merging deliberately preserves local sends. A rewind explicitly removes those too;
        // otherwise the just-removed local user/reply pair survives the authoritative refresh as duplicate bubbles.
        if let row = receipt["target_message"]?["id"]?.positiveInt {
            let boundary = messages.firstIndex { message in
                [message.rowId, metaById[message.id]?.firstRowId].compactMap { $0 }.contains { $0 >= row }
            }
            if let boundary {
                let kept = Array(messages[..<boundary])
                let ids = Set(kept.map(\.id))
                messages = TranscriptMerge.diff(old: messages, new: kept, into: &changes)
                metaById = metaById.filter { ids.contains($0.key) }
                rebuildIndex()
                if let stream = turn.streamId, !ids.contains(stream) { turn.streamId = nil; turn.openPart = nil }
            }
        }
        // Any tail read already in flight belongs to the pre-refresh transcript, even if it ignores cancellation.
        tailReadApplied = tailReadSerial
        applyFirstPage(page, Hydration.fold(rows))
        menus.contextEstimate = nil
        scheduleFlush()
        RewindMutation.acknowledge(client, session: session, profile: profileParam)
        let original = RewindMutation.text(receipt["target_message"]?["content"]) ?? ""
        switch intent {
        case .undo:
            menus.hooks.prefill?(original)
        case .retry, .submit:
            let text: String
            if case .submit(_, let edited) = intent { text = edited } else { text = original }
            // Release before entering the ordinary send path; no legacy rewind params or rollback snapshot.
            authorityRewinding = false
            guard !turn.busy else {
                menus.hooks.prefill?(text)
                throw MenusError("The rewind was saved. A new reply started; your message is back in the composer.")
            }
            send(text)
        }
    }

    func slashAuthorityRewind(name: String, arg: String, shown: String?) async {
        let intent: RewindMutation.Intent
        if name == "undo" {
            guard arg.isEmpty || (arg.first != "0" && arg.allSatisfy({ $0.isASCII && $0.isNumber })),
                  let count = arg.isEmpty ? 1 : Int(arg), count > 0 else {
                appendSlashRow(command: shown, output: "Usage: /undo [positive number of turns]")
                return
            }
            intent = .undo(count)
        } else {
            guard arg.isEmpty else {
                appendSlashRow(command: shown, output: "Usage: /retry")
                return
            }
            intent = .retry
        }
        do {
            try await authorityRewind(intent)
            if name == "undo" { appendSlashRow(command: shown, output: "Rewound the chat. Your message is back in the composer. Files are unchanged.") }
        } catch {
            appendSlashRow(command: shown, output: "error: \(MenusError.text(error))")
        }
    }
}
