import SwiftUI

// A message's words and cards as the watch draws them (#1149 v4, v5). Small type, tight gaps. What the iPhone draws that
// the watch can't yet (a diagram, a file, a card of a kind the watch doesn't know) is a small "Open on iPhone" card:
// a tap advertises a Handoff activity (`WatchOpenTarget`) naming this chat and this message, which the iPhone offers
// on its Lock Screen and in its app switcher.
//
// v5: the Markdown is parsed once per message text (`WatchRichCache`), never in the body; a long message shows its
// first blocks and "Show more"; tables and code are still previews (no scrolling inside a bubble, so the Digital
// Crown stays with the chat) that open in a sheet. The view is Equatable: the chat's own state (the bar sliding away,
// the down arrow) doesn't redraw it.

/// What the bubbles ask the chat to put on top of itself (#1149 perf C). The chat owns the sheets, the Handoff
/// activities and the link action once for all its messages; a bubble only reports what was tapped. A plain object,
/// not observed: the bubbles hold it by identity, so nothing about it can make one of them draw again.
@MainActor final class WatchRichHost {
    /// A sheet over the chat (nil: close it).
    var present: (WatchRichSheet?) -> Void = { _ in }
    /// "Open on iPhone" for this message: the sheet and the Handoff activity.
    var onPhone: (WatchOpenTarget) -> Void = { _ in }
    /// A web address for the iPhone's browser.
    var web: (URL) -> Void = { _ in }
    /// Links in the messages' words open the link sheet. One action for the chat, so its environment never changes.
    private(set) lazy var openLink = OpenURLAction { [unowned self] url in
        if WatchLinkTarget.openable(url) { present(.link(url)) }
        return .handled
    }
}

/// What a block's taps need: the message and the chat's host.
struct WatchRichContext {
    let speaker: String
    let chat: WatchOpenTarget
    let messageID: String
    let host: WatchRichHost
}

/// What a bubble's rich content draws from: a message's id, words and cards with the speaker and chat, as one object that
/// the chat keeps while they stay the same. The bubble compares it by identity (`WatchRichView.==`), so nothing that
/// SwiftUI weighs about the bubble's input (a fresh copy of the message's strings on every pass of the chat, a
/// comparison it makes bit by bit, not through `==`) can make the bubble draw again while the message is unchanged.
final class WatchRichModel {
    let message: WatchMessage
    /// "You" or the bot's name: what VoiceOver says before the first words.
    let speaker: String
    /// The chat this message is in (its row is added per message).
    let chat: WatchOpenTarget

    init(message: WatchMessage, speaker: String, chat: WatchOpenTarget) {
        self.message = message
        self.speaker = speaker
        self.chat = chat
    }

    /// The same words, cards, speaker and chat (the rest of the message is not the rich content's).
    func matches(_ other: WatchMessage, speaker: String, chat: WatchOpenTarget) -> Bool {
        message.id == other.id && message.text == other.text && message.liveTail == other.liveTail && message.cards == other.cards
            && self.speaker == speaker && self.chat == chat
    }
}

/// The chat's models by message id: a message that did not change keeps its model from one pass to the next.
@MainActor final class WatchRichModels {
    private var byID: [String: WatchRichModel] = [:]

    func model(for message: WatchMessage, speaker: String, chat: WatchOpenTarget) -> WatchRichModel {
        if let found = byID[message.id], found.matches(message, speaker: speaker, chat: chat) { return found }
        let model = WatchRichModel(message: message, speaker: speaker, chat: chat)
        byID[message.id] = model
        return model
    }

    /// Drops the models of messages that are gone (the chat closed, the history was trimmed).
    func keep(_ ids: some Sequence<String>) {
        let wanted = Set(ids)
        if byID.count > wanted.count { byID = byID.filter { wanted.contains($0.key) } }
    }
}

