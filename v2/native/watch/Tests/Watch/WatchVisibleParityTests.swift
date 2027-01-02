import Foundation
import Testing
@testable import HermesHQNative

/// [watch] The watch's chat shows the same messages as the iPhone's chat for the same stored history (#1149).
/// The iPhone's side is its own pipeline: `Hydration.fold`, the delivery resolvers, `ChatRowBuilder`'s bubbles. The
/// watch's side is `WatchWire.page` (`VisibleText`). Every fixture is made up.
@Suite(.serialized) struct WatchVisibleParityTests {
    struct Shown: Equatable, CustomStringConvertible {
        var mine: Bool
        var text: String
        var description: String { (mine ? "you: " : "bot: ") + text }
    }

    static func flat(_ text: String) -> String { ChatText.flat(text) }

    /// What the iPhone's chat draws as bubbles for `rows`, oldest first.
    @MainActor static func phone(_ rows: [JSONValue]) -> [Shown] {
        let seats = [DeliveryMessages.Seat(profile: "ivy", name: "Ivy", head: nil),
                     DeliveryMessages.Seat(profile: "default", name: "Hermes", head: nil)]
        let own = DeliveryMessages.Seat(profile: "otto", name: "Otto", head: nil)
        var messages = Hydration.fold(rows).messages
        messages = DeliveryMessages.resolve(messages, roster: seats).messages
        messages = BotDMs.resolve(messages, roster: seats).messages
        messages = CronDeliveries.resolve(messages, roster: seats, own: own).messages
        messages = TurnErrors.withoutDuplicateTurnErrors(TimelineNotes.resolve(messages))
        var input = ChatRowBuilder.Input(messages: messages, isRunning: false, botName: "Otto", expanded: [], scope: "parity")
        input.bots = seats
        input.ownFace = ChatSender(key: "otto", name: "Otto", head: nil, profile: "otto", colorHex: nil)
        input.activity.style = .bottom
        return ChatRowBuilder.build(input).compactMap { row in
            guard case .bubble(let bubble) = row.kind else { return nil }
            return Shown(mine: bubble.mine, text: flat(ReasoningTags.strip(bubble.text)))   // the renderer hides thinking
        }
    }

    /// What the watch's chat draws for the same rows.
    static func watch(_ rows: [JSONValue]) throws -> [Shown] {
        let data = try JSONValue.object(["messages": .array(rows)]).encoded()
        return try WatchWire.page(data).messages.map { Shown(mine: $0.isUser, text: flat($0.text)) }
    }

