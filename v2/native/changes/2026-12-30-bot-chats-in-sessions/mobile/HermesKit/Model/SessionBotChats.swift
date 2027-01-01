// [session-bot-chats] "Bot chats in Sessions": each bot's main chat listed on the Sessions page too, mixed in with the
// other chats or in a section of its own. The rows are drawn from the bots list (the same dot, preview and time as
// there), so they are never in `SessionStore.sessions`: the tab's badge and Mark All as Read do not count them twice.
// Hermes gateways only; an OpenClaw list already has its Main chat.

import Foundation

nonisolated enum SessionBotChats: String, Codable, CaseIterable, Hashable, Sendable {
    case off, mixed, section

    /// The setting's own name, on every device.
    static let setting = "Bot chats in Sessions"

    var title: String {
        switch self {
        case .off: "Off"
        case .mixed: "Mixed in"
        case .section: "Own section"
        }
    }
}

nonisolated enum SessionBotChatRows {
    static let sectionId = "bot-chats"
    static let sectionTitle = "Bot chats"
    /// The roster changed while the page lists it (`AppModel.botsChanged`).
    static let rosterChanged = Notification.Name("SessionBotChatRows.rosterChanged")

    /// A bot's main chat as a Sessions row. A bot with no messages yet has a row too: no time, so it sorts last.
    static func row(_ bot: Bot) -> SessionSummary {
        let waits = bot.needsInput != nil
        var row = SessionSummary(id: bot.canonicalSessionId ?? "bot-chat", profile: bot.id, title: "\(bot.name) · Bot chat",
                                 preview: bot.preview, lastActive: bot.lastActive, source: nil, unread: bot.unread,
                                 isRunning: bot.isWorking)
        row.status = waits ? .needsInput : bot.isWorking ? .working : bot.unread ? .unread : .idle
        row.step = bot.isWorking ? bot.step : nil
        row.botChatName = bot.name
        return row
    }

    static func rows(_ bots: [Bot], mode: SessionBotChats) -> [SessionSummary] { mode == .off ? [] : bots.map(row) }

    /// The section's rows, newest first: its heading says they are bot chats, so a row says the bot's name alone.
    static func sectionRows(_ rows: [SessionSummary]) -> [SessionSummary] {
        SessionListPipeline.sort(rows, by: .updated).map { row in
            var row = row
            row.title = row.botChatName ?? row.title
            return row
        }
    }

    /// Where the section goes: under what waits or works, New for You and Pinned; above the days.
    static func place(_ groups: [SessionGroup]) -> Int {
        groups.prefix { SessionListPipeline.isTriage($0.id) || $0.id == SessionListPipeline.newId || $0.id == "pinned" }.count
    }

    /// The bot chats this view of the list can hold. A project's list has none: a bot's main chat is in no project.
    static func listed(_ input: SessionListInput) -> [SessionSummary] {
        let prefs = input.prefs
        guard !input.openClaw, prefs.botChats != .off, prefs.pills != .projects,
              prefs.projectFilter.intersection(input.projects.map(\.key)).isEmpty else { return [] }
        return input.botChats.filter { input.botFilter == nil || $0.profile == input.botFilter }
    }

    /// Whether they are ordinary rows here. A status pill draws one run, so the section's rows join it.
    static func mixes(_ input: SessionListInput) -> Bool { input.prefs.botChats == .mixed || input.statusChip != nil }
}
