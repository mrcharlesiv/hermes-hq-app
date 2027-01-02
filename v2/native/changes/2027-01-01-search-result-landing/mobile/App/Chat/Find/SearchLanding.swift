import Foundation

/// Where a chat opened from a search result starts: the message its excerpt came from, shown through Find in Chat.
nonisolated struct SearchLanding: Sendable {
    let term: String
    private let passage: String
    /// History that arrives later than this no longer moves the chat.
    let until = Date.now.addingTimeInterval(15)

    init?(snippet: String, query: String) {
        guard let term = SessionSearch.parts(SessionSearch.matchSnippet(snippet, query: query)).first(where: \.match)?.text else { return nil }
        self.term = term
        passage = Self.letters(snippet)
    }

    /// The first use of the matched word in the newest message that holds the excerpt, or nil when none is loaded.
    func match(in messages: [ChatMessage], foldedIds: Set<String> = [], foldedRowIds: Set<Int> = []) -> ChatFindMatch? {
        var rows: Set<String> = []
        for message in messages {
            for (index, part) in message.parts.enumerated() {
                guard case .text(let text) = part, text.range(of: term, options: ChatFind.compareOptions) != nil,
                      Self.letters(text).contains(passage) else { continue }
                rows.insert("\(message.id)|b\(message.role == .user ? 0 : index)")
            }
        }
        guard !rows.isEmpty else { return nil }
        return ChatFind.matches(term, in: messages, foldedIds: foldedIds, foldedRowIds: foldedRowIds)
            .last { rows.contains($0.rowId) && $0.occurrence == 0 }
    }

    /// Spacing, marks and ellipses differ between an excerpt and its message; the letters and numbers do not.
    private static func letters(_ text: String) -> String {
        String(text.filter { $0.isLetter || $0.isNumber }).folding(options: ChatFind.compareOptions, locale: nil)
    }
}

extension ChatViewController {
    /// Waits for the message to load. Scrolling, writing or opening Find first keeps the chat where it is.
    func landOnSearchIfAsked() {
        guard let landing = searchLanding, didAppear else { return }
        guard landing.until > .now, !composer.textView.isFirstResponder else { searchLanding = nil; return }
        let shown = input()
        guard let match = landing.match(in: shown.messages, foldedIds: shown.voiceFoldedIds,
                                        foldedRowIds: shown.voiceFoldedRowIds) else { return }
        showFind(selectedText: landing.term, at: match)
    }
}
