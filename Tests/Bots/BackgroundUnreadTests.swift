import Foundation
import Testing
@testable import HermesHQNative

@Suite(.serialized) struct BackgroundUnreadTests {
    nonisolated private static let time = 1_791_000_000.0
    private static let own = DeliveryMessages.Seat(profile: "herald", name: "Herald", head: nil)
    private static let seats = [own, DeliveryMessages.Seat(profile: "ivy", name: "Ivy", head: nil)]
    private static let seen: [JSONValue] = [
        ["id": 1, "role": "user", "content": "Check the lights.", "timestamp": .number(time - 100)],
        ["id": 2, "role": "assistant", "content": "The lights are off.", "timestamp": .number(time - 90)],
    ]
    private static func update(_ kind: String) -> [JSONValue] {
        switch kind {
        case "cron": return [["id": 3, "role": "assistant", "content": "[Cron delivery: daily-check]\nCheck complete.",
                               "timestamp": .number(time + 10)]]
        case "background": return [["id": 3, "role": "user", "content": "Background update", "display_kind": "async_delegation_complete",
                                     "display_metadata": ["display_text": "Background update"], "timestamp": .number(time + 10)]]
        case "bot": return [
            ["id": 3, "role": "user", "display_kind": "internal_notification", "content": "Message from 🤖 Ivy (@ivy): Check status.",
             "timestamp": .number(time + 10)],
            ["id": 4, "role": "assistant", "content": "All clear, Ivy.", "timestamp": .number(time + 20)],
        ]
        default: return [["id": 3, "role": "assistant", "content": "A normal message for you.", "timestamp": .number(time + 10)]]
        }
    }

    @Test(arguments: ["cron", "background", "bot", "normal"])
    func sharedPresentationClassification(kind: String) {
        let rows = Self.seen + Self.update(kind)
        #expect(BotSaidRules.newsForYou(rows: rows, since: Self.time, own: Self.own, seats: Self.seats, whole: true) == (kind == "normal"))
        #expect(BotSaidRules.latestCountsAsUnread(rows: rows, own: Self.own, seats: Self.seats) == (kind == "normal"))
        if kind != "normal" {
            let hub = NotificationHub.shared
            let before = hub.badgeCount
            hub.observeTurnEnd(runtime: "demo-unread", seq: 1, failed: false, text: "Background update", entry: nil,
                               countsAsUnread: false)
            #expect(hub.badgeCount == before)
        }
    }

    @Test func untimedBackgroundRowsDoNotEarnADot() {
        let rows: [JSONValue] = [["id": 1, "role": "assistant", "content": "[Cron delivery: daily-check]\nCheck complete."]]
        #expect(!BotSaidRules.newsForYou(rows: rows, since: Self.time, own: Self.own, seats: Self.seats, whole: true))
    }

