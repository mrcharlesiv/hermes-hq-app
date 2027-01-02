import Foundation

/// A finished tool row can also mean that the stream stopped. Re-read the stored
/// invocation and its actual result before reserving a cart. Never retain the raw
/// history, address, or approval link in the synced document.
nonisolated enum ShoppingCartReceipt {
    static func verify(client: any GatewayClient, profile: String, sid: String,
                       call: ToolCall, order: ShoppingCards.Order) async throws -> Date {
        let request = HistoryRequest(storedSessionId: sid, profile: profile, limit: 120, inlineImages: false)
        let (path, query) = request.core()
        let data = try await client.rest("GET", path, query: query + [URLQueryItem(name: "tool_preview_chars", value: "24000")], body: nil)
        let page = try HistoryAPI.decodePage(data, request: request)
        guard page.profile == profile, page.sessionId == sid, page.isLatestTail, (page.pagination?.offset ?? 0) == 0,
              page.rows.allSatisfy({ row in
                  (row["profile"] == nil || row["profile"]?.string == profile) &&
                  (row["profile_name"] == nil || row["profile_name"]?.string == profile) &&
                  (row["session_id"] == nil || row["session_id"]?.string == sid)
              }), let expires = deadline(in: page.rows, call: call, order: order, now: Date())
        else { throw ShoppingCart.Failure.changedOrder }
        return expires
    }

    static func deadline(in rows: [JSONValue], call: ToolCall, order: ShoppingCards.Order, now: Date) -> Date? {
        guard ShoppingCart.exact(call, order: order), !call.id.isEmpty,
              let text = call.argsText, var quote = ChatJSON.parse(string: text)?.object else { return nil }
        quote.removeValue(forKey: "hermes_tool_labels")
        var invoked = false
        var result: JSONValue?
        for row in rows {
            if row["role"]?.string == "assistant" {
                for entry in row["tool_calls"]?.array ?? [] {
                    let fn = entry["function"] ?? entry
                    let name = fn["name"]?.string ?? ""
                    let args = Hydration.firstNonEmptyObject([fn["arguments"], entry["args"], entry["input"]])
                    let inner = ToolNow.unwrap(name, args: args)
                    let tool = inner?.name ?? name
                    if result != nil, tool == ShoppingCards.orderTool { return nil }
                    guard entry["id"]?.string == call.id else { continue }
                    guard !invoked, result == nil, complete(row), tool == ShoppingCards.orderTool,
                          (inner?.args ?? args) == quote else { return nil }
                    invoked = true
                }
            } else if row["role"]?.string == "tool" {
                let name = (row["tool_name"] ?? row["name"])?.string
                if result != nil, name == ShoppingCards.orderTool { return nil }
                guard row["tool_call_id"]?.string == call.id else { continue }
                guard result == nil, complete(row), name == ShoppingCards.orderTool,
                      invoked || row["args"] != nil else { return nil }
                if let args = row["args"], Hydration.parseMaybeJSONObject(args) != quote { return nil }
                result = row
            } else if result != nil, row["role"]?.string == "user" {
                // A later decision, edit or new request may not have reached the visible transcript yet.
                return nil
            }
        }
        guard let result, let timestamp = result["timestamp"]?.double, timestamp.isFinite, timestamp > 0 else { return nil }
        let created = Date(timeIntervalSince1970: timestamp > 1e12 ? timestamp / 1000 : timestamp)
        guard created.timeIntervalSince(now) <= 300 else { return nil }
        var expires = created.addingTimeInterval(ShoppingCards.lapse)
        let data = Hydration.parseMaybeJSONObject(result["content"] ?? result["result"] ?? result["text"])
        for field in ["result", "text"] {
            if let other = result[field], !other.isNull, other.string != "", Hydration.parseMaybeJSONObject(other) != data { return nil }
        }
        guard (data["order"] == "waiting" && data["id"]?.string == order.id) ||
                (data["order"] == nil && (data["ok"] == true || data["success"] == true)),
              data["id"] == nil || data["id"]?.string == order.id,
              data["ok"] == nil || data["ok"] == true, data["success"] == nil || data["success"] == true else { return nil }
        for key in ["store", "currency", "total", "items", "charges", "ship_to", "shipTo", "pay_with", "payWith", "approve_url", "approveUrl"] {
            if let value = data[key], value != quote[key] { return nil }
        }
        for source in [quote, data] {
            if let status = source["status"], !["ok", "success", "open", "ready", "pending_approval"].contains(status.string?.lowercased() ?? "") { return nil }
            for flag in ["is_error", "error", "truncated", "content_truncated", "closed", "completed", "expired", "cancelled",
                         "canceled", "paid", "charged", "placed", "approved", "submitted", "failed", "declined", "replaced",
                         "unknown", "refunded", "unconfirmed", "settled", "processing", "confirmed", "succeeded"] {
                if let value = source[flag], !value.isNull, value != false { return nil }
            }
            for key in ["expires_at", "deadline_at"] {
                guard let value = source[key], !value.isNull else { continue }
                if let n = value.double, n.isFinite {
                    expires = min(expires, Date(timeIntervalSince1970: n > 1e12 ? n / 1000 : n))
                } else if let raw = value.string, let date = ISO8601DateFormatter().date(from: raw) {
                    expires = min(expires, date)
                } else { return nil }
            }
        }
        return expires > now ? expires : nil
    }

    private static func complete(_ row: JSONValue) -> Bool {
        guard row["display_kind"] != "hidden", row["active"] != false, row["active"] != 0,
              row["display_payload_ref"] == nil || row["display_payload_ref"]?.isNull == true else { return false }
        return !["archived", "compacted", "truncated", "content_truncated", "is_error", "error"].contains {
            guard let flag = row[$0] else { return false }
            return !flag.isNull && flag != false && flag != 0
        }
    }
}
