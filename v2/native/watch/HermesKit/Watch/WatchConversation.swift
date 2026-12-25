import Foundation

// A platform-neutral projection, not a second gateway wire format.
nonisolated struct WatchBot: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    /// Demo: a bundled image. Phase two: the bot's own avatar from the server. `nil` falls back to the initial.
    var avatar: WatchAvatar? = nil
    var unread: Int
    var attention: Bool = false
    var activity: Int
    /// Current authoritative pending snapshot, not an unread message count.
    var pendingApprovals: Int = 0
    /// All Gateways Together: the gateway the bot is on (`WatchAccount.id`), its name for the small label, and the
    /// bot's profile (its chat's id) while `id` is made unique across gateways. nil in the one-gateway list.
    var gateway: String? = nil
    var gatewayName: String? = nil
    var profile: String? = nil
    /// The iPhone's Sort By for the gateway and this bot's pin and last activity (`WatchBotOrder`); nil in the demo.
    var sort: WatchSortMode? = nil
    var pinned = false
    var lastActive: Double? = nil
    /// The start of its last visible message (`WatchPreview`): from the iPhone's handoff, newer from what this watch
    /// saw (`WatchStore`). nil: no line under the name.
    var preview: String? = nil
    /// The iPhone's section for the bot (`WatchBotGroups`); nil: unassigned.
    var section: String? = nil
    /// The small pin by the name (list and carousel): only for a bot pinned on the iPhone.
    var showsPin: Bool { pinned }
    /// The chat's id on its gateway.
    var conversation: String { profile ?? id }
    var initial: String { String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1)).uppercased() }
}

nonisolated enum WatchAvatar: Hashable, Sendable {
    /// An image in the watch app's asset catalog (demo data).
    case asset(String)
    /// A server-provided avatar; the UI loads it and shows the initial until it arrives.
    case remote(URL)
}

