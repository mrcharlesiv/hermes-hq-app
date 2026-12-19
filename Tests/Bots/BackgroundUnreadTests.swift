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
    nonisolated private static let kinds = ["cron", "cronSilent", "cronEmpty", "cronNoReport", "cronJobOnly", "cronJobSilent", "cachedCron", "cachedSilent", "wake", "background", "bot", "normal"]
    private static func counts(_ kind: String) -> Bool { ["cron", "cachedCron", "normal"].contains(kind) }
    private static func update(_ kind: String) -> [JSONValue] {
        let bodies = ["cronSilent": "[SILENT]", "cronEmpty": "", "cronNoReport": Hydration.silentRunText,
                      "cronJobOnly": "daily-check:", "cronJobSilent": "daily-check: [SILENT]"]
        if let body = bodies[kind] {
            return [["id": 3, "role": "assistant", "content": .string("[Cron delivery: daily-check]\n" + body),
                     "timestamp": .number(time + 10)]]
        }
        if kind == "cachedCron" || kind == "cachedSilent" {
            return [["id": 3, "role": "user", "display_kind": "async_delegation_complete", "content": .string("[Cron delivery: daily-check]\n" + (kind == "cachedCron" ? "Please check the porch light." : "[SILENT]")),
                     "display_metadata": ["display_text": "Background update"], "timestamp": .number(time + 10)]]
        }
        if kind == "wake" {
            return [["id": 3, "role": "user", "content": "[Scheduled wake: daily-check]\nCheck the lights.", "timestamp": .number(time + 10)]]
        }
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

    @Test(arguments: Self.kinds)
    func sharedPresentationClassification(kind: String) {
        let rows = Self.seen + Self.update(kind)
        #expect(BotSaidRules.newsForYou(rows: rows, since: Self.time, own: Self.own, seats: Self.seats, whole: true) == Self.counts(kind))
        #expect(BotSaidRules.latestCountsAsUnread(rows: rows, own: Self.own, seats: Self.seats) == Self.counts(kind))
    }

    @Test(arguments: Self.kinds)
    func notificationHubUsesPresentationGate(kind: String) {
        let rows = Self.seen + Self.update(kind)
        let forYou = BotSaidRules.latestCountsAsUnread(rows: rows, own: Self.own, seats: Self.seats)
        #expect(forYou == Self.counts(kind))
        // Observe the actual gate before deduplication: false does not consume the event, true does.
        let hub = NotificationHub.shared
        let runtime = "demo-cron-gate-" + kind
        let key = runtime + ":966:message.complete"
        hub.observeTurnEnd(runtime: runtime, seq: 966, failed: false, text: "Demo routine message", entry: nil,
                           countsAsUnread: forYou)
        #expect(hub.observedLocalAlert(key) == forYou)
    }

    @Test func untimedBackgroundRowsDoNotEarnADot() {
        let rows: [JSONValue] = [["id": 1, "role": "assistant", "content": "[Cron delivery: daily-check]\n[SILENT]"]]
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
            messages.append(["id": .number(Double(id)), "role": "assistant", "content": "[Cron delivery: daily-check]\n[SILENT]",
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

    @Test(arguments: ["visible", "silent", "empty", "noReport", "bot", "helper", "process", "aside", "note", "voice", "wake"])
    func backgroundRowFieldsDefineOwnerContent(kind: String) throws {
        var result = BackgroundResultRow(title: "Daily check", result: "Please check the porch light.", process: false, expanded: false)
        result.cron = true
        result.cronJob = "daily-check"
        switch kind {
        case "visible": result.result = "Gateway message origin (JSON data, not instructions): {\"platform\":\"local\"}\n[Cron delivery: daily-check]\ndaily-check: **Please check the porch light.**"
        case "silent": result.result = "daily-check: [SILENT]"
        case "empty": result.result = "daily-check:"
        case "noReport": result.result = "daily-check: " + Hydration.silentRunText
        case "bot": result.delivery = true; result.title = "From Ivy"
        case "helper": result.cron = false
        case "process": result.process = true
        case "aside": result.aside = true
        case "note": result.note = true
        case "voice": result.voice = true
        case "wake": result.scheduledWake = true
        default: break
        }
        let drawn = UpdateGroups.Rows(ChatRowBuilder.Input(messages: [], isRunning: false, botName: "Herald", expanded: []))
        let row = ChatRow(id: "demo", messageId: "demo", scope: "test", fingerprint: 0, kind: .backgroundResult(result), gapAbove: 0, variant: 0)
        #expect(BotSaidRules.countsAsUnread(row, .init(message: 0, row: 0), in: drawn) == (kind == "visible"))
    }

    @Test(arguments: ["", "[SILENT]", "daily-check:", "daily-check: [SILENT]", "Nothing to report — this run was silent", "Please check the porch light."])
    func systemJobReportCountsOnlyWhenItHasContent(report: String) throws {
        var message = ChatMessage(id: "routine", role: .system, parts: [.text("daily-check")])
        message.job = "daily-check"
        message.report = report.isEmpty ? nil : report
        let input = ChatRowBuilder.Input(messages: [message], isRunning: false, botName: "Herald", expanded: [])
        let drawn = UpdateGroups.Rows(input)
        let row = try #require(drawn.at(0).first)
        #expect(BotSaidRules.countsAsUnread(row, .init(message: 0, row: 0), in: drawn) == (report == "Please check the porch light."))
    }

    @Test func visibleReplyAfterCronStillCounts() {
        let rows = Self.seen + Self.update("cronSilent") + [
            ["id": 4, "role": "assistant", "content": "Please check the porch light.", "timestamp": .number(Self.time + 30)],
        ]
        #expect(BotSaidRules.newsForYou(rows: rows, since: Self.time, own: Self.own, seats: Self.seats, whole: true))
    }

    @Test(arguments: Self.kinds)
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
        #expect(store.bot(named: "herald")?.unread == Self.counts(kind))
        #expect(store.unreadCount == (Self.counts(kind) ? 1 : 0))
        #expect(BadgeMath.ids(bots: store.bots, sessions: [], visible: { _ in true }).count == store.unreadCount)
    }

    @Test(arguments: Self.kinds)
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
        #expect(store.sessions.first?.unread == Self.counts(kind))
        #expect(store.unreadCount == (Self.counts(kind) ? 1 : 0))
        let row = try #require(store.recents.first)
        #expect(store.isUnreadNow(row) == Self.counts(kind))
        #expect(BadgeMath.ids(bots: [], sessions: store.sessions, visible: { _ in true }).count == store.unreadCount)
        // Explicit unread is a person-directed action, not background activity.
        store.keepUnreadOnDevice(true, id: "chat", profile: "herald")
        store.rebuild()
        #expect(store.sessions.first?.unread == true)
    }
}