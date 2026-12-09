import Foundation

/// Complete read-only presentation context for unread classification. A fixed tail can miss an earlier visible
/// reply or the prompt that began a bot exchange. Three Sessions reads at most are scheduled by the store.
nonisolated enum UnreadHistory {
    @concurrent
    static func read(client: any GatewayClient, session: String, profile: String) async -> [JSONValue]? {
        let path = "/api/sessions/\(HistoryRequest.encodePathSegment(session))/messages"
        var rows: [JSONValue] = []
        var ids = Set<Int>()
        while !Task.isCancelled {
            let query = [URLQueryItem(name: "profile", value: profile),
                         URLQueryItem(name: "limit", value: "200"), URLQueryItem(name: "offset", value: String(rows.count)),
                         URLQueryItem(name: "order", value: "latest"), URLQueryItem(name: "inline_images", value: "false")]
            guard let data = try? await client.get(path, query), let root = try? JSONValue.parseFast(data),
                  let page = root["messages"]?.array else { return nil }
            // Legacy endpoints that ignore offset must not loop forever or silently claim complete history.
            for message in page {
                if let id = HistoryPage.rowId(message), !ids.insert(id).inserted { return nil }
            }
            rows += page
            if page.count < 200 { break }
        }
        return Task.isCancelled ? nil : rows
    }
}