nonisolated struct WatchMessage: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let isUser: Bool
    var text: String
    var attachments: [WatchAttachment] = []
    var threadID: String? = nil
    var replies: Int = 0
    var approval: Bool = false
    /// The full command a pending approval asks to run.
    var command: String? = nil
    /// A line from the watch itself, not the chat ("Not sent…"): small and grey, never sent anywhere.
    var note = false
    /// Cards the bot's tool calls draw (an alert, a draft, a product, a flight, a hotel) and ones only the iPhone draws.
    var cards: [WatchCard] = []
    /// A question from the bot with answers to pick from (`WatchQuestion.swift`); the message's text is the question.
    var question: WatchQuestion? = nil
    /// A live question's or approval's id on the gateway (`WatchAsk`); nil for the demo's and for the chat's messages.
    var askID: String? = nil
    /// Displayed server generation, if the read projection supplies it. Missing never authorizes a decision.
    var askGeneration: Int? = nil
    /// Local read-incarnation; changes when an observed request is removed or its semantics change.
    var askIncarnation: String? = nil
    /// False when the gateway supplied only a shortened command. Review never pretends that preview is complete.
    var askCommandComplete: Bool? = nil
    /// The decisions a live approval takes (`WatchAsk`), in the iPhone's order; nil: all of them (the demo).
    var approvalChoices: [WatchApprovalChoice]? = nil
    /// One plain sentence for a live request the watch cannot answer whatever the connection (`WatchAskLimit`).
    /// In memory only, like `reviewStale`.
    var askNote: String? = nil
    /// "2 of 3" when the question is one of several the same card asks; nil otherwise.
    var askStep: String? = nil
    /// A stored question whose answer is not stored yet (`WatchAsked`). In memory only: a kept chat never claims that
    /// something still waits.
    var asking: Bool? = nil
    /// The questions of a question card with what became of each (`WatchAsked`): the card is drawn from these.
    var asked: [WatchAskedItem]? = nil
    /// A live approval with what this watch knows became of it (`WatchApprovalCards`): a decision on its way, the
    /// confirmed one, or that it no longer waits. In memory only, like the approval itself.
    var decided: WatchAskedItem? = nil
    /// A bot's answer that is still arriving (`WatchEventsWire`): `text` is its Markdown so far, this the words after it,
    /// drawn as plain text until the next paragraph is whole (no Markdown parse per word). nil: the message is as it is.
    var liveTail: String? = nil
    /// In-memory source freshness, separate from unread and transcript history.
    var reviewStale: Bool? = nil
    /// The person's message that has not reached the chat (`WatchOutbox`); nil for the chat's own messages.
    var delivery: WatchDelivery? = nil
    var deliveryReason: String? = nil

    /// `liveTail` is a moment of a streamed reply and never leaves memory: the kept chats (`WatchChatCache`) write and read
    /// the rest (a message that was still arriving is kept, if at all, as its settled text).
    private enum CodingKeys: String, CodingKey {
        case id, isUser, text, attachments, threadID, replies, approval, command, note, cards, question, askID, askGeneration, askIncarnation, askCommandComplete, approvalChoices
        case asked
    }

    /// Compact summary for the chat card: the first line of the command, whitespace collapsed.
    var commandSummary: String {
        let first = (command ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

nonisolated enum WatchAttachment: Hashable, Sendable, Codable {
    case image(String)
    case file(String)
}

nonisolated enum WatchMessageBlock: Equatable, Sendable {
    case text(String)
    case onPhone(String)
}

/// Keep prose intact; never attempt to squeeze code or a table onto a watch.
nonisolated enum WatchMessageFormatter {
    /// Inline Markdown with unfinished markers removed, so a streaming reply never shows a raw `**` or `` ` ``
    /// before its closing marker arrives. Finished pairs are kept untouched. Code spans are left as they are.
    static func displayMarkdown(_ text: String) -> String {
        let chars = Array(text)
        struct Marker { var token: String; var start: Int; var length: Int }
        var open: [Marker] = []
        var drop = Set<Int>()
        var inCode: Marker?
        var index = 0
        func alnum(_ i: Int) -> Bool { chars.indices.contains(i) && (chars[i].isLetter || chars[i].isNumber) }
        func lineStart(_ i: Int) -> Bool {
            var j = i - 1
            while j >= 0, chars[j] == " " || chars[j] == "\t" { j -= 1 }
            return j < 0 || chars[j] == "\n"
        }
        while index < chars.count {
            let char = chars[index]
            if char == "\\" { index += 2; continue }
            if char == "`" {
                var end = index
                while end < chars.count, chars[end] == "`" { end += 1 }
                let marker = Marker(token: String(chars[index..<end]), start: index, length: end - index)
                if let code = inCode { if code.token == marker.token { inCode = nil } }
                else { inCode = marker }
                index = end
                continue
            }
            if inCode != nil || !"*_~".contains(char) { index += 1; continue }
            var end = index
            while end < chars.count, chars[end] == char { end += 1 }
            let run = end - index
            // A list bullet, or an underscore inside a word, is not emphasis.
            if (char == "*" && run == 1 && lineStart(index) && end < chars.count && chars[end] == " ")
                || (char == "_" && alnum(index - 1) && alnum(end)) {
                index = end
                continue
            }
            var position = index
            var remaining = run
            while remaining > 0 {
                let length = char == "~" ? (remaining >= 2 ? 2 : 0) : (remaining >= 2 ? 2 : 1)
                if length == 0 { break }
                let token = String(repeating: char, count: length)
                let canClose = position > 0 && !chars[position - 1].isWhitespace
                let canOpen = end >= chars.count || !chars[end].isWhitespace
                if canClose, let at = open.lastIndex(where: { $0.token == token }) {
                    // Anything opened inside the pair that never closed is dropped.
                    for inner in open[(at + 1)...] { drop.formUnion(inner.start..<(inner.start + inner.length)) }
                    open.removeSubrange(at...)
                } else if canOpen {
                    open.append(Marker(token: token, start: position, length: length))
                }
                position += length
                remaining -= length
            }
            index = end
        }
        for marker in open { drop.formUnion(marker.start..<(marker.start + marker.length)) }
        if let code = inCode { drop.formUnion(code.start..<(code.start + code.length)) }
        guard !drop.isEmpty else { return text }
        return String(chars.enumerated().compactMap { drop.contains($0.offset) ? nil : $0.element })
    }

    static func blocks(_ markdown: String) -> [WatchMessageBlock] {
        let lines = markdown.components(separatedBy: .newlines)
        var result: [WatchMessageBlock] = []
        var prose: [String] = []
        var index = 0
        func flush() {
            let text = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { result.append(.text(text)) }
            prose.removeAll()
        }
        while index < lines.count {
            let line = lines[index].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                flush()
                let fence = String(line.prefix(3))
                index += 1
                while index < lines.count && !lines[index].trimmingCharacters(in: .whitespaces).hasPrefix(fence) {
                    index += 1
                }
                result.append(.onPhone("Code"))
            } else if index + 1 < lines.count && line.contains("|") && isTableDivider(lines[index + 1]) {
                flush()
                index += 2
                while index < lines.count && lines[index].contains("|") && !lines[index].isEmpty { index += 1 }
                result.append(.onPhone("Table"))
                continue
            } else {
                prose.append(lines[index])
            }
            index += 1
        }
        flush()
        return result
    }

    private static func isTableDivider(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.contains("-") && trimmed.contains("|")
            && trimmed.allSatisfy { "|-: \t".contains($0) }
    }
}

/// Phase two supplies an account-scoped implementation. No credentials or transport in this projection.
@MainActor protocol WatchConversationSource: AnyObject {
    /// The account or gateway the roster belongs to, shown beside the clock. The demo is "Demo".
    var environmentName: String { get }
    var bots: [WatchBot] { get }
    func messages(in conversation: String) -> [WatchMessage]
    func send(_ text: String, in conversation: String)
    /// Cumulative text snapshots; a live source can yield gateway updates without changing the UI/store.
    func reply(to text: String, in conversation: String) -> AsyncThrowingStream<String, Error>
    func approve(_ choice: String, in conversation: String)
    /// The person picked an answer to a bot's question. True when the question took it (it was still waiting and the
    /// answer is one of its options); a second answer is refused. Sources without questions keep the default (false).
    func answer(_ option: String, toQuestion messageID: String, in conversation: String) -> Bool
    func appendReply(_ message: WatchMessage, in conversation: String)
    func markRead(_ botID: String)
    /// Ask the gateway again after it didn't answer (Try Again). True when it answered.
    func reconnect() async -> Bool
    /// Start reading: `changed` after anything new, `failed` when the gateway can't be used (no answer, sign-in over).
    func start(changed: @escaping @MainActor () -> Void, failed: @escaping @MainActor (WatchFailure) -> Void)
    /// A chat came on screen: its newest messages are read (live). Only one chat is kept in memory.
    func open(_ conversation: String)
    /// The chat left the screen: its messages are let go.
    func close(_ conversation: String)
    /// The person scrolled to the top: the next older page.
    func loadOlder(in conversation: String)
    func history(in conversation: String) -> WatchHistoryStatus
    /// A recording's words from the bot's Speech to Text (Hermes dictation). Throws `WatchDictationFailure`.
    func transcribe(_ audio: Data, mime: String, in conversation: String) async throws -> String
    /// Whether the bot's Speech to Text is on; nil when it isn't known.
    func speechToTextEnabled(in conversation: String) async -> Bool?
    /// The models the bot menu offers: the favourites starred on the iPhone.
    var favoriteModels: [WatchModelChoice] { get }
    /// The bot's main chat: its model and thinking level as last read or set; nil before the first read.
    func chatSettings(for bot: String) -> WatchChatSettings?
    /// Read them again (the bot menu opened).
    func loadChatSettings(for bot: String) async
    /// Change them; answers what the chat has now. Throws `WatchSettingsFailure` (its words are shown).
    func applyChatSettings(_ settings: WatchChatSettings, for bot: String) async throws -> WatchChatSettings
    /// The app came back on screen: read again what may have changed while it was away (a live source's questions
    /// and approvals).
    func resumed()
    /// The chat is likely to open next (the carousel rests on its bot): a live source reads its newest page ahead.
    func prefetch(_ conversation: String)
}

extension WatchConversationSource {
    func start(changed: @escaping @MainActor () -> Void, failed: @escaping @MainActor (WatchFailure) -> Void) {}
    func open(_ conversation: String) {}
    func close(_ conversation: String) {}
    func loadOlder(in conversation: String) {}
    func history(in conversation: String) -> WatchHistoryStatus { .complete }
    func transcribe(_ audio: Data, mime: String, in conversation: String) async throws -> String {
        throw WatchDictationFailure.unreachable
    }
    func speechToTextEnabled(in conversation: String) async -> Bool? { nil }
    var favoriteModels: [WatchModelChoice] { [] }
    func chatSettings(for bot: String) -> WatchChatSettings? { nil }
    func loadChatSettings(for bot: String) async {}
    func applyChatSettings(_ settings: WatchChatSettings, for bot: String) async throws -> WatchChatSettings {
        throw WatchSettingsFailure.phoneAway
    }
    func resumed() {}
    func prefetch(_ conversation: String) {}
}

/// Stands in while there is no gateway from the iPhone: no bots, nothing to send to. The app shows its notice instead.
@MainActor final class NoGatewayWatchConversationSource: WatchConversationSource {
    let environmentName = ""
    let bots: [WatchBot] = []
    func messages(in conversation: String) -> [WatchMessage] { [] }
    func send(_ text: String, in conversation: String) {}
    func reply(to text: String, in conversation: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { $0.finish(throwing: CancellationError()) }
    }
    func approve(_ choice: String, in conversation: String) {}
    func appendReply(_ message: WatchMessage, in conversation: String) {}
    func markRead(_ botID: String) {}
    func reconnect() async -> Bool { false }
}

@MainActor final class DemoWatchConversationSource: WatchConversationSource {
    private(set) var environmentName = "Demo"
    private(set) var bots: [WatchBot] = [
        .init(id: "atlas", name: "Atlas", avatar: .asset("AvatarAtlas"), unread: 2, activity: 3,
              preview: "If the weather changes, swap the walk for a small museum."),
        .init(id: "nova", name: "Nova", avatar: .asset("AvatarNova"), unread: 1, activity: 2,
              preview: "Run this command? cd /tmp/demo && printf 'Demo ready'"),
        .init(id: "scout", name: "Scout", avatar: .asset("AvatarScout"), unread: 0, activity: 1,
              preview: "Trail notes: take the shorter loop for a gentle afternoon.")
    ]
    var conversations: [String: [WatchMessage]] = [
        "atlas": [
            .init(id: "question", isUser: true, text: "Plan a quiet weekend outdoors."),
            .init(id: "plan", isUser: false, text: """
            **A little room to recharge**

            Start with a slow breakfast and a short walk. Leave the morning open: there is no need to fit everything into one day.

            On Saturday, choose a shaded trail and take a picnic. Bring water, a light layer and a notebook. Stop whenever you find somewhere worth staying.

            On Sunday, try a nearby garden, then head home early enough to cook something simple. Keep the evening free for a book and a little planning for the week ahead.

            **Keep it flexible**

            If the weather changes, swap the walk for a small museum. The point is to come home rested, not to finish a checklist.
            """, attachments: [.image("Trail preview"), .file("weekend-notes.pdf")], threadID: "weekend-thread", replies: 3),
            .init(id: "details", isUser: false, text: """
            Here are the details for later.

            | Day | Plan |
            | --- | --- |
            | Saturday | Walk |
            | Sunday | Garden |

            ```swift
            let weekend = ["Walk", "Garden"]
            ```

            The full table and code are easier to read on your iPhone.
            """)
        ],
        "nova": [.init(id: "approval", isUser: false, text: "Run this command?", approval: true, command: "cd /tmp/demo && printf 'Demo ready\\n' && ls -la ./build | head -20 && echo 'All done'")],
        "scout": [.init(id: "scout-note", isUser: false, text: "**Trail notes**\n\nTake the shorter loop for a gentle afternoon. The viewpoint is a good place for a break.")],
        "weekend-thread": [
            .init(id: "thread-1", isUser: true, text: "What should I pack?"),
            .init(id: "thread-2", isUser: false, text: "Water, a light jacket and a picnic. Keep your bag light."),
            .init(id: "thread-3", isUser: true, text: "Add a notebook too.")
        ]
    ]

    init() {}

    /// Another demo gateway (`-WatchDemoScreen gateways`): its own name and bots, one greeting in each bot's chat.
    init(gateway name: String, bots: [WatchBot]) {
        environmentName = name
        self.bots = bots
        conversations = Dictionary(uniqueKeysWithValues: bots.map {
            ($0.id, [WatchMessage(id: "hello-\($0.id)", isUser: false, text: "Hi, this is \($0.name) on \(name).")])
        })
    }

    /// DEBUG `-WatchDemoScreen question` and the tests: Scout's chat ends with a question to answer
    /// (`trailQuestion`). Not in the other demo screens, so their chats stay as they were (a waiting question blocks
    /// sending, as an approval does).
    /// The bots filed in made-up sections, as the iPhone's Bots list files them (DEBUG `-WatchDemoGroups`): two in Work,
    /// two in Home, two unassigned. Only the first three have a picture; the others show their initial.
    /// `pinned`: Juno and Scout are pinned (Scout first), as on the iPhone's Pinned tiles.
    func fileInSections(pinned: Bool = false) {
        func demo(_ id: String, _ name: String, _ unread: Int, _ activity: Int, _ section: String?, face: String? = nil, preview: String) -> WatchBot {
            WatchBot(id: id, name: name, avatar: face.map { .asset($0) }, unread: unread, activity: activity,
                     pinned: pinned && (id == "juno" || id == "scout"), preview: preview, section: section)
        }
        bots = [
            demo("atlas", "Atlas", 2, 6, "Work", face: "AvatarAtlas", preview: "If the weather changes, swap the walk for a small museum."),
            demo("nova", "Nova", 1, 5, "Work", face: "AvatarNova", preview: "Run this command? cd /tmp/demo && printf 'Demo ready'"),
            demo("scout", "Scout", 0, 4, "Home", face: "AvatarScout", preview: "Trail notes: take the shorter loop for a gentle afternoon."),
            demo("ivy", "Ivy", 0, 3, "Home", preview: "The tomatoes need water."),
            demo("otto", "Otto", 0, 2, nil, preview: "Draft is ready for a look."),
            demo("juno", "Juno", 0, 1, nil, preview: "Nothing new today."),
        ]
    }

    init(asking: Bool) {
        if asking { conversations["scout", default: []].append(Self.trailQuestion) }
    }

    /// A made-up `clarify`: three short answers and one that takes two lines.
    static let trailQuestion = WatchMessage(
        id: "trail-question", isUser: false, text: "Which trail should I plan for?",
        question: WatchQuestion(options: [
            "The shorter loop",
            "The ridge path to the viewpoint",
            "The long lakeside trail, with a picnic stop halfway round",
            "Surprise me"
        ]))

    /// Atlas's chat holds `longHistory` made-up messages and is read like a gateway's: the newest 30 when it opens,
    /// 30 older ones each time the person scrolls to the top, never more than 200 (`WatchHistory`), let go on close.
    /// DEBUG `-WatchDemoScreen history` / `historyCap` and the tests use it.
    init(longHistory: Int) {
        conversations["atlas"] = Self.longChat(longHistory)
        paged = ["atlas"]
    }

    /// Atlas's chat is the rich-content sample (`-WatchDemoScreen rich…`): headings, lists, code, tables, cards.
    init(rich: Bool) {
        if rich { conversations["atlas"] = WatchDemoRich.chat }
    }

    /// Atlas's chat is 30 very long Markdown messages (`-WatchDemoScreen heavy`, the performance check).
    init(heavy: Bool) {
        if heavy { conversations["atlas"] = WatchDemoHeavy.chat() }
    }

    #if DEBUG
    /// DEBUG `-WatchDemoPaged N` with `-WatchDemoScreen heavy` (baseline measurements): Atlas's chat holds `count` very long
    /// answers and is read a page at a time, like a gateway's (30 when it opens, 30 older per scroll to the top, 200 at most).
    init(heavyPaged count: Int) {
        conversations["atlas"] = WatchDemoHeavy.chat(count: count)
        paged = ["atlas"]
    }

    /// DEBUG `-WatchDemoBots N` (baseline measurements): the roster grows to `count` bots; the made-up ones borrow the three
    /// bundled portraits in turn (so every row decodes an image) and have a one-line chat each.
    func fillRoster(_ count: Int) {
        let faces = ["AvatarAtlas", "AvatarNova", "AvatarScout"]
        while bots.count < count {
            let n = bots.count + 1
            let id = String(format: "demo-bot-%02d", n)
            bots.append(WatchBot(id: id, name: String(format: "Demo %02d", n), avatar: .asset(faces[n % faces.count]),
                                 unread: n % 5 == 0 ? 1 : 0, activity: 0,
                                 preview: "Short note \(n): nothing needs your attention."))
            conversations[id] = [WatchMessage(id: "hello-\(id)", isUser: false, text: "Hello from Demo \(n).")]
        }
    }
    #endif

    static func longChat(_ count: Int) -> [WatchMessage] {
        (1...max(count, 1)).map { n in
            WatchMessage(id: "long-\(n)", isUser: n % 2 == 1,
                         text: n % 2 == 1 ? "Message \(n): how is the trail now?" : "Message \(n): clear and quiet so far.")
        }
    }

    // A paged chat: only the open one is in memory, as with a gateway.
    private var paged: Set<String> = []
    private var history = WatchHistory()
    private var openChat: String?
    private var loadingOlder = false
    private var changed: @MainActor () -> Void = {}
    /// How long an older page takes to arrive.
    var pageDelay: Duration = .milliseconds(400)
    /// A watch demo can hold a fetched page until the same scroll boundary as a live chat.
    var beforePrepend: @MainActor ([WatchMessage]) async -> Void = { _ in }
    private var olderRead: Task<Void, Never>?
    /// The next this many older pages fail, as a gateway that doesn't answer would (DEBUG `historyError`, the tests).
    var failingPages = 0
    private var olderFailed = false

    func start(changed: @escaping @MainActor () -> Void, failed: @escaping @MainActor (WatchFailure) -> Void) {
        self.changed = changed
    }

    func messages(in conversation: String) -> [WatchMessage] {
        guard paged.contains(conversation) else { return conversations[conversation, default: []] }
        return conversation == openChat ? history.messages : []
    }

    func history(in conversation: String) -> WatchHistoryStatus {
        guard paged.contains(conversation) else { return .complete }
        guard conversation == openChat, history.loaded else { return .loading }
        if history.capped { return .capped }
        if loadingOlder { return .loadingOlder }
        if olderFailed { return .olderFailed }
        return history.canLoadOlder ? .more : .complete
    }

    func open(_ conversation: String) {
        if let current = openChat, current != conversation { close(current) }
        guard paged.contains(conversation), openChat != conversation else { return }
        openChat = conversation
        history = WatchHistory()
        history.takeLatest(page(conversation, offset: 0))
    }

    func close(_ conversation: String) {
        guard openChat == conversation else { return }
        olderRead?.cancel()
        olderRead = nil
        openChat = nil
        history = WatchHistory()
        loadingOlder = false
        olderFailed = false
    }

    func loadOlder(in conversation: String) {
        guard conversation == openChat, history.canLoadOlder, !loadingOlder else { return }
        loadingOlder = true
        olderFailed = false
        changed()
        olderRead = Task {
            do { try await Task.sleep(for: pageDelay) } catch { return }
            guard openChat == conversation, loadingOlder else { return }
            if failingPages > 0 {
                failingPages -= 1
                loadingOlder = false
                olderFailed = true
                changed()
                return
            }
            await beforePrepend(page(conversation, offset: history.rowsRead).messages)
            guard !Task.isCancelled, openChat == conversation, loadingOlder, history.canLoadOlder else { return }
            history.takeOlder(page(conversation, offset: history.rowsRead))
            loadingOlder = false
            changed()
        }
    }

    /// `offset` rows back from the newest, a page at most; a row's id is its place in the chat.
    private func page(_ conversation: String, offset: Int) -> WatchHistoryPage {
        let all = conversations[conversation, default: []]
        let end = max(all.count - offset, 0), start = max(end - WatchWire.pageSize, 0)
        return WatchHistoryPage(messages: Array(all[start..<end]), rows: end - start, session: nil, rowIDs: Array(start..<end))
    }

    /// The open paged chat changed (a send, a reply, a decision): its newest page is read again.
    private func reread(_ conversation: String) {
        guard conversation == openChat else { return }
        history.takeLatest(page(conversation, offset: 0))
    }

    func send(_ text: String, in conversation: String) {
        conversations[conversation, default: []].append(.init(id: UUID().uuidString, isUser: true, text: text))
        reread(conversation)
        if let index = bots.firstIndex(where: { $0.id == conversation }) {
            bots[index].activity = (bots.map(\.activity).max() ?? 0) + 1
        }
    }
    func reply(to text: String, in conversation: String) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Task.sleep(for: .seconds(3))
                    let full = "**Demo reply**\n\nI have added your note to this plan. Keep it simple, leave room for a break, and adjust as you go. This response is simulated on your watch; nothing was sent to a server."
                    var partial = ""
                    for word in full.components(separatedBy: " ") {
                        try Task.checkCancellation()
                        partial += (partial.isEmpty ? "" : " ") + word
                        continuation.yield(partial)
                        try await Task.sleep(for: .milliseconds(90))
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    func appendReply(_ message: WatchMessage, in conversation: String) {
        if let index = conversations[conversation, default: []].firstIndex(where: { $0.id == message.id }) {
            conversations[conversation]?[index] = message
        } else {
            conversations[conversation, default: []].append(message)
        }
        reread(conversation)
    }
    func approve(_ choice: String, in conversation: String) {
        guard let index = conversations[conversation]?.firstIndex(where: \.approval) else { return }
        conversations[conversation]?[index].approval = false
        conversations[conversation]?[index].text = "Demo decision: \(choice). Nothing was run."
        reread(conversation)
    }
    /// The demo keeps the answer on the watch: nothing is sent. A question takes one answer, one of its own.
    func answer(_ option: String, toQuestion messageID: String, in conversation: String) -> Bool {
        guard let index = conversations[conversation]?.firstIndex(where: { $0.id == messageID }),
              let question = conversations[conversation]?[index].question,
              !question.isAnswered, question.accepts(option) else { return false }
        conversations[conversation]?[index].question?.answer = option
        reread(conversation)
        return true
    }
    func markRead(_ botID: String) {
        guard let index = bots.firstIndex(where: { $0.id == botID }) else { return }
        bots[index].unread = 0
        bots[index].activity = (bots.map(\.activity).max() ?? 0) + 1
    }
    /// The demo "gateway" answers a second later, so Try Again on the DEBUG unreachable screens leads to the bots.
    var reconnectDelay: Duration = .seconds(1)
    func reconnect() async -> Bool {
        try? await Task.sleep(for: reconnectDelay)
        return true
    }

    // MARK: Bot menu: made-up favourites "from the iPhone" and each bot's chat settings, in memory.

    /// A model on the whole scale, one with fewer levels, one that can't turn thinking off, one that doesn't think.
    static let demoModels: [WatchModelChoice] = [
        .init(id: "claude-opus-5-5", name: "Opus 5.5", provider: "anthropic", providerName: "Anthropic"),
        .init(id: "claude-sonnet-5", name: "Sonnet 5", provider: "anthropic", providerName: "Anthropic",
              efforts: ["low", "medium", "high", "max"]),
        .init(id: "gpt-5.4", name: "GPT 5.4", provider: "openai", providerName: "OpenAI",
              efforts: ["minimal", "low", "medium", "high", "xhigh"], canTurnOff: false),
        .init(id: "deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", provider: "openrouter", providerName: "OpenRouter",
              efforts: [])
    ]
    var favoriteModels: [WatchModelChoice] { Self.demoModels }
    private var settings: [String: WatchChatSettings] = [
        "atlas": .init(model: DemoWatchConversationSource.demoModels[0], level: "medium"),
        "nova": .init(model: DemoWatchConversationSource.demoModels[2], level: "high"),
        "scout": .init(model: DemoWatchConversationSource.demoModels[1], level: "low")
    ]
    /// How long the demo "iPhone" takes to change a chat's model or level.
    var settingsDelay: Duration = .milliseconds(300)

    func chatSettings(for bot: String) -> WatchChatSettings? { settings[bot] }

    func applyChatSettings(_ next: WatchChatSettings, for bot: String) async throws -> WatchChatSettings {
        try? await Task.sleep(for: settingsDelay)
        settings[bot] = next
        return next
    }

    /// DEBUG `-WatchThinking <level>`: the level a demo bot's chat starts at.
    func setLevel(_ level: String, for bot: String) {
        guard var current = settings[bot] else { return }
        current.level = level
        settings[bot] = current
    }
}