struct WatchRichView: View, Equatable {
    let model: WatchRichModel
    /// The chat's sheets and links (the same object for every message).
    let host: WatchRichHost

    nonisolated static func == (lhs: WatchRichView, rhs: WatchRichView) -> Bool {
        lhs.model === rhs.model && lhs.host === rhs.host
    }

    var body: some View {
        let _ = WatchPerf.count(.richBody)
        let message = model.message
        let context = WatchRichContext(speaker: model.speaker, chat: model.chat, messageID: message.id, host: host)
        // The cache's copy for this text; a long message not parsed yet is drawn by `WatchRichPending`.
        VStack(alignment: .leading, spacing: 5) {
            if let document = WatchRichCache.shared.document(id: message.id, text: message.text) {
                WatchRichBlocks(document: document, context: context)
            } else {
                WatchRichPending(model: model, host: host)
            }
            // A reply still arriving: the words after the last whole paragraph, plain (no Markdown parse per word).
            if let tail = message.liveTail, !tail.isEmpty {
                let _ = WatchStreamMark.shown(message)
                Text(tail).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(model.speaker): \(tail)")
            }
            ForEach(Array(message.cards.enumerated()), id: \.offset) { _, card in
                WatchCardView(card: card) { host.onPhone(model.chat.at(card: card)) }
            }
        }
    }
}

/// A message's first blocks, and \"Show more\" under them when it has more.
struct WatchRichBlocks: View {
    let document: WatchRichDocument
    let context: WatchRichContext

    var body: some View {
        ForEach(0..<document.shown, id: \.self) { index in
            WatchRichBlockView(block: document.blocks[index], first: index == 0, context: context)
        }
        if document.hasMore {
            WatchShowMore { context.host.present(.message(WatchRichMessage(document: document, context: context))) }
        }
    }
}

/// A long message that is not parsed yet: its first words as plain text (its last parse while a reply is still
/// arriving) until the parse off the main thread is done. The one place the bubble keeps a state of its own, so the
/// bubble itself has none (and nothing to make it draw again but a change of the message).
struct WatchRichPending: View {
    let model: WatchRichModel
    let host: WatchRichHost
    @State private var parsed: WatchRichDocument?

    var body: some View {
        let message = model.message
        Group {
            if let document = WatchRichCache.shared.cached(id: message.id, text: message.text) ?? parsed {
                WatchRichBlocks(document: document, context: WatchRichContext(speaker: model.speaker, chat: model.chat, messageID: message.id, host: host))
            } else {
                Text(String(message.text.prefix(400))).font(.footnote).foregroundStyle(.secondary).lineLimit(8)
                    .accessibilityLabel("\(model.speaker): \(message.text.prefix(400))")
            }
        }
        .task(id: message.text) {
            guard WatchRichCache.shared.cached(id: message.id, text: message.text) == nil,
                  message.text.utf8.count > WatchRichCache.inlineLimit else { return }
            let document = await WatchRichCache.shared.parse(id: message.id, text: message.text)
            // Share the page's settle boundary and reading anchor, even on a cache miss.
            await WatchScrollGate.shared.afterScrolling()
            guard !Task.isCancelled else { return }
            WatchScrollGate.shared.noteSwap()
            parsed = document
        }
    }
}

/// The whole message ("Show more"): its parsed blocks and where they came from.
struct WatchRichMessage {
    let document: WatchRichDocument
    let context: WatchRichContext
}

/// One block of a message as the bubble (and the "Show more" sheet) draws it.
struct WatchRichBlockView: View {
    let block: WatchRichDocument.Block
    let first: Bool
    let context: WatchRichContext

    private var host: WatchRichHost { context.host }

