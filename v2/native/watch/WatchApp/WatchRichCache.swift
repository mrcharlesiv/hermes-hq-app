import SwiftUI

// A message's Markdown, parsed once (#1149 v5). Splitting a long answer into blocks and running each block's words
// through `AttributedString(markdown:)` used to happen in the bubble's body, again on every redraw of the chat: a
// chat of a few very long answers stalled the watch when it opened and while it scrolled. Now a message is parsed
// once per text, off the main thread when it is long, and kept in a small cache with its own limits (the chat does
// not empty it when it closes: opening the same chat again parses nothing).

/// A message's blocks, and how many of them its bubble shows. Only those get their words styled
/// (`AttributedString(markdown:)`) when the message is parsed; the rest stay as split Markdown and are styled the first
/// time something reads them (the "Show more" sheet, which lists them lazily). A long answer in a chat costs one styled
/// bubble, not the whole answer.
nonisolated final class WatchRichDocument: @unchecked Sendable {
    struct Item: Sendable {
        var depth: Int
        var marker: String
        var text: AttributedString
    }

    enum Block: Sendable {
        case heading(level: Int, text: AttributedString, plain: String)
        case paragraph(AttributedString, plain: String)
        case list([Item])
        /// Code or a display formula (`symbol` tells them apart), shown in the bubble as a still preview.
        case code(language: String?, text: String, symbol: String)
        case quote(label: String?, text: AttributedString)
        /// The table, and the styled cells of its preview (header first).
        case table(WatchRichTable, preview: [[AttributedString]])
        case rule
        case image(alt: String, url: URL?)
        case link(URL)
        case unsupported(kind: String, detail: String)
    }

    /// All the blocks by index; one not styled yet is styled on its first read and kept.
    struct Blocks: RandomAccessCollection {
        fileprivate let owner: WatchRichDocument
        var startIndex: Int { 0 }
        var endIndex: Int { owner.raw.count }
        subscript(index: Int) -> Block { owner.block(at: index) }
    }

    private let raw: [WatchRichBlock]
    private let lock = NSLock()
    private var styled: [Block?]
    var blocks: Blocks { Blocks(owner: self) }
    /// The first `shown` blocks are the bubble's; the rest are behind "Show more".
    let shown: Int
    var hasMore: Bool { shown < raw.count }
    /// Blocks styled so far (the bubble's, and any the sheet has read).
    var styledCount: Int { lock.withLock { styled.reduce(0) { $0 + ($1 == nil ? 0 : 1) } } }

    init(markdown: String) {
        let parsed = Array(WatchRichText.blocks(markdown).prefix(WatchRichText.maxSheetBlocks))
        let count = WatchRichPreview.shownCount(parsed)
        raw = parsed
        shown = count
        styled = parsed.enumerated().map { index, block in index < count ? Self.block(block) : nil }
    }

    private func block(at index: Int) -> Block {
        if let found = lock.withLock({ styled[index] }) { return found }
        let made = Self.block(raw[index])
        lock.withLock { styled[index] = made }
        return made
    }

    private static func block(_ block: WatchRichBlock) -> Block {
        switch block {
        case .heading(let level, let text): .heading(level: level, text: WatchStyle.inline(text), plain: Self.plain(text))
        case .paragraph(let text): .paragraph(WatchStyle.inline(text), plain: Self.plain(text))
        case .list(let items): .list(items.map { Item(depth: $0.depth, marker: $0.marker, text: WatchStyle.inline($0.text)) })
        case .code(let language, let text, _): .code(language: language, text: text, symbol: "chevron.left.forwardslash.chevron.right")
        case .math(let source): .code(language: "Math", text: source, symbol: "function")
        case .quote(let label, let text): .quote(label: label, text: WatchStyle.inline(text))
        case .table(let table): .table(table, preview: WatchRichPreview.tableCells(table).map { $0.map(WatchStyle.inline) })
        case .rule: .rule
        case .image(let alt, let url): .image(alt: alt, url: url)
        case .link(let url): .link(url)
        case .unsupported(let kind, let detail): .unsupported(kind: kind, detail: detail)
        }
    }

    /// The words without Markdown, for VoiceOver: cheap, no second parse.
    private static func plain(_ markdown: String) -> String {
        markdown.replacingOccurrences(of: #"[*_~`#]"#, with: "", options: .regularExpression)
    }
}

/// Parsed messages by id and text: the same message is parsed once, an edited or growing one again. Bounded by count
/// and by characters; it keeps messages after their chat closes, so opening it again parses nothing.
@MainActor final class WatchRichCache {
    static let shared = WatchRichCache()

    /// Shorter messages are parsed at once in the body (no placeholder flash); longer ones off the main thread.
    static let inlineLimit = 2_000

    struct Key: Hashable { var id: String; var text: String }

    private var entries: [Key: WatchRichDocument] = [:]
    private var order: [Key] = []
    private(set) var characters = 0
    let maxEntries: Int
    let maxCharacters: Int
    /// Parses done for this cache (a hit adds none): what the tests and `-WatchPerfLog` read.
    private(set) var parses = 0

    init(maxEntries: Int = 120, maxCharacters: Int = 600_000) {
        self.maxEntries = maxEntries
        self.maxCharacters = maxCharacters
    }

    var count: Int { entries.count }

    func cached(id: String, text: String) -> WatchRichDocument? {
        let key = Key(id: id, text: text)
        guard let found = entries[key] else { return nil }
        if order.last != key, let index = order.firstIndex(of: key) { order.remove(at: index); order.append(key) }
        return found
    }

    /// The parsed message: from the cache, or parsed now when it is short (`inlineLimit`). Nil: parse it with `parse`.
    func document(id: String, text: String) -> WatchRichDocument? {
        if let found = cached(id: id, text: text) { return found }
        guard text.utf8.count <= Self.inlineLimit else { return nil }
        let document = WatchRichDocument(markdown: text)
        parses += 1
        insert(document, id: id, text: text)
        return document
    }

    #if DEBUG
    private static let debugDelay: Int = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let flag = arguments.firstIndex(of: "-WatchParseDelay"), arguments.indices.contains(flag + 1) else { return 0 }
        return Int(arguments[flag + 1]) ?? 0
    }()
    #endif

    /// Stage the bubble previews before exposing an older page. Use the same bounded cache
    /// as the first render, so a long answer normally needs no placeholder or second layout.
    func prepareOlder(_ rows: [WatchMessage]) async {
        for row in rows where !row.note && !row.text.isEmpty {
            guard !Task.isCancelled else { return }
            _ = await parse(id: row.id, text: row.text)
        }
    }

    /// Parses a long message off the main thread and keeps it.
    func parse(id: String, text: String) async -> WatchRichDocument {
        if let found = cached(id: id, text: text) { return found }
        #if DEBUG
        // `-WatchParseDelay <ms>`: a parse that takes this much longer (a slow watch), to see the rows' heights change under a finger.
        let delay = Self.debugDelay
        #endif
        let document = await Task.detached(priority: .userInitiated) {
            #if DEBUG
            if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
            #endif
            return WatchRichDocument(markdown: text)
        }.value
        parses += 1
        insert(document, id: id, text: text)
        return document
    }

    func insert(_ document: WatchRichDocument, id: String, text: String) {
        let key = Key(id: id, text: text)
        if entries.updateValue(document, forKey: key) == nil {
            order.append(key)
            characters += text.utf8.count
        }
        // An older text of the same message (a reply still arriving) is no use any more.
        if let stale = order.firstIndex(where: { $0.id == id && $0 != key }) { drop(at: stale) }
        while order.count > maxEntries || (characters > maxCharacters && order.count > 1) { drop(at: 0) }
    }

    func removeAll() {
        entries = [:]
        order = []
        characters = 0
    }

    private func drop(at index: Int) {
        let key = order.remove(at: index)
        entries[key] = nil
        characters -= key.text.utf8.count
    }
}
