import Foundation

/// A goal kickoff has two public messages locally. The slash receipt is transient,
/// while the outgoing message can also come back on its own in saved history.
nonisolated struct GoalReceipt {
    let title: String
    let body: String

    private static let header = TRx(#"^(?:⊙ )?Goal set(?: \(([1-9][0-9]*)-turn budget\))?:\s*"#)

    init?(_ input: ChatRowBuilder.Input, at index: Int) {
        guard input.messages.indices.contains(index), !input.openClaw, input.room == nil else { return nil }
        let message = input.messages[index]
        guard SlashOutputRow.isSlashRow(message), !input.extensionSlashIds.contains(message.id),
              let slash = SlashOutputRow.parse(message.plainText), slash.command == "/goal",
              let match = Self.header.groups(slash.output), let prefix = match[0] else { return nil }
        body = String(slash.output.dropFirst(prefix.count))
        guard !body.isEmpty else { return nil }
        title = match[1].map {
            $0 == "1" ? hqText("Goal · Up to 1 turn") : String(format: hqText("Goal · Up to %@ turns"), $0)
        } ?? hqText("Goal")
    }

    /// Only fold a confirmed echo. Keep a contract, replacement, warning or
    /// unmatched result available in the normal expandable update row.
    func echoes(_ message: ChatMessage, in input: ChatRowBuilder.Input) -> Bool {
        guard message.role == .user, message.sender == nil, message.job == nil,
              input.media.attachments[message.id]?.isEmpty != false, message.phoneResultText == nil,
              message.parts.count == 1, case .text(let text) = message.parts[0] else { return false }
        let words = Self.objective(text) ?? text
        guard !words.isEmpty, body.hasPrefix(words), VoiceMemo.parse(text) == nil, !VoiceChatRecord.isRecord(text) else { return false }
        let tail = body.dropFirst(words.count)
        guard tail.isEmpty || tail.first?.isNewline == true else { return false }
        return tail.split(whereSeparator: \.isNewline).allSatisfy {
            $0 == "I'll keep working until the goal is done, you pause/clear it, or the budget is exhausted." ||
            $0 == "Controls: /goal status · /goal pause · /goal resume · /goal clear" ||
            $0 == "After each turn, a judge model checks if the goal is done. Hermes keeps working until it is, you pause/clear it, or the budget is exhausted. Use /goal status, /goal show, /goal pause, /goal resume, /goal clear."
        }
    }

    /// A saved invocation can lack the device-local receipt. Never turn a
    /// control command into an objective, or infer a limit from preferences.
    static func objective(_ text: String) -> String? {
        let command = "/goal"
        guard text.hasPrefix(command), text.dropFirst(command.count).first?.isWhitespace == true else { return nil }
        let words = text.dropFirst(command.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = words.split(maxSplits: 1, whereSeparator: \.isWhitespace).first else { return nil }
        switch first.lowercased() {
        case "--":
            let literal = words.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
            return literal.isEmpty ? nil : literal
        case "status", "show", "pause", "resume", "continue", "unpause", "wait", "unwait", "gate", "subgoals", "add", "remove", "draft": return nil
        case "clear", "stop", "done", "help": return words.count == first.count ? nil : words
        default: return first.hasPrefix("-") ? nil : words
        }
    }
}