    var body: some View {
        switch block {
        case .heading(let level, let text, let plain):
            Text(text)
                .font(level <= 1 ? .footnote.weight(.bold) : level == 2 ? .footnote.weight(.semibold) : .caption.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(label(plain))
        case .paragraph(let text, let plain):
            Text(text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(label(plain))
        case .list(let items):
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(item.marker).font(.footnote).foregroundStyle(.secondary)
                        Text(item.text).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    }.padding(.leading, CGFloat(item.depth) * 8)
                }
            }.accessibilityIdentifier("watch.rich.list")
        case .code(let language, let text, let symbol):
            WatchCodePreview(text: text, language: language, symbol: symbol) { host.present(.code(language: language, text: text, symbol: symbol)) }
        case .quote(let label, let text):
            HStack(alignment: .top, spacing: 5) {
                RoundedRectangle(cornerRadius: 1).fill(Color.secondary.opacity(0.7)).frame(width: 2)
                VStack(alignment: .leading, spacing: 1) {
                    if let label { Text(label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary) }
                    Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }.fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("watch.rich.quote")
        case .table(let table, let preview):
            WatchTablePreview(table: table, cells: preview) { host.present(.table(table)) }
        case .rule:
            Rectangle().fill(Color.secondary.opacity(0.35)).frame(height: 0.5).padding(.vertical, 2)
        case .image(let alt, let url):
            if let url {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image): image.resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10))
                    case .failure: WatchOnPhoneCard(kind: "Image", detail: alt) { onPhone() }
                    default: ProgressView().frame(maxWidth: .infinity, minHeight: 40)
                    }
                }.accessibilityLabel(alt.isEmpty ? "Image" : alt)
            } else {
                WatchOnPhoneCard(kind: "Image", detail: alt) { onPhone() }
            }
        case .link(let url):
            Button { host.present(.link(url)) } label: {
                Label(WatchLinkTarget.label(url), systemImage: "link").font(.caption2).lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 12)).controlSize(.small)
            .accessibilityIdentifier("watch.rich.link")
        case .unsupported(let kind, let detail):
            WatchOnPhoneCard(kind: kind, detail: detail) { onPhone() }
        }
    }

    private func onPhone() { host.onPhone(context.chat.at(message: context.messageID)) }
    private func label(_ text: String) -> String { first ? "\(context.speaker): \(text)" : text }
}

/// What a bubble opens on top of the chat.
enum WatchRichSheet: Identifiable {
    case link(URL)
    case table(WatchRichTable)
    case code(language: String?, text: String, symbol: String)
    /// The whole message ("Show more").
    case message(WatchRichMessage)

    var id: String {
        switch self {
        case .link(let url): "link:" + url.absoluteString
        case .table: "table"
        case .code: "code"
        case .message: "message"
        }
    }
}

/// The content of a sheet over the chat (one `.sheet` in the chat for all its messages).
struct WatchRichSheetView: View {
    let sheet: WatchRichSheet
    let host: WatchRichHost
    @Environment(\.openURL) private var openURL

    var body: some View {
        Group {
            switch sheet {
            case .link(let url):
                WatchLinkSheet(url: url, open: { openURL(url) }, onPhone: { host.web(url); host.present(nil) })
            case .table(let table):
                WatchTableSheet(table: table)
            case .code(let language, let text, let symbol):
                WatchCodeSheet(text: text, language: language, symbol: symbol)
            case .message(let message):
                wholeMessage(message)
            }
        }
        .crownSheet()
    }

    /// "Show more": the whole message, scrolled with the Digital Crown. Tables and code are drawn in full here.
    private func wholeMessage(_ message: WatchRichMessage) -> some View {
        let document = message.document
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(0..<document.blocks.count, id: \.self) { index in
                    switch document.blocks[index] {
                    case .table(let table, _): WatchTableView(table: table)
                    case .code(let language, let text, let symbol): WatchCodeFull(text: text, language: language, symbol: symbol)
                    case let other: WatchRichBlockView(block: other, first: index == 0, context: message.context)
                    }
                }
            }
            .padding(.horizontal, 4)
        }
        .accessibilityIdentifier("watch.rich.message.sheet")
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

