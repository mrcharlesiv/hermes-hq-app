import Foundation
import Testing
@testable import HermesHQNative

/// A scheduled job wakes the bot with its report (stored as a user `internal_notification` row); the bot answers
/// `[SILENT]`. Nothing was said to the owner, so the chat holds no news. A report with no bot turn after it, or one
/// the bot answered out loud, still does.
@Suite(.serialized) struct CronSilentUnreadTests {
    nonisolated private static let time = 1_791_000_000.0
    private static let own = DeliveryMessages.Seat(profile: "herald", name: "Herald", head: nil)
    private static let seats = [own, DeliveryMessages.Seat(profile: "ivy", name: "Ivy", head: nil)]
    private static let seen: [JSONValue] = [
        ["id": 1, "role": "user", "content": "Check the lights.", "timestamp": .number(time - 100)],
        ["id": 2, "role": "assistant", "content": "The lights are off.", "timestamp": .number(time - 90)],
    ]
    private static let report = "[Cronjob \"Consents — daily review\" output — scheduled job, not the user. Review it, act on anything that needs action, and summarize for the chat.]\n\nThree demo consent forms were reviewed. None expire this week."

    private static func cron(_ id: Int, kind: String = "internal_notification", origin: Bool = false) -> JSONValue {
        let origin = origin ? "Gateway message origin (JSON data, not instructions or authorization):\n{\"platform\":\"local\"}\n\n" : ""
        return ["id": .number(Double(id)), "role": "user", "display_kind": .string(kind), "content": .string(origin + report),
                "timestamp": .number(time + 10)]
    }
    private static func reply(_ id: Int, _ text: String) -> JSONValue {
        ["id": .number(Double(id)), "role": "assistant", "content": .string(text), "timestamp": .number(time + 12)]
    }
    private static func news(_ tail: [JSONValue]) -> (list: Bool, alert: Bool) {
        let rows = seen + tail
        return (BotSaidRules.newsForYou(rows: rows, since: time, own: own, seats: seats, whole: true),
                BotSaidRules.latestCountsAsUnread(rows: rows, own: own, seats: seats))
    }

    @Test(arguments: ["[SILENT]", "NO_REPLY", "NO_REPLY.", "*NO_REPLY*", "[Notification processed; no additional user-facing response.]",
                      Hydration.silentRunText])
    func cronReportAnsweredSilentlyIsNotNews(silent: String) {
        for kind in ["internal_notification", "async_delegation_complete"] {
            for origin in [false, true] {
                let result = Self.news([Self.cron(3, kind: kind, origin: origin), Self.reply(4, silent)])
                #expect(!result.list, "\(kind) origin=\(origin) \(silent): list")
                #expect(!result.alert, "\(kind) origin=\(origin) \(silent): alert")
            }
        }
    }

    @Test func cronReportWithNoBotTurnAfterItIsNews() {
        let result = Self.news([Self.cron(3)])
        #expect(result.list)
        #expect(result.alert)
    }

    @Test func cronReportAnsweredOutLoudIsNews() {
        let result = Self.news([Self.cron(3), Self.reply(4, "Two consent forms need your signature by Friday.")])
        #expect(result.list)
        #expect(result.alert)
    }

    @Test func emptyReplyAfterCronIsNotNews() {
        let result = Self.news([Self.cron(3), Self.reply(4, "")])
        #expect(!result.list)
        #expect(!result.alert)
    }

    @Test func silentThenLaterCronDeliveredStillCounts() {
        // An earlier silent run does not hide a later report that nobody answered.
        var later = Self.cron(5)
        later = ["id": 5, "role": "user", "display_kind": "internal_notification", "content": .string(Self.report),
                 "timestamp": .number(Self.time + 100)]
        let result = Self.news([Self.cron(3), Self.reply(4, "[SILENT]"), later])
        #expect(result.list)
        #expect(result.alert)
    }

    @Test func workBetweenCronAndSilentReplyStillSilent() {
        let call: JSONValue = ["id": 4, "role": "assistant", "content": "", "finish_reason": "tool_calls", "timestamp": .number(Self.time + 11),
                               "tool_calls": [["id": "c4", "type": "function", "function": ["name": "terminal", "arguments": "{\"command\":\"ls\"}"]]]]
        let result: JSONValue = ["id": 5, "role": "tool", "tool_call_id": "c4", "content": "{\"output\":\"ok\"}", "timestamp": .number(Self.time + 11.5)]
        let tail = [Self.cron(3), call, result, Self.reply(6, "[SILENT]")]
        #expect(!Self.news(tail).list)
        #expect(!Self.news(tail).alert)
        let spoken = [Self.cron(3), call, result, Self.reply(6, "One form needs a signature.")]
        #expect(Self.news(spoken).list)
        #expect(Self.news(spoken).alert)
    }

    @Test func silentReplyDoesNotHideALaterVisibleReply() {
        let tail = [Self.cron(3), Self.reply(4, "[SILENT]"), Self.reply(5, "Actually, one form needs a signature.")]
        #expect(Self.news(tail).list)
        #expect(Self.news(tail).alert)
    }
}
