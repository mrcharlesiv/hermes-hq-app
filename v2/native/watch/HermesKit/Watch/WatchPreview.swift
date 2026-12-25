import Foundation

// The start of a bot's last message, one or two grey lines under its name in the watch's bots list (#1149 v6).
//
// - The iPhone sends it per bot (`WatchRosterBot.preview`): the text its own Bots list shows for the row
//   (`Bot.preview`, already cleaned by `RosterPreview.cleanPreviewText`), passed through `line(_:)` again so that what
//   travels is what the chat would show: no routing header, turn context, card wire tag or silence marker.
// - The watch passes what it sends and reads in a chat through the same `line(_:)` (`WatchStore`), so the list is
//   current between two handoffs; the iPhone's preview wins once its own `lastActive` is newer.
// - Foundation-only (the filters are `VisibleText`'s, shared with the chat); compiled into the iPhone and the watch.

nonisolated enum WatchPreview {
    /// The most characters a preview keeps. The handoff is small (`WatchSync.contextBudget`), and the list shows two lines.
    static let maxLength = 80

    private static let fence = TRx(#"```[\s\S]*?(?:```|\z)"#)
    private static let image = TRx(#"!?\[([^\]]*)\]\([^)]*\)"#)
    private static let emphasis = TRx(#"\*\*|__|~~|`+"#)
    private static let lineMarker = TRx(#"(?m)^\s{0,3}(?:#{1,6}\s+|>\s?|[-*+]\s+)"#)
    private static let note = TRx(#"\[\s*(?:system(?: note)?|runtime note|note to self|context|internal)\s*:[^\]]*(?:\]|\z)"#, [.caseInsensitive])
    private static let machineTag = TRx(#"<([a-z][\w-]*)>[\s\S]*?(?:</\1>|\z)"#, [.caseInsensitive])

    /// One short plain line from a message's text, or nil when nothing a person would read is left (a silence marker,
    /// a machine note, a card's wire answer). `user`: the text is the person's own (their row's context is removed).
    static func line(_ raw: String?, user: Bool = false) -> String? {
        guard var text = raw, !text.isEmpty else { return nil }
        text = VisibleText.strippingOrigin(text)
        text = user ? VisibleText.userDisplay(text) : VisibleText.strippingTurnContext(text)
        if VisibleText.isSilentWords(text) || VisibleText.isTaskSnapshot(text) || VisibleText.isModelSwitch(text) { return nil }
        // A person's own answer to a card says its words; the bot's wire tag has none worth a line.
        if VisibleText.isCardAnswer(text) { text = VisibleText.cardAnswerWords(text) ?? "" }
        text = machineTag.replace(note.replace(text, with: " "), with: " ")
        text = fence.replace(text, with: " ")
        text = image.replace(text, with: "$1")
        text = lineMarker.replace(text, with: "")
        text = emphasis.replace(text, with: "")
        let flat = VisibleText.flat(text)
        guard !flat.isEmpty, !VisibleText.isSilentWords(flat) else { return nil }
        return cut(flat)
    }

    /// At most `maxLength` characters, cut at a word where there is one near the end, with an ellipsis.
    static func cut(_ text: String, to limit: Int = maxLength) -> String {
        guard text.count > limit else { return text }
        var head = String(text.prefix(limit - 1))
        if let space = head.lastIndex(of: " "), head.distance(from: head.startIndex, to: space) > limit * 2 / 3 {
            head = String(head[..<space])
        }
        return head.trimmingCharacters(in: .whitespaces) + "…"
    }

    /// The last line a chat shows: the newest message that has words (a note from the watch itself, a waiting approval
    /// and an empty streaming row do not count).
    static func line(of messages: [WatchMessage]) -> String? {
        for message in messages.reversed() where !message.note && !message.approval && message.askID == nil && !message.id.hasPrefix("attention-") {
            if let line = line(message.text, user: message.isUser) { return line }
        }
        return nil
    }
}