nonisolated enum WatchStyle {
    /// Inline Markdown with code spans in monospace and links tinted and underlined.
    static func inline(_ markdown: String) -> AttributedString {
        var text = WatchInline.attributed(markdown)
        for run in text.runs {
            if run.inlinePresentationIntent?.contains(.code) == true {
                text[run.range].font = .system(size: 12, design: .monospaced)
            }
            if run.link != nil {
                text[run.range].foregroundColor = .cyan
                text[run.range].underlineStyle = .single
            }
        }
        return text
    }
}

/// The small mark in a preview's corner that says a tap opens it bigger.
private struct WatchExpandMark: View {
    var body: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            .padding(3)
            .background(Color.white.opacity(0.12), in: Circle())
            .accessibilityHidden(true)
    }
}

/// "Show more" under a long message's first blocks.
private struct WatchShowMore: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text("Show more").font(.caption2.weight(.semibold))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(.tint)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Color.white.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("watch.rich.more")
    }
}

/// A code block (or a formula) in a bubble: its first lines, cut short, still. A tap opens all of it.
private struct WatchCodePreview: View {
    let text: String
    let language: String?
    let symbol: String
    let open: () -> Void

    var body: some View {
        let preview = WatchRichPreview.codeLines(text)
        Button(action: open) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if let language, !language.isEmpty {
                        Label(language, systemImage: symbol).font(.system(size: 9).weight(.medium)).foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    WatchExpandMark()
                }
                Text(preview.lines.joined(separator: "\n")).font(.system(size: 10, design: .monospaced))
                    .lineLimit(WatchRichPreview.codeLineCount).frame(maxWidth: .infinity, alignment: .leading)
                if preview.more > 0 {
                    Text("\(preview.more) more lines").font(.system(size: 9)).foregroundStyle(.secondary)
                }
            }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(language.map { "\($0) code" } ?? "Code")
        .accessibilityHint("Opens the whole code")
        .accessibilityIdentifier("watch.rich.code")
    }
}

