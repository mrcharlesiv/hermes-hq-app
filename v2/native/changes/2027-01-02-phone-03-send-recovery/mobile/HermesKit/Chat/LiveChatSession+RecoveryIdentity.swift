import Foundation

extension LiveChatSession {
    func withdrawalRecord(_ id: String) -> SentRecord? {
        if let sent = sentRecords[id] { return sent }
        // Restoring changes the local id. Only the original frozen plain-text
        // request identifies both the delivery and the words we could return.
        guard let entry = lostSendEntry(id), let request = entry.replay,
              request.account == account.id, request.login == deliveryLogin(), request.profile == profile,
              request.target == runtimeSessionId, readsDeliveryLineage(of: request.target),
              request.params["submission_id"]?.string == entry.submission,
              request.params["text"]?.string == entry.text, request.params["attachments"] == nil,
              request.params["reply_to"] == nil else { return nil }
        return SentRecord(text: entry.text, queued: request.params["queued"]?.bool == true)
    }

    func isHistoricalPlaceholder(_ id: String) -> Bool {
        guard id.hasPrefix("local-user-lost-"), let entry = lostSendEntry(id) else { return false }
        let later = entry.at.addingTimeInterval(LostSends.clockSkewTolerance)
        return messages.contains { $0.rowId != nil && ($0.timestamp ?? .distantPast) > later }
    }
}

extension LostSends.Entry {
    nonisolated struct Replay: Codable, Hashable, Sendable {
        let account: String
        let login: String
        let profile: String
        let target: String
        let params: JSONValue
    }
    var notDeliveredText: String? { ordinary == true ? nil : text }
}
