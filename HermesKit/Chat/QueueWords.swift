// [m9/composer] The queue card's words (docs/spec/3x-composer.md §15.3, §16), the web's strings exactly
// (S:ui-chat/queue-view.tsx). Pure, unit tested in Tests/Composer.

import Foundation

nonisolated enum QueueWords {
    /// The card's header for `count` waiting messages.
    static func header(count: Int, paused: Bool, running: Bool) -> String {
        let one = count <= 1
        if paused { return one ? String(localized: "Queue Paused") : String(localized: "Queue Paused · \(count) Messages") }
        if running { return one ? String(localized: "Queued · Sends After This Reply") : String(localized: "\(count) Queued · Send After This Reply") }
        return one ? String(localized: "Queued") : String(localized: "\(count) Queued")
    }

    /// What VoiceOver reads for the header ("Queue paused, 2 messages").
    static func spokenHeader(count: Int, paused: Bool, running: Bool) -> String {
        if paused { return count == 1 ? String(localized: "Queue paused, 1 message") : String(localized: "Queue paused, \(count) messages") }
        if running {
            return count == 1 ? String(localized: "1 message queued, sends after this reply")
                : String(localized: "\(count) messages queued, send after this reply")
        }
        return count == 1 ? String(localized: "1 message queued") : String(localized: "\(count) messages queued")
    }

    /// Resume shows only while the queue is paused and something waits.
    static func showsResume(count: Int, paused: Bool) -> Bool { paused && count > 0 }

    /// The caption under a row (spec §15.3): "Sending…" while it goes into the reply, "Editing" while its words are in
    /// the composer, else what is attached beside its words ("2 Photos"); nil for none.
    static func caption(sending: Bool, editing: Bool, attached: String?) -> String? {
        if sending { return String(localized: "Sending…") }
        // A row with photos or files keeps them through an edit: the caption goes on saying so.
        if editing { return attached.map { String(localized: "Editing · \($0)") } ?? String(localized: "Editing") }
        return attached
    }

    /// VoiceOver's name for a row's ⋯: "More, " and the row's opening words, so each ⋯ says which message it is for.
    static func moreLabel(_ words: String) -> String {
        let flat = words.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !flat.isEmpty else { return String(localized: "More") }
        let short = flat.count > 40 ? String(flat.prefix(40)).trimmingCharacters(in: .whitespaces) + "…" : flat
        return String(localized: "More, \(short)")
    }

    /// The message field when a queued edit's row is gone by Save (its words can't go back in place): the edited words,
    /// over whatever the field held before the edit (nothing typed is lost either way).
    static func editedField(current: String, queued: String) -> String {
        let typed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return queued }
        if queued.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return current }
        var kept = current
        while kept.last?.isWhitespace == true { kept.removeLast() }
        return kept + "\n" + queued
    }
}