/// A table in a bubble: the header and first rows of its first columns, one line each, still. A tap opens all of it.
private struct WatchTablePreview: View {
    let table: WatchRichTable
    let cells: [[AttributedString]]
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: 3) {
                Grid(alignment: .topLeading, horizontalSpacing: 5, verticalSpacing: 2) {
                    ForEach(Array(cells.enumerated()), id: \.offset) { row, line in
                        GridRow {
                            ForEach(Array(line.enumerated()), id: \.offset) { _, cell in
                                Text(cell).font(row == 0 ? .system(size: 10, weight: .semibold) : .system(size: 10))
                                    .foregroundStyle(row == 0 ? .secondary : .primary)
                                    .lineLimit(1)
                            }
                        }
                        if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
                // The expand mark sits in its own line under the grid, never over a header.
                HStack(spacing: 4) {
                    if let summary = WatchRichPreview.tableSummary(table) {
                        Text(summary).font(.system(size: 9)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    WatchExpandMark()
                }
            }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Table, \(table.columns) columns, \(table.rows.count) rows")
        .accessibilityHint("Opens the whole table")
        .accessibilityIdentifier("watch.rich.table")
    }
}

/// The whole table on top of the chat, scrolled with the Digital Crown: a grid up to three columns, else one card per
/// row (the first cell its title, the others "Header: value"). The system's X closes it.
private struct WatchTableSheet: View {
    let table: WatchRichTable
    var body: some View {
        ScrollView {
            WatchTableView(table: table, large: true).padding(.horizontal, 2)
        }
        .accessibilityIdentifier("watch.rich.table.sheet")
    }
}

/// The whole code on top of the chat: monospace, lines wrapped, scrolled with the Digital Crown. "Wrap" off keeps the
/// lines whole and lets them scroll sideways.
private struct WatchCodeSheet: View {
    let text: String
    let language: String?
    let symbol: String
    @State private var wrap = true

    var body: some View {
        ScrollView(wrap ? .vertical : [.vertical, .horizontal]) {
            VStack(alignment: .leading, spacing: 6) {
                Button { wrap.toggle() } label: {
                    Label(wrap ? "Wrap: On" : "Wrap: Off", systemImage: "text.alignleft").font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("watch.rich.code.wrap")
                WatchCodeFull(text: text, language: language, symbol: symbol, wrap: wrap)
            }
            .padding(.horizontal, 2)
        }
        .accessibilityIdentifier("watch.rich.code.sheet")
    }
}

/// All of a code block's lines (up to a cap), monospace, wrapped unless asked not to.
private struct WatchCodeFull: View {
    let text: String
    let language: String?
    let symbol: String
    var wrap = true
    private static let maxLines = 500

    var body: some View {
        let lines = text.components(separatedBy: "\n")
        VStack(alignment: .leading, spacing: 2) {
            if let language, !language.isEmpty {
                Label(language, systemImage: symbol).font(.system(size: 9).weight(.medium)).foregroundStyle(.secondary)
            }
            Text(lines.prefix(Self.maxLines).joined(separator: "\n")).font(.system(size: 11, design: .monospaced))
                .fixedSize(horizontal: !wrap, vertical: true)
            if lines.count > Self.maxLines {
                Text("… \(lines.count - Self.maxLines) more lines").font(.system(size: 9)).foregroundStyle(.secondary)
            }
        }
        .padding(5)
        .frame(maxWidth: wrap ? .infinity : nil, alignment: .leading)
        .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}

/// A table drawn in full (the sheets): a grid up to three columns, else one card per row.
private struct WatchTableView: View {
    let table: WatchRichTable
    var large = false

    var body: some View {
        switch WatchTableLayout.layout(table) {
        case .grid:
            Grid(alignment: .topLeading, horizontalSpacing: 6, verticalSpacing: 3) {
                GridRow {
                    ForEach(Array(table.header.enumerated()), id: \.offset) { index, cell in
                        Text(WatchStyle.inline(cell)).font((large ? Font.caption : .caption2).weight(.semibold)).foregroundStyle(.secondary)
                            .gridColumnAlignment(alignment(index))
                    }
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { index, cell in
                            Text(WatchStyle.inline(cell)).font(large ? .footnote : .caption2).fixedSize(horizontal: false, vertical: true)
                                .multilineTextAlignment(textAlignment(index))
                        }
                    }
                }
            }
            .padding(5).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityIdentifier("watch.rich.table.grid")
        case .cards(let cards):
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    VStack(alignment: .leading, spacing: 1) {
                        if !card.title.isEmpty { Text(WatchStyle.inline(card.title)).font((large ? Font.footnote : .caption).weight(.semibold)) }
                        ForEach(Array(card.fields.enumerated()), id: \.offset) { _, field in
                            (Text(field.label.isEmpty ? "" : field.label + ": ").foregroundStyle(.secondary) + Text(WatchStyle.inline(field.value)))
                                .font(large ? .caption : .caption2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                }
            }.accessibilityIdentifier("watch.rich.tablecards")
        }
    }

    private func alignment(_ column: Int) -> HorizontalAlignment {
        switch table.alignments.indices.contains(column) ? table.alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch table.alignments.indices.contains(column) ? table.alignments[column] : .leading {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// A card of the bot's tool call (an alert, a draft, a product, a flight, a hotel) or one the watch can't draw.
struct WatchCardView: View {
    let card: WatchCard
    let onPhone: () -> Void

    var body: some View {
        if card.kind == .unsupported {
            WatchOnPhoneCard(kind: "Open on iPhone", detail: WatchPhoneCardWords.kind(card.title), action: onPhone)
        } else {
            Button(action: onPhone) {
                HStack(alignment: .top, spacing: 5) {
                if let image = card.image {
                    AsyncImage(url: image) { $0.resizable().scaledToFill() } placeholder: { Color.gray.opacity(0.3) }
                        .frame(width: 30, height: 30).clipShape(RoundedRectangle(cornerRadius: 6))
                }
                VStack(alignment: .leading, spacing: 1) {
                    Label(card.label, systemImage: card.symbol).font(.system(size: 9).weight(.medium)).foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(card.title).font(.caption.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if !card.subtitle.isEmpty { Text(card.subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                    if !card.detail.isEmpty {
                        Text(card.detail).font(.caption2).lineLimit(card.kind == .alert || card.kind == .draft ? 4 : 2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !card.trailing.isEmpty { Text(card.trailing).font(.caption2.weight(.semibold)).foregroundStyle(.tint) }
                }
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Open on iPhone for review")
            .padding(6).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("watch.rich.card")
        }
    }
}

/// Fixed presentation words; keep the action and content kind on separate lines.
nonisolated enum WatchPhoneCardWords {
    static func kind(_ title: String) -> String {
        let kind = title.components(separatedBy: " · ").first ?? title
        return ["Review on iPhone", "Open on iPhone", ""].contains(kind) ? "Card" : kind
    }
}

/// "Open on iPhone": the small card for what the watch doesn't draw.
struct WatchOnPhoneCard: View {
    let kind: String
    let detail: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "iphone").font(.caption2)
                VStack(alignment: .leading, spacing: 0) {
                    Text(kind).font(.caption2.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if !detail.isEmpty {
                        Text(detail).font(.system(size: 9)).foregroundStyle(.secondary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 12)).controlSize(.small)
        .accessibilityIdentifier("watch.rich.onphone")
        .accessibilityLabel("\(kind). Open on iPhone")
    }
}

/// A web address: open it here, or on the iPhone's browser.
private struct WatchLinkSheet: View {
    let url: URL
    let open: () -> Void
    let onPhone: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Label(WatchLinkTarget.label(url), systemImage: "link").font(.footnote.weight(.semibold)).lineLimit(1)
                Text(url.absoluteString).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(4)
                Button(action: onPhone) { Label("Open on iPhone", systemImage: "iphone").frame(maxWidth: .infinity) }
                    .buttonStyle(.glassProminent).controlSize(.small).accessibilityIdentifier("watch.link.iphone")
                Button(action: open) { Label("Open here", systemImage: "applewatch").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass).controlSize(.small).accessibilityIdentifier("watch.link.here")
            }
        }
    }
}

/// What to do on the iPhone for Handoff to show: shown while the activity is on offer.
struct WatchOnPhoneSheet: View {
    let web: Bool
    var available = true

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                Image(systemName: "iphone.gen3.radiowaves.left.and.right").font(.title3)
                Text("On your iPhone").font(.footnote.weight(.semibold))
                Text(!available ? "Open this chat in HQ on your iPhone."
                     : web ? "Wake it and swipe up from the Safari icon at the bottom of the Lock Screen, or tap it in the app switcher."
                         : "Wake it and swipe up from the HQ icon at the bottom of the Lock Screen, or tap it in the app switcher.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Text("Keep your iPhone nearby with Handoff on.").font(.system(size: 9)).foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
            }.frame(maxWidth: .infinity)
        }.accessibilityIdentifier("watch.onphone.sheet")
    }
}

/// DEBUG `-WatchPerfLog`: the moment a streamed reply's words were drawn (`stream.shown chars=N`, N the characters of
/// the reply so far), to line up with the fake gateway's log of when it sent them.
enum WatchStreamMark {
    @MainActor static func shown(_ message: WatchMessage) {
        #if DEBUG
        WatchPerfMonitor.mark("stream.shown id=\(message.id) chars=\(message.text.count + (message.liveTail?.count ?? 0))")
        #endif
    }
}
