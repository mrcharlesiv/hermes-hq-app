/// A Bot can finish a report with [SILENT] on a line of its own. An inline mention
/// or a marker followed by more words is part of the message.
nonisolated enum SilentFooter {
    static func matches(_ text: String) -> Bool {
        matches(reversed: text.reversed())
    }

    /// Read just the tail, even when a long reply spans several streamed text parts.
    static func matches(reversed characters: some Sequence<Character>) -> Bool {
        var tail = characters.makeIterator()
        var next = tail.next()
        while next?.isWhitespace == true { next = tail.next() }
        guard next == "]" else { return false }
        for expected in "[SILENT]".reversed() {
            guard let c = next, c == expected || c.uppercased() == String(expected) else { return false }
            next = tail.next()
        }
        while next == " " || next == "\t" { next = tail.next() }
        return next?.isNewline == true
    }

    static func silentDelivery(_ body: String) -> Bool {
        body == "[SILENT]" || matches(body)
    }
}