    @Test(arguments: [false, true])
    func sessionContentPagesPastBackgroundNoise(visibleReply: Bool) async throws {
        let client = BotsFakeGatewayClient()
        var messages = Self.seen
        if visibleReply {
            messages.append(["id": 3, "role": "assistant", "content": "Please check the porch light.", "timestamp": .number(Self.time + 1)])
        }
        for id in 4...210 {
            messages.append(["id": .number(Double(id)), "role": "assistant", "content": "[Cron delivery: daily-check]\nCheck complete.",
                             "timestamp": .number(Self.time + Double(id))])
        }
        let newestFirst = Array(messages.reversed())
        client.onREST { _, path, query, _ in
            if path.hasSuffix("/messages") {
                let offset = Int(query.first { $0.name == "offset" }?.value ?? "0") ?? 0
                let limit = Int(query.first { $0.name == "limit" }?.value ?? "200") ?? 200
                return try JSONValue.object(["messages": .array(Array(newestFirst.dropFirst(offset).prefix(limit)))]).encoded()
            }
            let row: JSONValue = ["id": "chat", "profile": "herald", "title": "Demo chat", "source": "desktop",
                                  "last_active": .number(Self.time + 210), "last_read_at": .number(Self.time), "unread": true,
                                  "message_count": .number(Double(newestFirst.count))]
            return try JSONValue.object(["recents": ["sessions": [row]], "cron": ["sessions": []], "messaging": ["sessions": []]]).encoded()
        }
        var timing = SessionStoreTiming.fast
        timing.readsLatest = true
        let store = SessionStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: timing)
        defer { store.stop(); RosterDiskWriter.shared.flush() }
        #expect(await BotsTest.waitUntil { !store.unreadContent.isEmpty })
        #expect(store.sessions.first?.unread == visibleReply)
        #expect(store.unreadCount == (visibleReply ? 1 : 0))
        #expect(client.restCalls.contains { $0.query.contains(URLQueryItem(name: "offset", value: "200")) })
    }

    @Test func visibleReplyAfterCronStillCounts() {
        let rows = Self.seen + Self.update("cron") + [
            ["id": 4, "role": "assistant", "content": "Please check the porch light.", "timestamp": .number(Self.time + 30)],
        ]
        #expect(BotSaidRules.newsForYou(rows: rows, since: Self.time, own: Self.own, seats: Self.seats, whole: true))
    }

    @Test(arguments: ["cron", "background", "bot", "normal"])
    func botDotCounterAndIconBadge(kind: String) async throws {
        let client = BotsFakeGatewayClient()
        let chat = BotsTestBox(BotsTest.session("reg", resolved: "tip", preview: "The lights are off.", lastActive: Self.time - 90, count: 2))
        let tail = BotsTestBox(Self.seen)
        client.on("profiles.list") { _ in BotsTest.profilesResult([BotsTest.row("herald", canonical: chat.value)]) }
        client.onREST { _, _, _, _ in try JSONValue.object(["messages": .array(tail.value)]).encoded() }
        var timing = BotStoreTiming.fast
        timing.readsBotSaid = true
        let store = BotStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: timing)
        defer { store.stop(); RosterDiskWriter.shared.flush() }
        #expect(await BotsTest.waitUntil { store.bot(named: "herald")?.preview?.contains("lights are off") == true })
        tail.value += Self.update(kind)
        chat.value = BotsTest.session("reg", resolved: "tip", preview: "Updated", lastActive: Self.time + 20, count: tail.value.count)
        await store.refresh()
        #expect(await BotsTest.waitUntil { store.device.unread.held("herald") == nil && client.restCalls.count >= 2 })
        try await Task.sleep(for: .milliseconds(150))
        #expect(store.bot(named: "herald")?.unread == (kind == "normal"))
        #expect(store.unreadCount == (kind == "normal" ? 1 : 0))
        #expect(BadgeMath.ids(bots: store.bots, sessions: [], visible: { _ in true }).count == store.unreadCount)
    }

    @Test(arguments: ["cron", "background", "bot", "normal"])
    func sessionDotCounterAndIconBadge(kind: String) async throws {
        let client = BotsFakeGatewayClient()
        let messages = Self.seen + Self.update(kind)
        client.onREST { _, path, _, _ in
            if path.hasSuffix("/messages") { return try JSONValue.object(["messages": .array(messages)]).encoded() }
            let row: JSONValue = ["id": "chat", "profile": "herald", "title": "Demo chat", "source": "desktop",
                                  "last_active": .number(Self.time + 20), "last_read_at": .number(Self.time),
                                  "unread": true, "message_count": .number(Double(messages.count))]
            return try JSONValue.object(["recents": ["sessions": [row]], "cron": ["sessions": []], "messaging": ["sessions": []]]).encoded()
        }
        var timing = SessionStoreTiming.fast
        timing.readsLatest = true
        let store = SessionStore(client: client, account: .botsTestAccount, cacheDirectory: BotsTest.tempDirectory(), timing: timing)
        defer { store.stop(); RosterDiskWriter.shared.flush() }
        #expect(await BotsTest.waitUntil { !store.unreadContent.isEmpty })
        #expect(store.sessions.first?.unread == (kind == "normal"))
        #expect(store.unreadCount == (kind == "normal" ? 1 : 0))
        let row = try #require(store.recents.first)
        #expect(store.isUnreadNow(row) == (kind == "normal"))
        #expect(BadgeMath.ids(bots: [], sessions: store.sessions, visible: { _ in true }).count == store.unreadCount)
        // Explicit unread is a person-directed action, not background activity.
        store.keepUnreadOnDevice(true, id: "chat", profile: "herald")
        store.rebuild()
        #expect(store.sessions.first?.unread == true)
    }
}