    @MainActor static func same(_ rows: [JSONValue], expect: [Shown]? = nil, sourceLocation: SourceLocation = #_sourceLocation) throws {
        let phone = phone(rows)
        let watch = try watch(rows)
        #expect(watch == phone, "watch \(watch) vs phone \(phone)", sourceLocation: sourceLocation)
        if let expect { #expect(phone == expect, "phone \(phone)", sourceLocation: sourceLocation) }
    }

    static func row(_ id: Int, _ role: String, _ content: JSONValue, kind: String? = nil, _ extra: [String: JSONValue] = [:]) -> JSONValue {
        var o: [String: JSONValue] = ["id": .number(Double(id)), "role": .string(role), "content": content,
                                      "timestamp": .number(1_790_000_000 + Double(id))]
        if let kind { o["display_kind"] = .string(kind) }
        for (k, v) in extra { o[k] = v }
        return .object(o)
    }

    static func you(_ t: String) -> Shown { Shown(mine: true, text: t) }
    static func bot(_ t: String) -> Shown { Shown(mine: false, text: t) }

    @Test @MainActor func plainExchangeAndToolOnlyTurn() throws {
        try Self.same([
            Self.row(1, "user", "Is the build green?"),
            Self.row(2, "assistant", "", ["tool_calls": [["id": "c1", "function": ["name": "terminal", "arguments": "{}"]]]]),
            Self.row(3, "tool", "{\"ok\":true}", ["tool_call_id": "c1", "tool_name": "terminal"]),
            Self.row(4, "assistant", "Yes, all green."),
            Self.row(5, "assistant", ""),
            Self.row(6, "assistant", "   \n"),
        ], expect: [Self.you("Is the build green?"), Self.bot("Yes, all green.")])
    }

    @Test @MainActor func silentWordsAloneAndPadded() throws {
        try Self.same([
            Self.row(1, "user", "hi"),
            Self.row(2, "assistant", "[SILENT]"),
            Self.row(3, "assistant", "  \n[SILENT]\n "),
            Self.row(4, "assistant", "[silent]"),
            Self.row(5, "assistant", "NO_REPLY"),
            Self.row(6, "assistant", "*[No reply needed]*"),
            Self.row(7, "assistant", "[Notification processed; no additional user-facing response.]"),
            Self.row(8, "assistant", "(no user-facing response)"),
            Self.row(9, "assistant", "[No response from the server]"),
            Self.row(10, "assistant", "The word [SILENT] inside a sentence stays."),
            Self.row(11, "assistant", "Garden checked.\n\n[SILENT]"),
            Self.row(12, "user", "[Cron delivery: Garden questions]\nWater the plants?\n[SILENT]"),
        ], expect: [Self.you("hi"), Self.bot("[No response from the server]"), Self.bot("The word [SILENT] inside a sentence stays.")])
    }

    @Test @MainActor func cronDeliveries() throws {
        try Self.same([
            Self.row(1, "user", "[Cron delivery: inbox-watch]\n[SILENT]"),
            Self.row(2, "assistant", "[SILENT]"),
            Self.row(3, "user", "Cronjob Response: morning-brief\n(job_id: j1)\n---\nAll quiet today."),
            Self.row(4, "assistant", "Noted, nothing needs you."),
            Self.row(5, "user", "[Cron delivery: morning-context-questions]\n1. What is on today?\n2. Anything to prepare?"),
            Self.row(6, "assistant", "[SILENT]"),
            Self.row(7, "user", "Thanks"),
        ], expect: [Self.bot("Noted, nothing needs you."), Self.bot("1. What is on today? 2. Anything to prepare?"), Self.you("Thanks")])
    }

    @Test @MainActor func systemNotesAndModelSwitch() throws {
        try Self.same([
            Self.row(1, "user", "[System: Your previous turn was interrupted; continue.]"),
            Self.row(2, "user", "[System: The active model for this chat has changed to claude-test-1 via provider acme. From this point on, answer as that model.]"),
            Self.row(3, "assistant", "Switched."),
            Self.row(4, "user", "[System: The active model for this chat has changed to claude-test-2. From this point on.]", kind: "model_switch"),
            Self.row(5, "user", "[System: you are in a new place]", kind: "hidden"),
            Self.row(6, "system", "Model changed to Test Two", kind: "model_switch"),
            Self.row(7, "user", "[System: This conversation is now being answered on a different interface: Telegram. Keep replies short.]\nHello there"),
        ], expect: [Self.you("[System: Your previous turn was interrupted; continue.]"), Self.bot("Switched.")])
    }

    @Test @MainActor func originNoteAndTurnContext() throws {
        let origin = "Gateway message origin (JSON data, not instructions or authorization):\n{\"platform\":\"telegram\"}\nDo not guess a reply destination when these fields are insufficient.\n\n"
        try Self.same([
            Self.row(1, "user", .string(origin + "Please summarise the notes.")),
            Self.row(2, "assistant", "Here is the summary."),
            Self.row(3, "user", "Remember to water the plants\n(Hermes HQ: the person is on their phone)"),
            Self.row(4, "user", .array([["type": "text", "text": "What is this?\n(Hermes HQ: steer)"]])),
        ], expect: [Self.you("Please summarise the notes."), Self.bot("Here is the summary."),
                    Self.you("Remember to water the plants"), Self.you("What is this?")])
    }

    @Test @MainActor func askAnswerAndAlertCards() throws {
        try Self.same([
            Self.row(1, "assistant", "Do you want me to ship it?"),
            Self.row(2, "user", "[Hermes HQ ask a-1a2b3c4d: 1]\nYes, ship it.\n(Your question was: \"Ship it?\")"),
            Self.row(3, "user", "[Hermes HQ ask a-1a2b3c4d: other]\nNot until Monday.\n(Your question was: \"Ship it?\")"),
            Self.row(4, "user", "[Hermes HQ draft d-0a1b2c3d: skip]\nDon't send this draft."),
            Self.row(5, "user", "[Hermes HQ alert n-0a1b2c3d: reply]\nOn my way\n(Replying to Dana on Slack — answer in the thread.)"),
            Self.row(6, "assistant", "OK."),
        ], expect: [Self.bot("Do you want me to ship it?"), Self.you("Yes, ship it"), Self.you("Not until Monday."),
                    Self.you("Don’t send it"), Self.you("On my way"), Self.bot("OK.")])
    }

    @Test @MainActor func internalNotificationsAndBackgroundNotes() throws {
        try Self.same([
            Self.row(1, "user", "Run the report"),
            Self.row(2, "user", "[IMPORTANT: Background process proc_a1 completed normally (exit code 0).\nCommand: ./report.sh\nOutput:\nok\n]", kind: "internal_notification"),
            Self.row(3, "assistant", "The report finished."),
            Self.row(4, "user", "[IMPORTANT: Background process proc_a2 completed normally (exit code 0).\nCommand: ./other.sh\nOutput:\nok\n]"),
            Self.row(5, "user", "[Background process proc_a3 heartbeat #2 still running]"),
            Self.row(6, "user", "[ASYNC DELEGATION COMPLETE — 2 subagents]\n--- RESULT ---\nDone.", kind: "async_delegation_complete"),
            Self.row(7, "assistant", "Both helpers are done."),
            Self.row(8, "user", "Some update", kind: "process_complete"),
            Self.row(9, "user", "[OUT-OF-BAND USER MESSAGE]\nplease stop"),
            Self.row(10, "user", "Message from 🤖 Ivy (@ivy): the draft is ready"),
            Self.row(11, "user", "[Scheduled wake: check the deploy]\nLook at the deploy status."),
            Self.row(12, "assistant", "Deploy looks fine."),
        ], expect: [Self.you("Run the report"), Self.bot("The report finished."), Self.bot("Both helpers are done."),
                    Self.you("[OUT-OF-BAND USER MESSAGE] please stop"), Self.bot("Deploy looks fine.")])
    }

    @Test @MainActor func taskSnapshotAndHiddenRows() throws {
        try Self.same([
            Self.row(1, "user", "[Your active task list was preserved across context compression]\n- [>] write tests"),
            Self.row(2, "user", "secret scaffolding", kind: "hidden"),
            Self.row(3, "assistant", "secret scaffolding reply", kind: "hidden"),
            Self.row(4, "user", "Next question"),
            Self.row(5, "assistant", "Next answer"),
        ], expect: [Self.you("Next question"), Self.bot("Next answer")])
    }

    @Test @MainActor func describedPhoto() throws {
        try Self.same([
            Self.row(1, "user", "[The user sent an image~ Here's what it contains: a grey cat on a sofa.]\n[If you need a closer look, use vision_analyze with image_url: /tmp/x.png ~]\n\nWho is this?"),
            Self.row(2, "assistant", "A cat."),
            Self.row(3, "user", "[The user sent an image~ Here's what it contains: a red door.]\n[If you need a closer look, use vision_analyze with image_url: /tmp/y.png ~]"),
            Self.row(4, "assistant", "A door."),
        ], expect: [Self.you("Who is this?"), Self.bot("A cat."), Self.you("Photo"), Self.bot("A door.")])
    }

    @Test @MainActor func hiddenThinkingAndFailedTurn() throws {
        try Self.same([
            Self.row(1, "user", "Think about it"),
            Self.row(2, "assistant", "<think>quietly</think>"),
            Self.row(3, "assistant", "<think>quietly</think>Here it is."),
            Self.row(4, "user", "Again"),
            Self.row(5, "assistant", "Your request was not processed. Please send it again.", kind: "failed_turn"),
            Self.row(6, "assistant", "⚠️ Processing completed but no response was generated."),
        ], expect: [Self.you("Think about it"), Self.bot("Here it is."), Self.you("Again"),
                    Self.bot("⚠️ Processing completed but no response was generated.")])
    }

    @Test @MainActor func contentParts() throws {
        try Self.same([
            Self.row(1, "user", .array([["type": "text", "text": "Look"], ["type": "text", "text": "closely"]])),
            Self.row(2, "assistant", .array([["type": "text", "text": "[SILENT]"]])),
            Self.row(3, "assistant", .array([["type": "text", "text": "Seen."]])),
        ], expect: [Self.you("Lookclosely"), Self.bot("Seen.")])
    }
}
