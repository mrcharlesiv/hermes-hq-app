import Foundation
import os
import WatchKit

/// The watch's own reads of the gateway the iPhone is using (`WatchHandoff.active`), over HTTP only (WatchLiveWire.swift
/// says why), and sends through the iPhone (`WatchRelay`). Bots and their Bot Chats come from the iPhone's roster; one
/// chat's messages are kept in memory while it is on screen (`WatchHistory`).
@MainActor final class LiveWatchConversationSource: WatchConversationSource {
    /// One request: the body and the HTTP status. Tests put a stub here.
    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, Int)

    private nonisolated static let asksLog = Logger(subsystem: "hermeshq.watch", category: "asks")

    private(set) var account: WatchAccount
    var environmentName: String { account.label }
    private(set) var bots: [WatchBot] = []

    let fetch: Fetch   // internal: also used by WatchLiveEvents.swift
    private let relay: any WatchRelay
    /// The id of the message being relayed, kept while its try ended without an answer, so the same words sent again are
    /// the same message to the iPhone (`WatchRelayLedger`), not a second one.
    private var relayIDs = WatchRelayIDs()
    var changed: @MainActor () -> Void = {}   // internal: WatchLiveEvents.swift
    private var failed: @MainActor (WatchFailure) -> Void = { _ in }

    private(set) var openConversation: String?   // internal reads: WatchLiveEvents.swift
    private(set) var history = WatchHistory()
    /// The Watch API v1 (`WatchLiveEvents.swift`): a streamed reply's bubbles, the gateway's capabilities, the switches.
    let stream = WatchLiveStreamState()
    /// Where chats are kept between visits (disk), and the last few of them in memory (`remembered`, newest last): a chat
    /// that was open before comes back at once, and the gateway's newest page is merged in quietly.
    private let cache: WatchChatCache?
    private var remembered: [(profile: String, snapshot: WatchChatSnapshot)] = []
    static let rememberedChats = 4
    /// Sent from the watch and not read back yet, and the watch's own notes ("Not sent…"); dropped with the chat.
    private var echoes: [WatchMessage] = []
    private var loadingOlder = false
    private var olderRead: Task<Void, Never>?
    var pageGate = WatchScrollGate.shared
    /// The last older page could not be read; Try Again (`loadOlder`) clears it.
    private var olderFailed = false
    /// The open chat's newest page could not be read; it is asked again until it is (`retryLoad`).
    private var loadFailed = false
    /// How a send with an id ended, when it did not reach the chat; read once (`takeFailure`).
    private var sendFailures: [String: WatchSendFailure] = [:]
    /// The one way a send with this id may go (it may have arrived already), and a note of the way a try takes.
    var pinnedRoads: [String: WatchSendRoad] = [:]
    var tookRoad: @MainActor (String, WatchSendRoad) -> Void = { _, _ in }
    private var retrier: Task<Void, Never>?
    /// The first wait before an unread chat is asked again; it doubles up to ten seconds.
    var loadRetry: Duration = .seconds(3)
    /// The bot's Bot Chat moved while open: what was on screen stays until the new conversation is read.
    private var previous: [WatchMessage] = []
    private var replying: Set<String> = []
    private var readBots: Set<String> = []
    private var refresher: Task<Void, Never>?
    /// The bot menu: each Bot Chat's model and level as last read or changed, by profile.
    private var chatSettingsRead: [String: WatchChatSettings] = [:]

    /// The open chat's questions and approvals from the Hermes HQ plugin (`WatchAsksWire`), oldest first.
    private var asks: [LiveAsk] = []
    private var observedAsks: [String: [LiveAsk]] = [:]
    private func attentionKey(_ profile: String) -> String { profile + "\u{1f}" + (roster(profile)?.session ?? "") }
    /// The id each chat answers `/watch/asks` under, by `attentionKey` (the bot and the id asked for), as first
    /// answered by this source (`WatchAsksWire.ownSession`). Only compared, never sent.
    private var ownSessions: [String: String] = [:]
    /// What became of the questions this watch showed, by chat (`attentionKey`), until the chat's history tells it.
    /// In memory only; nothing here is ever sent.
    private var outcomesByChat: [String: [WatchAskOutcome]] = [:]
    /// When a question of a chat was last answered or seen settled by this watch (`attentionKey`).
    private var questionSettledAt: [String: TimeInterval] = [:]
    private enum AsksOwner { case same, unknown, changed }
    private func asksOwner(_ body: Data, asked: String, key: String) -> AsksOwner {
        guard let own = WatchAsksWire.ownSession(body, asked: asked) else { return .unknown }
        if let known = ownSessions[key], known != own { ownSessions[key] = nil; return .changed }
        ownSessions[key] = own
        return .same
    }
    var handoverHint: String?
    var unreportedAsk = false
    /// False after the plugin said it has no such route (older than 0.9.112): no cards, as before, until the chat opens again.
    private var asksSupported = true
    /// The last read said a turn runs in the chat: read again every `askInterval`, not every `idleRefresh`.
    private var asksWorking = false
    /// The chat's first list since it opened is in: what arrives after it taps the wrist.
    private var asksRead = false
    /// A failed read must be retried even when an event stream is otherwise healthy.
    private var asksRefreshNeeded = true
    private var asksEpoch = 0
    private var asksFailures = 0
    private var asksRetryAt: ContinuousClock.Instant?
    private var asksRefused = false
    private var asksPoller: Task<Void, Never>?

    // Closed-chat discovery never touches the open chat's snapshot session, grant or confirmation state.
    private var rosterTask: Task<Void, Never>?
    private var rosterEpoch = 0
    private var rosterPending = false
    private var rosterReading = false
    private var schedules: [String: WatchAsksSchedule] = [:]

    func stopRosterAsks() {
        rosterTask?.cancel(); rosterTask = nil
        rosterEpoch &+= 1
        rosterPending = false; rosterReading = false
        schedules.removeAll()
        observedAsks.removeAll()
        rebuildBots()
    }

    private func startRosterAsks() {
        guard rosterTask == nil else { return }
        rosterTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.discover(hint: false)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func asksAttention() {
        guard isActive() else { return }
        if let openConversation { Task { await refreshAsks(openConversation) } }
        wakeRoster()
    }

    /// How long a refusal of the asks read is believed before the watch asks again by itself (`WatchAsksSchedule`).
    var rosterRefusalRetry: TimeInterval = WatchAsksSchedule.refusalRetry
    var asksRefusalRetry: Duration = .seconds(WatchAsksSchedule.refusalRetry)
    /// When the open chat's refused (or missing) asks route is asked about again.
    private var asksProbeAt: ContinuousClock.Instant?

    /// The app came to the front: whatever was refused is asked about once more now. A gateway that was updated, or
    /// an access that was given, shows its cards again without the person doing anything.
    private func retryRefusedAsks() {
        for profile in schedules.keys { schedules[profile]?.foreground() }
        if !asksSupported, openConversation != nil { reopenAsks() }
    }

    /// Believe the open chat's asks route again for one reading. The "unavailable" line stays until a reading comes back.
    private func reopenAsks() {
        asksSupported = true
        asksRefreshNeeded = true
        asksRetryAt = nil
        asksProbeAt = nil
    }

    private func wakeRoster() {
        guard rosterTask != nil else { return }
        let epoch = rosterEpoch
        Task { [weak self] in
            guard let self, epoch == self.rosterEpoch else { return }
            await self.discover(hint: true)
        }
    }

    private func discover(hint: Bool) async {
        guard isActive(), account.hasSession, !account.bearerExpired(), !account.overSSH else { return }
        guard !rosterReading else { if hint { rosterPending = true }; return }
        let epoch = rosterEpoch
        rosterReading = true
        defer { if epoch == rosterEpoch { rosterReading = false } }
        var forced = hint
        repeat {
            rosterPending = false
            for bot in account.bots {
                guard !Task.isCancelled, epoch == rosterEpoch, isActive() else { return }
                let profile = bot.profile
                guard profile != openConversation, let session = bot.session, !session.isEmpty,
                      schedules[profile, default: .init()].due(at: ProcessInfo.processInfo.systemUptime, hint: forced),
                      let request = account.request(WatchAsksWire.path, query: WatchAsksWire.query(session: session, bot: profile)) else { continue }
                let before = asksEpoch
                let answer = try? await fetch(request)
                guard !Task.isCancelled, epoch == rosterEpoch else { return }
                // A chat opened (and may already have closed) during the GET. Never overwrite its newer observations.
                guard before == asksEpoch, profile != openConversation, roster(profile)?.session == session else { continue }
                let now = ProcessInfo.processInfo.systemUptime
                let key = attentionKey(profile)
                if let status = answer?.1, status == 401 || status == 403 {
                    schedules[profile, default: .init()].refuse(at: now, retryAfter: rosterRefusalRetry)
                    if observedAsks.removeValue(forKey: key) != nil { rebuildBots(); changed() }
                    continue
                }
                switch answer.map({ WatchAsksWire.listing(status: $0.1, body: $0.0) }) ?? .unavailable {
                case .unsupported: schedules[profile, default: .init()].refuse(at: now, retryAfter: rosterRefusalRetry)
                case .asks(let rows, let working):
                    let owner = answer.map { asksOwner($0.0, asked: session, key: key) } ?? .unknown
                    guard owner == .same else {
                        // Another chat answers now: what the old one had waiting goes, the next read starts over.
                        if owner == .changed, observedAsks.removeValue(forKey: key) != nil { rebuildBots(); changed() }
                        schedules[profile, default: .init()].failed(at: now); continue
                    }
                    schedules[profile, default: .init()].succeeded(at: now, interval: working ? 3 : 8)
                    guard !rosterPending, (observedAsks[key] ?? []).map(\.ask) != rows else { continue }
                    observedAsks[key] = rows.map { LiveAsk(ask: $0) }
                    rebuildBots(); changed()
                default: schedules[profile, default: .init()].failed(at: now)
                }
            }
            forced = true
        } while rosterPending && epoch == rosterEpoch
    }

    /// The newest row of the open chat as the last quiet read had it, and its fingerprint (`WatchWire.signature`): a read
    /// that finds the same needs no parse and no redraw.
    /// The open chat came from what was kept (memory or disk): a failed refresh leaves it on screen.
    private var restoredFromCache = false
    var lastProbe: Data?   // internal: WatchLiveEvents.swift
    var lastSignature: Int?
    /// Which of the two "working" routes answered (0: `serve/working`, 1: `sessions/working`): the one that has no such
    /// route is not asked again while the chat stays open.
    private var workingRoute = 0
    /// When the open chat's turn state was last read from `/watch/asks` (it carries `working`).
    private var asksWorkingAt: ContinuousClock.Instant?

    var pollInterval: Duration = .milliseconds(1500)
    /// How often an open chat with nothing going on is looked at (its newest row only; the whole page when that changed).
    var idleRefresh: Duration = .seconds(15)
    /// How often the open chat is asked for questions and approvals while no turn runs in it.
    var asksIdle: Duration = .seconds(8)
    /// Whether the app is on screen. Nothing is asked in the background (no timer-driven read while the wrist is down).
    var isActive: @MainActor () -> Bool = { WKApplication.shared().applicationState == .active }
    /// The page's parse (JSON, `VisibleText`, cards), run off the main thread. Tests put a recorder here.
    var parsePage: @Sendable (Data) throws -> (page: WatchHistoryPage, signature: Int?) = { try WatchWire.read($0) }
    var replyTimeout: Duration = .seconds(600)
    /// How often a chat with a turn running is asked for its questions and approvals.
    var askInterval: Duration = .seconds(3)
    /// The wrist taps for questions and approvals (tests put a recorder here).
    var haptic: @MainActor (WatchAskHaptic) -> Void = { $0.play() }

    init(account: WatchAccount, relay: any WatchRelay, fetch: @escaping Fetch = LiveWatchConversationSource.network,
         cache: WatchChatCache? = nil) {
        self.account = account
        self.relay = relay
        self.fetch = fetch
        self.cache = cache
        rebuildBots()
    }

    /// The iPhone handed over its gateways again and this one is still the same (same id and address): the roster and the
    /// credentials are replaced where they stand. What is open, what is being answered and the questions read stay.
    func update(account fresh: WatchAccount) {
        let before = openConversation.flatMap { roster($0)?.session }
        let identityChanged = account.id != fresh.id || account.url != fresh.url || account.reviewBinding != fresh.reviewBinding
            || account.bearer != fresh.bearer || account.cookies != fresh.cookies || account.access != fresh.access
        // The id is the gateway's address and the signed-in name (`StoredAccount.key`).
        let otherReader = account.id != fresh.id || account.url != fresh.url
        let sourceChanged = identityChanged || account.overSSH != fresh.overSSH
        let rosterChanged = Set(account.bots.map { [$0.profile, $0.session ?? ""] }) != Set(fresh.bots.map { [$0.profile, $0.session ?? ""] })
        let restart = rosterTask != nil && (sourceChanged || rosterChanged)
        if sourceChanged || rosterChanged { stopRosterAsks() }
        if sourceChanged { ownSessions.removeAll(); outcomesByChat.removeAll() }
        account = fresh
        if restart { startRosterAsks() }
        rebuildBots()
        if fresh.bearerExpired() { failed(.signInExpired) }
        if let open = openConversation {
            let session = roster(open)?.session
            if otherReader {
                // Another gateway or person: nothing of the old one's stays.
                close(open, remember: false)
                self.open(open)
            } else if session != before, session != nil {
                follow(open)
            } else if identityChanged {
                restartReads(open)   // the same person signed in again: the chat stays as it is
            } else if sourceChanged || session != before {
                resetAsks()
                startAsks(open)
            }
        }
        changed()
    }

    /// The same bot's Bot Chat is another one now: it is read in place, over what is already on screen.
    private func follow(_ conversation: String) {
        if history.loaded { previous = (history.messages + echoes).filter(\.isCacheable) }
        history = WatchHistory()
        echoes = []
        if let snapshot = rememberedSnapshot(conversation) {
            history = WatchHistory(restoring: snapshot)
            restoredFromCache = true
            previous = []
        }
        restartReads(conversation)
    }

    /// Everything read or followed under the old sign-in or session stops; the chat is read again.
    private func restartReads(_ conversation: String) {
        stream.reset()
        replying.remove(conversation)
        olderRead?.cancel()
        olderRead = nil
        loadingOlder = false
        olderFailed = false
        stopRetrying()
        forgetProbe()
        workingRoute = 0
        resetAsks()
        startAsks(conversation)
        Task { await self.loadLatest(conversation, quiet: self.history.loaded, restoringFromDisk: !self.history.loaded) }
    }

    /// The screen still shows the conversation the bot had before; nothing is sent from it.
    func showsPrevious(_ conversation: String) -> Bool {
        conversation == openConversation && !history.loaded && !previous.isEmpty
    }

    private func stopRetrying() {
        loadFailed = false
        retrier?.cancel()
        retrier = nil
    }

    /// An unread chat is asked again by itself while it is open and on screen, so a returning connection fills it.
    private func retryLoad(_ conversation: String) {
        guard retrier == nil else { return }
        retrier = Task { [weak self] in
            var wait = self?.loadRetry ?? .seconds(3)
            while !Task.isCancelled {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self, self.openConversation == conversation, !self.history.loaded else { return }
                if self.isActive() { await self.loadLatest(conversation, quiet: true) }
                wait = min(wait * 2, .seconds(10))
            }
        }
    }

    /// The watch's own session: nothing cached or stored (the answers are read once and the credentials are set by hand),
    /// short timeouts, and a read that starts while the radio wakes waits for the network a few seconds instead of
    /// failing at once. No redirect is followed: cookies and tokens never reach another host (ShareSender's rule).
    nonisolated static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 25
        configuration.waitsForConnectivity = true
        configuration.httpMaximumConnectionsPerHost = 3
        return URLSession(configuration: configuration, delegate: NoRedirects.shared, delegateQueue: nil)
    }()

    nonisolated static let network: Fetch = { request in
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    /// The bots as the iPhone lists them, with the faces it sent.
    func rebuildBots() {
        let count = account.bots.count
        bots = account.bots.enumerated().map { index, bot in
            WatchBot(id: bot.profile, name: bot.name, avatar: WatchAvatar.remote(WatchFaces.expected(profile: bot.profile, gateway: account.id)),
                     unread: bot.unread && !readBots.contains(bot.profile) ? 1 : 0,
                     attention: bot.attention == true || !(observedAsks[attentionKey(bot.profile)] ?? []).isEmpty || (openConversation == bot.profile && (!asks.isEmpty || unreportedAsk || handoverHint != nil)), activity: count - index,
                     pendingApprovals: observedAsks[attentionKey(bot.profile)]?.count ?? 0,
                     sort: account.sortMode, pinned: bot.pinned ?? false, lastActive: bot.lastActive,
                     preview: bot.preview, section: bot.section)
        }
    }

    func roster(_ conversation: String) -> WatchRosterBot? { account.bots.first { $0.profile == conversation } }

    // MARK: Start, check

    func start(changed: @escaping @MainActor () -> Void, failed: @escaping @MainActor (WatchFailure) -> Void) {
        self.changed = changed
        self.failed = failed
        startRosterAsks()
        if account.bearerExpired() { failed(.signInExpired) }
    }

    func reconnect() async -> Bool {
        if account.bearerExpired() { failed(.signInExpired); return false }
        do {
            _ = try await get("/api/auth/me")
            return true
        } catch {
            failed(WatchWire.failure(error))
            return false
        }
    }

    private func get(_ path: String, query: [URLQueryItem] = []) async throws -> Data {
        guard let request = account.request(path, query: query) else { throw WatchFailure.signInExpired }
        let (data, status): (Data, Int)
        do { (data, status) = try await fetch(request) } catch { throw WatchWire.failure(error) }
        if let failure = WatchWire.failure(status: status, body: data) { throw failure }
        return data
    }

    // MARK: Chat

    func messages(in conversation: String) -> [WatchMessage] {
        guard conversation == openConversation else { return [] }
        let stale = asksWorkingAt.map { $0.duration(to: .now) > .seconds(30) } ?? true
        func shown(_ ask: LiveAsk) -> WatchMessage {
            var message = ask.message
            message.reviewStale = stale
            return message
        }
        // The iPhone's fresh word that something waits in this very chat (newer than the last question settled here).
        let hinted: TimeInterval? = roster(conversation).flatMap { bot in
            guard bot.attentionSession == bot.session, bot.attention == true, let at = bot.attentionObservedAt,
                  at > (questionSettledAt[attentionKey(conversation)] ?? 0) else { return nil }
            return at
        }
        // One card per question, whatever the watch knows of it: the stored call, the listed request, an answer given
        // here (`WatchQuestionCards`). Never two, and a settled one stays at its place in time. A stored question
        // without a stored answer waits unless the gateway says no turn runs and nothing says that something waits.
        let cards = WatchQuestionCards.project(
            stored: history.loaded ? history.messages : previous, tail: echoes + stream.messages,
            live: asks.filter { !$0.ask.isApproval }.map(shown), outcomes: outcomes(conversation),
            storedWaits: history.loaded && (hinted != nil || !(asksRead && asksSupported && !asksWorking)))
        // An approval is one card too (`WatchApprovalCards`): the listed request while it waits, and in the same place
        // what this watch knows became of it. Its outcome is its own request's, by id.
        let approvals = WatchApprovalCards.project(messages: cards.messages, live: asks.filter(\.ask.isApproval).map(shown),
                                                   outcomes: outcomes(conversation))
        var projected = approvals.waiting
        // A hint that something waits adds nothing beside a question's own card, and says nothing true before this
        // chat's history and its first reading of the list have come back (the history may hold the question, the
        // list its answers): no stub beside a question, not even for a moment. Beside an approval's own card the
        // iPhone's word that something waits is about that approval: it is not shown either. A hand-over row
        // (browser, device, vault) is another matter and stays.
        if cards.waiting.isEmpty, history.loaded || loadFailed, asksRead || !asksSupported || asksRefused || asksFailures > 0 {
            if unreportedAsk && asks.isEmpty { projected.append(WatchMessage(id: "attention-unreported", isUser: false, text: "Check on iPhone", reviewStale: true)) }
            if let hint = handoverHint { projected.append(WatchMessage(id: "attention-live", isUser: false, text: hint, reviewStale: true)) }
            if let at = hinted, approvals.waiting.isEmpty {
                projected.append(WatchMessage(id: "attention-phone", isUser: false,
                                              text: Date().timeIntervalSince1970 - at < 30 ? "Waiting for you" : "Check on iPhone",
                                              reviewStale: true))
            }
        }
        return approvals.messages + projected + cards.waiting
    }

    /// What became of the questions and approvals this watch showed in a chat (`WatchAskOutcome`).
    private func outcomes(_ conversation: String) -> [WatchAskOutcome] { outcomesByChat[attentionKey(conversation)] ?? [] }

    /// Notes what became of a question or an approval this watch showed.
    private func note(_ ask: WatchAsk, _ state: WatchAskOutcome.State, chat: String) {
        var list = outcomesByChat[chat] ?? []
        if let at = list.firstIndex(where: { $0.id == ask.id }) {
            list[at].state = state
        } else {
            // Where the card stands is read from the chat on screen: only that chat can note a new one.
            guard openConversation.map(attentionKey) == chat else { return }
            let last = (history.messages + echoes + stream.messages).last
            if case .approval(let command, _, _) = ask.kind {
                // An approval has no stored row of its own: the card stays after the message it followed.
                list.append(WatchAskOutcome(id: ask.id, question: ask.message().text, state: state, newest: history.newestRow,
                                            anchor: last?.id, approval: true, command: command,
                                            anchorWords: last?.text.trimmingCharacters(in: .whitespacesAndNewlines),
                                            after: asks.map(\.ask).prefix { $0.id != ask.id }.filter(\.isApproval).map(\.id)))
            } else {
                let words = ask.text.trimmingCharacters(in: .whitespacesAndNewlines)
                // The row the card stands on, when the history has it: the outcome is then that row's and no other's.
                let row = WatchQuestionCards.openRow(history.messages).flatMap { at -> String? in
                    let open = history.messages[at]
                    return open.asking == true && open.asked?.contains(where: { !$0.settled && WatchQuestionCards.fits(stored: $0.question, shown: words) }) == true ? open.id : nil
                }
                list.append(WatchAskOutcome(id: ask.id, question: ask.text, state: state, row: row, newest: history.newestRow,
                                            anchor: last?.id))
            }
        }
        outcomesByChat[chat] = Array(list.suffix(12))
        // The iPhone's older word that something waits here was about this request: it is not repeated after it.
        if state != .sending, state != .unknown { questionSettledAt[chat] = Date().timeIntervalSince1970 }
    }

    private func forget(_ id: String, chat: String) {
        outcomesByChat[chat]?.removeAll { $0.id == id }
    }

    /// A noted question stopped waiting and this watch does not know how.
    private func settle(_ id: String, chat: String) {
        guard let at = outcomesByChat[chat]?.firstIndex(where: { $0.id == id }) else { return }
        outcomesByChat[chat]?[at].state = .gone
        questionSettledAt[chat] = Date().timeIntervalSince1970
    }

    func nativeAnswerUnknown(_ grant: WatchNativeAskGrant) -> Bool {
        outcomesByChat[attentionKey(grant.bot)]?.contains { $0.id == grant.ask.id && $0.state == .unknown } == true
    }

    /// Outcomes the history now tells by itself are dropped: the stored answer is the one shown.
    private func pruneOutcomes(_ conversation: String) {
        let kept = outcomes(conversation)
        guard !kept.isEmpty, history.loaded else { return }
        let obsolete = WatchQuestionCards.project(stored: history.messages, outcomes: kept).obsolete
        if !obsolete.isEmpty { outcomesByChat[attentionKey(conversation)]?.removeAll { obsolete.contains($0.id) } }
    }

    func history(in conversation: String) -> WatchHistoryStatus {
        guard conversation == openConversation else { return .loading }
        guard history.loaded else { return loadFailed ? .unloaded : .loading }
        if history.capped { return .capped }
        if loadingOlder { return .loadingOlder }
        if olderFailed { return .olderFailed }
        return history.canLoadOlder ? .more : .complete
    }

    func open(_ conversation: String) {
        if let current = openConversation, current != conversation { close(current) }
        guard openConversation != conversation else { return }
        openConversation = conversation
        history = WatchHistory()
        previous = []
        stopRetrying()
        echoes = []
        stream.reset()
        forgetProbe()
        workingRoute = 0
        resetAsks()
        // A chat seen lately is on screen at once (memory now, disk a moment later); the gateway's newest page follows
        // and is merged in without a redraw of what did not change.
        restoredFromCache = false
        if let snapshot = rememberedSnapshot(conversation) { history = WatchHistory(restoring: snapshot); restoredFromCache = true }
        Task { await self.loadLatest(conversation, restoringFromDisk: !history.loaded) }
        refresher = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: self?.idleRefresh ?? .seconds(15))
                guard let self, !Task.isCancelled, self.openConversation == conversation else { return }
                if !self.replying.contains(conversation), self.isActive() { await self.loadLatest(conversation, quiet: true) }
            }
        }
        startAsks(conversation)
    }

    func close(_ conversation: String) { close(conversation, remember: true) }

    private func close(_ conversation: String, remember: Bool) {
        guard openConversation == conversation else { return }
        if remember, let snapshot = snapshot(conversation) { keep(snapshot) }
        openConversation = nil
        history = WatchHistory()
        previous = []
        stopRetrying()
        echoes = []
        stream.reset()
        olderRead?.cancel()
        olderRead = nil
        loadingOlder = false
        olderFailed = false
        forgetProbe()
        refresher?.cancel()
        refresher = nil
        resetAsks()
    }

    /// Back on screen: the open chat's questions and approvals are read at once (and its newest page).
    func resumed() {
        retryRefusedAsks()
        wakeRoster()
        guard let conversation = openConversation else { return }
        stream.paused = false   // a streamed reply opens its events again from the cursor
        Task {
            await self.refreshAsks(conversation)
            if !self.replying.contains(conversation) { await self.loadLatest(conversation, quiet: true) }
        }
    }

    private func forgetProbe() {
        lastProbe = nil
        lastSignature = nil
    }

    private func messagesPath(_ conversation: String) -> String? {
        roster(conversation)?.session.map { "/api/sessions/\(Self.pathPart($0))/messages" }
    }

    /// The page's parse, off the main thread (JSON, the chat's text rules, cards).
    private func parsed(_ data: Data) async throws -> (page: WatchHistoryPage, signature: Int?) {
        let parse = parsePage
        return try await Task.detached(priority: .userInitiated) { try parse(data) }.value
    }

    /// The chat's newest page (30 rows), whole.
    func fullPage(_ conversation: String) async throws -> (page: WatchHistoryPage, signature: Int?)? {
        guard let path = messagesPath(conversation) else { return nil }
        let data = try await get(path, query: WatchWire.messagesQuery(profile: conversation, offset: 0))
        return try await parsed(data)
    }

    private func latestPage(_ conversation: String) async throws -> WatchHistoryPage? {
        try await fullPage(conversation)?.page
    }

    private func loadLatest(_ conversation: String, quiet: Bool = false, restoringFromDisk: Bool = false) async {
        if restoringFromDisk { await restoreFromDisk(conversation) }
        let owner = account
        let session = roster(conversation)?.session
        // An answer for a sign-in or a session the chat has left is no answer.
        func current() -> Bool {
            openConversation == conversation && WatchAccount.sameLogin(account, owner) && roster(conversation)?.session == session
        }
        // No Bot Chat named right now: what is on screen waits for it.
        if session == nil, !previous.isEmpty { return }
        do {
            if quiet, history.loaded {
                try await refreshQuietly(conversation)
            } else {
                let read = try await fullPage(conversation)
                guard current() else { return }
                lastProbe = nil
                lastSignature = read?.signature
                take(read?.page, in: conversation)
            }
        } catch {
            guard current() else { return }
            if !history.loaded {
                loadFailed = true
                changed()
                retryLoad(conversation)
            }
            // A chat that is on screen from what was kept stays as it is when the gateway does not answer; only a
            // refused session is said.
            let failure = WatchWire.failure(error)
            if !quiet, !(restoredFromCache && failure != .signInExpired) { failed(failure) }
        }
    }

    /// A look at the open chat that costs one row while nothing changed: the newest row alone is read (`limit=1`); when it
    /// is the one already known (the same bytes, or the same fingerprint) nothing is parsed and nothing is redrawn, and
    /// only a different one brings the whole page.
    private func refreshQuietly(_ conversation: String) async throws {
        guard let path = messagesPath(conversation) else { return }
        let probe = try await get(path, query: WatchWire.messagesQuery(profile: conversation, offset: 0, limit: 1))
        guard openConversation == conversation, probe != lastProbe else { return }
        let signature = await Task.detached(priority: .userInitiated) { WatchWire.signature(probe) }.value
        guard openConversation == conversation else { return }
        if let signature, signature == lastSignature { lastProbe = probe; return }
        guard let read = try await fullPage(conversation), openConversation == conversation else { return }
        lastProbe = probe
        lastSignature = read.signature
        take(read.page, in: conversation)
    }

    func take(_ page: WatchHistoryPage?, in conversation: String) {
        guard openConversation == conversation else { return }
        var didChange: Bool
        if let page {
            didChange = history.takeLatest(page)
            let shown = Set(history.messages.suffix(12).filter(\.isUser).map { Self.key($0.text) })
            let before = echoes.count
            echoes.removeAll { $0.isUser && shown.contains(Self.key($0.text)) }
            if echoes.count != before { didChange = true }
        } else {
            didChange = history.takeLatest(WatchHistoryPage(messages: [], rows: 0, session: nil))   // no Bot Chat yet: empty
        }
        if history.loaded { previous = []; stopRetrying() }
        pruneOutcomes(conversation)
        guard didChange else { return }
        changed()
        keepSoon(conversation)
        // A newest page of tool steps and silent runs holds few bubbles: read further back until the screen has some.
        if history.wantsMore { loadOlder(in: conversation) }
    }

    // MARK: Kept chats (memory and disk)

    /// The chat as it stands, as `WatchChatSnapshot` keeps it (the newest bubbles, nothing live).
    private func snapshot(_ conversation: String) -> WatchChatSnapshot? {
        WatchChatSnapshot(history, gateway: account.id, profile: conversation, botSession: roster(conversation)?.session)
    }

    /// Into memory (the last `rememberedChats`, newest last) and, after a moment, onto the disk.
    private func keep(_ snapshot: WatchChatSnapshot) {
        remembered.removeAll { $0.profile == snapshot.profile }
        remembered.append((snapshot.profile, snapshot))
        if remembered.count > Self.rememberedChats { remembered.removeFirst(remembered.count - Self.rememberedChats) }
        if let cache { Task { await cache.save(snapshot) } }
    }

    /// While the chat is open and changes, what is kept follows (the cache writes at most once a second).
    private func keepSoon(_ conversation: String) {
        guard cache != nil, openConversation == conversation, let snapshot = snapshot(conversation) else { return }
        keep(snapshot)
    }

    /// The memory's copy of the chat, if it is still the same Bot Chat.
    private func rememberedSnapshot(_ conversation: String) -> WatchChatSnapshot? {
        guard let kept = remembered.first(where: { $0.profile == conversation })?.snapshot,
              kept.botSession == roster(conversation)?.session else { return nil }
        return kept
    }

    /// The disk's copy, when the chat is still open and has nothing yet (the gateway may have answered first).
    private func restoreFromDisk(_ conversation: String) async {
        guard let cache, let kept = await cache.load(gateway: account.id, profile: conversation),
              kept.botSession == roster(conversation)?.session, openConversation == conversation, !history.loaded else { return }
        history = WatchHistory(restoring: kept)
        restoredFromCache = true
        changed()
    }

    // MARK: Prefetch (the carousel rests on a bot, the list shows one with something unread)

    /// At least this long between two prefetches of one bot's chat.
    var prefetchGap: Duration = .seconds(60)
    /// Whether this is a good moment to spend the radio on a chat nobody asked for: not on a metered link, not in Low
    /// Power Mode (`WatchNetworkCost`). Tests put their own here.
    var allowsPrefetch: @MainActor () -> Bool = { WatchNetworkCost.shared.allowsPrefetch }
    /// Requests made for prefetching (tests).
    private(set) var prefetchRequests = 0
    /// Prefetches that ended, with a page or without (tests).
    private(set) var prefetchCompleted = 0
    private var prefetchedAt: [String: ContinuousClock.Instant] = [:]
    private var prefetchQueue: [String] = []
    private var prefetcher: Task<Void, Never>?
    static let prefetchQueueLimit = 3

    /// The bot's newest page is read into the kept chats, so its first open shows messages at once. One read at a time (the
    /// rest wait, at most three), a bot at most once per `prefetchGap`, only with the app on screen and a link that
    /// is not metered. The chat that is open is left alone.
    func prefetch(_ conversation: String) {
        guard conversation != openConversation, messagesPath(conversation) != nil, isActive(), allowsPrefetch(),
              !prefetchQueue.contains(conversation), prefetchQueue.count < Self.prefetchQueueLimit else { return }
        if let at = prefetchedAt[conversation], ContinuousClock.now - at < prefetchGap { return }
        prefetchQueue.append(conversation)
        guard prefetcher == nil else { return }
        prefetcher = Task { [weak self] in
            while let self, !Task.isCancelled, !self.prefetchQueue.isEmpty {
                await self.prefetchOne(self.prefetchQueue.removeFirst())
            }
            self?.prefetcher = nil
        }
    }

    private func prefetchOne(_ conversation: String) async {
        defer { prefetchCompleted += 1 }
        guard conversation != openConversation, isActive(), allowsPrefetch() else { return }
        if let at = prefetchedAt[conversation], ContinuousClock.now - at < prefetchGap { return }
        prefetchedAt[conversation] = .now
        prefetchRequests += 1
        guard let read = try? await fullPage(conversation), conversation != openConversation else { return }
        var kept = rememberedSnapshot(conversation).map(WatchHistory.init(restoring:)) ?? WatchHistory()
        kept.takeLatest(read.page)
        guard let snapshot = WatchChatSnapshot(kept, gateway: account.id, profile: conversation, botSession: roster(conversation)?.session)
        else { return }
        keep(snapshot)
    }

    func loadOlder(in conversation: String) {
        // Try Again on a chat that could not be read.
        if conversation == openConversation, !history.loaded, loadFailed {
            stopRetrying()
            changed()
            Task { await self.loadLatest(conversation) }
            return
        }
        guard conversation == openConversation, history.canLoadOlder, !loadingOlder,
              let session = roster(conversation)?.session else { return }
        loadingOlder = true
        olderFailed = false
        changed()
        olderRead = Task {
            defer {
                if !Task.isCancelled, self.openConversation == conversation {
                    self.loadingOlder = false
                    self.changed()
                }
            }
            // One older page, and more while it added too few bubbles to be worth the scroll (the offset counts stored
            // rows, so hidden ones move it but show nothing).
            var gained = 0
            var pages = 0
            while !Task.isCancelled, self.openConversation == conversation, self.history.canLoadOlder, pages < WatchHistory.fillPages,
                  gained < WatchHistory.minVisible {
                guard let data = try? await self.get("/api/sessions/\(Self.pathPart(session))/messages",
                                                     query: WatchWire.messagesQuery(profile: conversation, offset: self.history.rowsRead)),
                      let page = try? await self.parsed(data).page else {
                    // No answer or an unreadable one: say so at the top (Try Again asks once more).
                    if !Task.isCancelled, self.openConversation == conversation { self.olderFailed = true }
                    return
                }
                // watchOS ignores a corrective scrollTo during a drag. Wait before mutating history,
                // not just before notifying the view: other refreshes can also expose these messages.
                await WatchRichCache.shared.prepareOlder(page.messages)
                await self.pageGate.beforePrepend()
                guard !Task.isCancelled, self.openConversation == conversation, self.history.canLoadOlder,
                      self.roster(conversation)?.session == session else { return }
                let before = self.history.messages.count
                self.history.takeOlder(page)
                gained += max(0, self.history.messages.count - before)
                pages += 1
                self.changed()
            }
        }
    }

    func takeFailure(_ id: String) -> WatchSendFailure? { sendFailures.removeValue(forKey: id) }

    /// Whether the Bot Chat `session` holds the message with this id, or else these words after the stored row `after`;
    /// nil: it couldn't be read, or there is no row to count from and the words are there (they may be older).
    func holds(_ text: String, id: String, profile: String, session: String, after: Int?) async -> Bool? {
        guard let data = try? await get("/api/sessions/\(Self.pathPart(session))/messages",
                                        query: WatchWire.messagesQuery(profile: profile, offset: 0)) else { return nil }
        if WatchSubmission.stored(id, in: data) { return true }
        guard let page = try? await parsed(data).page else { return nil }
        // A row that names another id is another message; only rows without one (a gateway without ids) go by their words.
        let others = WatchSubmission.named(in: data)
        let same = page.messages.filter { $0.isUser && !others.contains($0.id) && Self.key($0.text) == Self.key(text) }
        guard !same.isEmpty else { return false }
        guard let after else { return nil }
        return same.contains { $0.id.hasPrefix("row-") && (Int($0.id.dropFirst(4)) ?? 0) > after }
    }

    /// The newest stored row of the open chat.
    func newestRow(_ conversation: String) -> Int? {
        conversation == openConversation && history.loaded ? history.newestRow : nil
    }

    func send(_ text: String, in conversation: String) {
        // Words for a chat that is no longer on screen are not drawn into the one that is.
        guard conversation == openConversation || openConversation == nil else { return }
        echoes.append(WatchMessage(id: "local-" + UUID().uuidString, isUser: true, text: text))
        changed()
    }

    /// Through the iPhone, then the chat is read every `pollInterval` until the bot's answer after this message is in
    /// and no turn is running. Each new answer text is yielded (whole, not word by word: HTTP has no stream).
    func reply(to text: String, in conversation: String) -> AsyncThrowingStream<String, Error> {
        reply(to: text, in: conversation, admittedAccount: account, admittedBot: roster(conversation), dispatched: { _ in })
    }

    /// Admission is immutable across the store task, pre-send reads, REST and the phone fallback.
    func reply(to text: String, in conversation: String, admittedAccount: WatchAccount,
               admittedBot: WatchRosterBot?, sendID: String? = nil, dispatched: @escaping @MainActor (Bool) -> Void) -> AsyncThrowingStream<String, Error> {
        let generation = stream.generation
        return AsyncThrowingStream { continuation in
            let task = Task { @MainActor in
                var didDispatch = false
                defer { if !didDispatch { dispatched(false) } }
                self.replying.insert(conversation)
                defer { if self.stream.generation == generation { self.replying.remove(conversation) } }
                guard self.stream.generation == generation, let bot = admittedBot, bot.session != nil,
                      WatchAccount.sameLogin(self.account, admittedAccount),
                      self.roster(conversation)?.session == bot.session else {
                    if let sendID { self.sendFailures[sendID] = .notSent(nil) }
                    continuation.finish(throwing: CancellationError()); return
                }
                var known = self.history.newestRow
                if known == nil { known = (try? await self.latestPage(conversation))?.rowIDs.max() }
                guard !Task.isCancelled, self.stream.generation == generation, WatchAccount.sameLogin(self.account, admittedAccount),
                      self.roster(conversation)?.session == bot.session,
                      !self.messages(in: conversation).contains(where: { $0.approval || $0.asksQuestion }) else {
                    if let sendID { self.sendFailures[sendID] = .notSent(nil) }
                    continuation.finish(throwing: CancellationError()); return
                }
                let baseline = known ?? 0
                guard let session = bot.session else { continuation.finish(); return }
                // The Watch API v1 (WatchLiveEvents.swift): a send over HTTP when the gateway takes it, and the answer
                // from its events. Where it can't, `start.sent` is false and everything below is as it always was.
                let pinned = sendID.flatMap { self.pinnedRoads[$0] }
                let start = await self.startOverWatchAPI(text: text, bot: bot, session: session, clientID: sendID,
                                                         posting: pinned != .phone)
                // It may already be at the gateway under this id: the iPhone does not know it and would send it again.
                if pinned == .gateway, !start.sent, !start.failed {
                    if let sendID { self.sendFailures[sendID] = .unknown }
                    continuation.finish(throwing: WatchSendError())
                    return
                }
                if start.failed {
                    if let sendID { self.sendFailures[sendID] = start.posted ? .unknown : .notSent(nil) }
                    if sendID == nil, self.openConversation == conversation {
                        self.echoes.append(WatchMessage(id: "note-" + UUID().uuidString, isUser: false, text: WatchSendError.words, note: true))
                        self.changed()
                    }
                    continuation.finish(throwing: WatchSendError())
                    return
                }
                do {
                    if !start.sent {
                        guard !Task.isCancelled, self.stream.generation == generation, WatchAccount.sameLogin(self.account, admittedAccount),
                              self.roster(conversation)?.session == bot.session else {
                            if let sendID { self.sendFailures[sendID] = .notSent(nil) }
                            throw CancellationError()
                        }
                        let id = sendID ?? self.relayIDs.id(for: text, in: conversation, now: Date())
                        if let sendID { self.tookRoad(sendID, .phone) }
                        try await self.relay.send(WatchRelayMessage(profile: bot.profile, name: bot.name, text: text,
                            gateway: admittedAccount.id, id: id, ownerBinding: admittedAccount.reviewBinding, session: bot.session))
                        self.relayIDs.settle(in: conversation)
                    }
                } catch is CancellationError {
                    // The person left (or the app did): nothing to say, and the id stays for a try with the same words.
                    continuation.finish(throwing: CancellationError())
                    return
                } catch {
                    // The iPhone's own answer (sent, or its refusal) ends the message; no answer (away, unconfirmed) keeps its id.
                    if case .refused = error as? WatchRelayError { self.relayIDs.settle(in: conversation) }
                    var words = (error as? WatchRelayError)?.message ?? WatchRelayError.phoneAway.message
                    // The iPhone sends only to its own current gateway: say which one to switch to, by its name.
                    if words == WatchRelayMessage.otherGateway { words = WatchRelayMessage.notSent(toGateway: self.account.label) }
                    if let sendID {
                        switch error as? WatchRelayError {
                        case .phoneAway: self.sendFailures[sendID] = .notSent(nil)
                        case .refused(let said) where said != WatchRelayMessage.unconfirmed: self.sendFailures[sendID] = .notSent(words)
                        default: self.sendFailures[sendID] = .unknown
                        }
                    }
                    if sendID == nil, self.openConversation == conversation {
                        self.echoes.append(WatchMessage(id: "note-" + UUID().uuidString, isUser: false, text: words, note: true))
                        self.changed()
                    }
                    continuation.finish(throwing: error)
                    return
                }
                // It went: said before anything else, also when another chat has been opened meanwhile.
                didDispatch = true
                dispatched(true)
                guard self.stream.generation == generation, !Task.isCancelled else {
                    continuation.finish(throwing: CancellationError()); return
                }
                let sentAt = ContinuousClock.now
                var watch = WatchReplyWatch(baseline: baseline)
                let deadline = ContinuousClock.now + self.replyTimeout
                if start.follows,
                   await self.followReply(conversation: conversation, bot: bot, start: start, baseline: baseline, deadline: deadline,
                                          continuation: continuation) == .finished { return }
                var misses = 0
                while ContinuousClock.now < deadline {
                    do {
                        try await Task.sleep(for: self.pollInterval)
                        guard self.stream.generation == generation, !Task.isCancelled else { throw CancellationError() }
                        guard self.isActive() else { continue }
                        let page: WatchHistoryPage
                        if self.openConversation == conversation, self.history.loaded {
                            // The chat is on screen: the cheap look (one row), the whole page only when it changed; the
                            // watch below reads the bubbles from what the chat holds.
                            try await self.refreshQuietly(conversation)
                            page = WatchHistoryPage(messages: self.history.messages, rows: 0, session: self.history.session,
                                                    rowIDs: [self.history.newestRow].compactMap { $0 })
                        } else {
                            guard let read = try await self.fullPage(conversation) else { break }
                            self.take(read.page, in: conversation)
                            page = read.page
                        }
                        let working = await self.working(bot, since: sentAt)
                        guard self.stream.generation == generation, !Task.isCancelled else { throw CancellationError() }
                        misses = 0
                        switch watch.step(page, working: working) {
                        case .waiting: break
                        case .text(let words): continuation.yield(words)
                        case .done(let words):
                            if let words { continuation.yield(words) }
                            continuation.finish()
                            // The turn ended: what it still waited on, if anything, is read at once.
                            Task { await self.refreshAsks(conversation) }
                            return
                        }
                    } catch is CancellationError {
                        continuation.finish(throwing: CancellationError())
                        return
                    } catch {
                        misses += 1
                        if misses >= 4 { continuation.finish(throwing: error); return }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A turn running in this bot's Bot Chat, from the Hermes HQ plugin's ledgers; nil when neither answers. The questions
    /// and approvals read already say it (`working`): when that read is newer than the send and not stale, it is used and
    /// nothing is asked. Otherwise one request: `serve/working`, and `sessions/working` only where the first has no route.
    private func working(_ bot: WatchRosterBot, since sent: ContinuousClock.Instant) async -> Bool? {
        if asksSupported, let at = asksWorkingAt, at >= sent, ContinuousClock.now - at < askInterval * 2 { return asksWorking }
        let ids = Set([bot.session].compactMap { $0 } + [history.session].compactMap { $0 })
        let routes = ["/api/plugins/hermes-hq-push/serve/working", "/api/plugins/hermes-hq-push/sessions/working"]
        while workingRoute < routes.count {
            do {
                let data = try await get(routes[workingRoute])
                return WatchWire.working(data, profile: bot.profile, sessions: ids)
            } catch WatchFailure.gateway(404) {
                workingRoute += 1
            } catch {
                return nil
            }
        }
        return nil
    }

    // MARK: Speech to Text (Hermes dictation)

    func transcribe(_ audio: Data, mime: String, in conversation: String) async throws -> String {
        try await transcribe(audio, mime: mime, in: conversation, admittedAccount: account)
    }

    func transcribe(_ audio: Data, mime: String, in conversation: String, admittedAccount: WatchAccount) async throws -> String {
        guard WatchAccount.sameLogin(account, admittedAccount) else { throw WatchDictationFailure.signInExpired }
        let body = try WatchSpeechWire.body(audio: audio, mime: mime)
        guard var request = admittedAccount.request(WatchSpeechWire.path, query: WatchSpeechWire.query(profile: conversation),
                                            method: "POST", body: body) else { throw WatchDictationFailure.signInExpired }
        request.timeoutInterval = WatchSpeechWire.timeout
        let (data, status): (Data, Int)
        do { (data, status) = try await fetch(request) } catch { throw WatchDictationFailure.unreachable }
        return try WatchSpeechWire.transcript(data, status: status)
    }

    func speechToTextEnabled(in conversation: String) async -> Bool? {
        guard let data = try? await get(WatchSpeechWire.configPath, query: WatchSpeechWire.query(profile: conversation)) else { return nil }
        return WatchSpeechWire.speechToTextEnabled(config: data)
    }

    // MARK: Bot menu

    /// The models starred on the iPhone for this gateway.
    var favoriteModels: [WatchModelChoice] { account.models ?? [] }

    func chatSettings(for bot: String) -> WatchChatSettings? { chatSettingsRead[bot] }

    /// Read over HTTP: the chat's stored model and level (`GET /api/sessions/{id}`), the bot's own level when the
    /// chat never set one (`GET /api/config`). Only when that fails is the iPhone asked (it opens the chat).
    func loadChatSettings(for bot: String) async {
        guard let roster = roster(bot) else { return }
        var read: WatchChatSettings?
        if let session = roster.session, !session.isEmpty,
           let data = try? await get(WatchSettingsWire.sessionPath(session), query: WatchSpeechWire.query(profile: bot)),
           let stored = WatchSettingsWire.session(data) {
            var level = stored.level
            if level == nil, let config = try? await get(WatchSettingsWire.configPath, query: WatchSpeechWire.query(profile: bot)) {
                level = WatchSettingsWire.level(config: config)
            }
            read = WatchRelaySettingsState(model: stored.model, provider: stored.provider, reasoning: level ?? "")
                .settings(favorites: favoriteModels)
        } else if let state = try? await relay.settings(WatchRelaySettings(profile: bot, name: roster.name, gateway: account.id)) {
            read = state.settings(favorites: favoriteModels)
        }
        guard let read else { return }
        chatSettingsRead[bot] = read
        changed()
    }

    /// Changed through the iPhone, as its chat's model menu changes them: the gateway takes a chat's model and level
    /// only over its WebSocket (`config.set`, `session.mutate`), which a watch app can't open (TN3135).
    func applyChatSettings(_ settings: WatchChatSettings, for bot: String) async throws -> WatchChatSettings {
        guard let roster = roster(bot) else { throw WatchSettingsFailure.phoneAway }
        let before = chatSettingsRead[bot]
        let model = settings.model.flatMap { $0 == before?.model ? nil : $0 }
        let level = settings.levels.isEmpty || settings.level == before?.level && model == nil ? nil : settings.level
        guard model != nil || level != nil else { return before ?? settings }
        let state: WatchRelaySettingsState
        do {
            state = try await relay.settings(WatchRelaySettings(profile: bot, name: roster.name, model: model?.id,
                                                                provider: model?.provider, reasoning: level, gateway: account.id))
        } catch let failure as WatchSettingsFailure where failure == .unconfirmed {
            // The change may have been made: what the chat has now is read again, and the menu shows that.
            await loadChatSettings(for: bot)
            throw failure
        }
        var after = state.settings(favorites: favoriteModels)
        if state.reasoning.isEmpty { after.level = settings.level }
        chatSettingsRead[bot] = after
        changed()
        return after
    }

    func appendReply(_ message: WatchMessage, in conversation: String) {}   // the reply is read back from the gateway

    func markRead(_ botID: String) {
        readBots.insert(botID)
        rebuildBots()
    }

    // MARK: Questions and approvals (the Hermes HQ plugin's `/watch/asks`, 0.9.112)

    /// Legacy approval adapter: review-only until an exact paired authority grant exists.
    func approve(_ choice: String, in conversation: String) {
        // Shared prompts lack a displayed generation and exact owner grant. Never write via the legacy path.
        Self.asksLog.notice("source=shared_prompt write=blocked reason=unbound_approval")
    }

    /// This route is read-only. Missing generation / authority binding cannot be repaired by choosing a newer card.
    func answer(_ option: String, toQuestion messageID: String, in conversation: String) -> Bool {
        Self.asksLog.notice("source=shared_prompt write=blocked reason=unbound_question")
        return false
    }

    private var nativeSnapshotSession: String?
    private var usedNativeAsks: Set<String> = []
    private var settledNativeIncarnations: Set<String> = []
    private var nativeSourceGeneration = 0
    private var nativeAdmissionActive = true
    private var asksRefreshingEpoch: Int?
    private var asksRefreshPending = false
    private(set) var requestRevision = 0
    private func resetAsks() {
        asksEpoch += 1
        nativeSnapshotSession = nil
        usedNativeAsks = []
        settledNativeIncarnations = []
        asksRefreshingEpoch = nil
        asksRefreshPending = false
        requestRevision += 1
        asksPoller?.cancel()
        asksPoller = nil
        asks = openConversation.flatMap { observedAsks[attentionKey($0)] } ?? []
        handoverHint = nil
        unreportedAsk = false
        asksSupported = true
        asksWorking = false
        asksWorkingAt = nil
        asksRead = false
        asksRefreshNeeded = true
        asksFailures = 0
        asksRetryAt = nil
        asksRefused = false
        asksProbeAt = nil
    }

    /// Healthy streams carry asks; gaps and failed snapshots need reconciliation even while streaming.
    private func startAsks(_ conversation: String) {
        asksPoller?.cancel()
        asksPoller = Task { [weak self] in
            var wait: Duration = .zero
            while !Task.isCancelled {
                if wait > .zero { try? await Task.sleep(for: wait) }
                guard let self, !Task.isCancelled, self.openConversation == conversation else { return }
                if !self.asksSupported {
                    // A refusal or a missing route is believed for a few minutes only, then asked about once more.
                    guard let at = self.asksProbeAt else { return }
                    if ContinuousClock.now < at { wait = min(.seconds(5), max(.milliseconds(50), at - .now)); continue }
                    self.reopenAsks()
                }
                if self.isActive(), !self.stream.asksFollowEvents || self.asksRefreshNeeded {
                    await self.refreshAsks(conversation)
                }
                wait = self.asksRefreshNeeded ? max(self.askInterval, self.asksRetryAt.map { max(.zero, $0 - .now) } ?? .zero)
                    : self.stream.asksFollowEvents ? self.asksIdle
                    : self.asksWorking || self.replying.contains(conversation) ? self.askInterval : self.asksIdle
            }
        }
    }

    private func asksRequest(_ path: String, conversation: String, method: String = "GET", body: Data? = nil) -> URLRequest? {
        guard let bot = roster(conversation), let session = bot.session ?? history.session, !session.isEmpty else { return nil }
        return account.request(path, query: WatchAsksWire.query(session: session, bot: bot.profile), method: method, body: body)
    }

    /// Pure retry schedule, shared by timer, event and resume-triggered reconciliation.
    nonisolated static func asksRetryDelay(failures: Int, interval: Duration) -> Duration {
        min(.seconds(60), interval * (1 << min(max(failures - 1, 0), 5)))
    }

    func refreshAsks(_ conversation: String) async {
        guard asksSupported, openConversation == conversation else { return }
        let epoch = asksEpoch
        if asksRefreshingEpoch == epoch {
            asksRefreshPending = true
            return
        }
        if let asksRetryAt, ContinuousClock.now < asksRetryAt { return }
        asksRefreshingEpoch = epoch
        defer { if asksRefreshingEpoch == epoch { asksRefreshingEpoch = nil } }
        repeat {
            asksRefreshPending = false
            await readAsks(conversation, epoch: epoch)
        } while asksEpoch == epoch && asksRefreshPending && asksSupported && openConversation == conversation && !Task.isCancelled
    }

    private func readAsks(_ conversation: String, epoch: Int) async {
        guard asksRetryAt.map({ ContinuousClock.now >= $0 }) ?? true,
              let request = asksRequest(WatchAsksWire.path, conversation: conversation) else { return }
        let owner = account
        let session = roster(conversation)?.session
        // Answers whose fate was unknown, and questions the gateway called gone, before this reading left: only such a
        // reading can say that they did not arrive, or that the question waits after all.
        let lostBefore = Set(outcomes(conversation).filter { $0.state == .unknown || $0.state == .gone }.map(\.id))
        let listing: WatchAsksWire.Listing
        var listed200: Data?
        if let answer = try? await fetch(request) {
            if answer.1 == 200 { listed200 = answer.0 }
            Self.asksLog.notice("source=shared_prompt \(WatchAsksWire.discovery(status: answer.1, body: answer.0), privacy: .public)")
            listing = WatchAsksWire.listing(status: answer.1, body: answer.0)
            if !(200..<300).contains(answer.1) {
                Self.asksLog.error("watch/asks answered \(answer.1, privacy: .public)")
            }
        } else {
            Self.asksLog.notice("source=shared_prompt hidden=transport_failure")
            listing = .unavailable
        }
        guard openConversation == conversation, asksEpoch == epoch, WatchAccount.sameLogin(account, owner),
              roster(conversation)?.session == session, !Task.isCancelled else {
            Self.asksLog.notice("source=shared_prompt hidden=stale_callback")
            return
        }
        var bound = false
        if let listed200, let session {
            switch asksOwner(listed200, asked: session, key: attentionKey(conversation)) {
            case .same: bound = true
            case .unknown: break
            case .changed:
                // Nothing read or granted for the old chat stays; the chat is read again from the start.
                observedAsks[attentionKey(conversation)] = nil
                resetAsks()
                startAsks(conversation)
                rebuildBots()
                changed()
                return
            }
        }
        nativeSnapshotSession = bound ? session : nil
        switch listing {
        case .unavailable:
            Self.asksLog.notice("source=shared_prompt hidden=unavailable coverage=partial")
            asksWorkingAt = nil
            changed()
            asksRefreshNeeded = true
            asksFailures = min(asksFailures + 1, 6)
            asksRetryAt = .now + Self.asksRetryDelay(failures: asksFailures, interval: askInterval)
            asksRefreshPending = false
        case .refused:
            asksRefused = true
            asksSupported = false
            asksProbeAt = .now + asksRefusalRetry
            asksRefreshNeeded = false
            asksWorking = false
            if !asks.isEmpty { asks = []; requestRevision += 1 }
            changed()
        case .unsupported:
            asksRefreshNeeded = false
            asksSupported = false
            asksProbeAt = .now + asksRefusalRetry
            asksWorking = false
            asksWorkingAt = nil
            changed() // Absence of coverage cannot settle an observed wait.
        case .asks(let fresh, let working):
            // Discard a superseded read before inferring any settlement from its omissions.
            guard !asksRefreshPending else { return }
            // The gateway answers again (it was updated, or access was given back): the "unavailable" line goes.
            if asksRefused { asksRefused = false; changed() }
            asksFailures = 0
            asksRetryAt = nil
            asksRefreshNeeded = false
            // Only a complete, same-session HTTP snapshot can settle a displayed incarnation by omission.
            if nativeSnapshotSession == session {
                let listed = Set(fresh.map(\.id))
                let chat = attentionKey(conversation)
                for old in asks where old.ask.source == "watch_asks" && !listed.contains(old.ask.id) {
                    settledNativeIncarnations.insert(old.incarnation)
                    // A question or an approval is no longer listed and this watch did not hear why (answered or
                    // decided elsewhere, timed out, the turn stopped, the gateway restarted): its card says "No
                    // longer waiting", never "Answered" or what was decided, until something tells. One reading is
                    // not final: listed again, it waits again.
                    // An answer of this watch that is on its way or confirmed keeps its own line.
                    switch outcomes(conversation).first(where: { $0.id == old.ask.id })?.state {
                    case .sending, .answered, .elsewhere: break
                    default: note(old.ask, .gone, chat: chat)
                    }
                }
                // Still listed by a reading that left after an answer's fate was unknown: it did not arrive. The
                // question waits again and the person may answer it again on the same card (the gateway takes an
                // exact repeat of an answer that did arrive as that answer, and refuses another one with 409).
                // No longer listed: it stopped waiting, by this answer or not; the history says which.
                // Listed again after one reading left it out, or after the gateway called it gone: it waits again.
                for known in outcomes(conversation) {
                    if known.state == .unknown, !listed.contains(known.id) { settle(known.id, chat: chat) }
                    else if known.state == .unknown || known.state == .gone, listed.contains(known.id), lostBefore.contains(known.id) {
                        forget(known.id, chat: chat)
                        usedNativeAsks.remove(known.id)
                    }
                }
            }
            asksWorking = working
            asksWorkingAt = .now
            take(fresh)
            rebuildBots()
            changed()
        }
    }

    /// Read-only shared prompts. Omissions revoke the local presentation, without claiming who answered them.
    private func take(_ fresh: [WatchAsk]) {
        let listed = Set(fresh.map(\.id))
        var next = asks.filter { listed.contains($0.ask.id) }
        var arrived = false
        for ask in fresh {
            if let index = next.firstIndex(where: { $0.ask.id == ask.id }) {
                if next[index].ask != ask { next[index] = LiveAsk(ask: ask) }
            } else {
                next.append(LiveAsk(ask: ask))
                arrived = true
            }
        }
        let first = !asksRead
        asksRead = true
        guard next != asks else { return }
        asks = next
        if let profile = openConversation { observedAsks[attentionKey(profile)] = next }
        rebuildBots()
        requestRevision += 1
        if arrived && !first { haptic(.arrived) }
        changed()
    }

    // MARK: Bound native decisions. The legacy adapters above remain blocked.

    func activateNativeAnswers() {
        nativeSourceGeneration &+= 1
        nativeAdmissionActive = true
    }

    /// Synchronous retirement: an old source retained across an await cannot dispatch for its former store.
    func invalidateNativeAnswers() {
        nativeSourceGeneration &+= 1
        nativeAdmissionActive = false
        nativeSnapshotSession = nil
        requestRevision += 1
        changed()
    }

    func nativeAskGrant(for message: WatchMessage, in bot: String) -> WatchNativeAskGrant? {
        guard nativeAdmissionActive, openConversation == bot, let session = roster(bot)?.session, nativeSnapshotSession == session,
              account.reviewBinding != nil, !account.overSSH,
              let at = asksWorkingAt, at.duration(to: .now) < .seconds(30),
              let current = asks.first(where: { $0.incarnation == message.askIncarnation }),
              current.ask.source == "watch_asks", !current.ask.edit, current.ask.generation == nil, current.ask.id == message.askID,
              // This pinned POST accepts only {answer|choice}; a future revision-bearing wire needs an expected-revision contract.
              current.message.text == message.text, current.ask.id.range(of: "^[A-Za-z0-9._:-]{1,128}$", options: .regularExpression) != nil,
              !usedNativeAsks.contains(current.ask.id),
              // What the watch may answer at all, and with what, is one rule beside the wire (`WatchAskReply.swift`).
              current.ask.limit == nil, !current.ask.isApproval || !current.ask.decisions.isEmpty else { return nil }
        return WatchNativeAskGrant(source: ObjectIdentifier(self), owner: account, bot: bot, session: session,
                                   epoch: asksEpoch, sourceGeneration: nativeSourceGeneration, incarnation: current.incarnation, ask: current.ask)
    }

    func nativeAskWasConsumed(_ grant: WatchNativeAskGrant) -> Bool {
        nativeOwnerIsCurrent(grant) && usedNativeAsks.contains(grant.ask.id)
    }

    /// The next question of the card `grant` answered one question of (`batch`), once the gateway lists it. Bound like
    /// every other grant: same login, chat and reading; a question for the iPhone gives nil.
    func nextNativeAsk(after grant: WatchNativeAskGrant) -> (WatchMessage, WatchNativeAskGrant)? {
        guard nativeOwnerIsCurrent(grant), let step = grant.ask.batch, step.hasMore,
              let request = WatchAskBatch.request(of: grant.ask.id),
              let next = asks.first(where: { $0.ask.id != grant.ask.id && !$0.ask.isApproval
                  && WatchAskBatch.request(of: $0.ask.id) == request && ($0.ask.batch?.index ?? 0) > step.index }),
              let granted = nativeAskGrant(for: next.message, in: grant.bot) else { return nil }
        return (next.message, granted)
    }

    private func nativeOwnerIsCurrent(_ grant: WatchNativeAskGrant) -> Bool {
        nativeAdmissionActive && grant.sourceGeneration == nativeSourceGeneration
            && grant.source == ObjectIdentifier(self) && grant.epoch == asksEpoch && openConversation == grant.bot
            && WatchAccount.sameLogin(account, grant.owner) && roster(grant.bot)?.session == grant.session
    }

    func nativeAskState(_ grant: WatchNativeAskGrant) -> WatchNativeAskState {
        guard nativeOwnerIsCurrent(grant) else { return .changed }
        if settledNativeIncarnations.contains(grant.incarnation) { return .settled }
        if asks.contains(where: { $0.incarnation == grant.incarnation && $0.ask == grant.ask }) {
            return nativeSnapshotSession == grant.session && asksWorkingAt.map { $0.duration(to: .now) < .seconds(30) } == true
                ? .pending : .unavailable
        }
        return usedNativeAsks.contains(grant.ask.id) ? .unavailable : .changed
    }

    private func nativeAskIsCurrent(_ grant: WatchNativeAskGrant) -> Bool {
        nativeAskState(grant) == .pending && !Task.isCancelled
    }

    /// Uncached capability read, before controls are enabled and again immediately before dispatch.
    func authorizeNativeAsk(_ grant: WatchNativeAskGrant) async -> Bool {
        await nativeCapability(grant) == true
    }

    /// true: this gateway answers such requests now; false: it said it does not; nil: no reading arrived.
    private func nativeCapability(_ grant: WatchNativeAskGrant) async -> Bool? {
        guard nativeAskIsCurrent(grant), let request = grant.owner.request(WatchEventsWire.capabilitiesPath,
                   query: [URLQueryItem(name: "bot", value: grant.bot)]) else { return false }
        guard let answer = try? await fetch(request) else { return nil }
        switch WatchEventsWire.capabilities(status: answer.1, body: answer.0) {
        case .supported(let caps):
            guard nativeAskIsCurrent(grant) else { return false }
            return caps.authority && (grant.ask.isApproval ? caps.approvals : caps.questions)
        // A gateway error or no usable body is no reading; a refusal of this login (401, 403) is an answer.
        case .unavailable: return answer.1 == 401 || answer.1 == 403 ? false : nil
        default: return false
        }
    }

    /// The buttons' words (a listed choice, or a decision's receipt name). Own words and several picks have their
    /// own typed replies and can never arrive through this door.
    func answerNativeAsk(_ grant: WatchNativeAskGrant, answer: String) async -> WatchNativeAskResult {
        let reply: WatchAskReply
        if grant.ask.isApproval {
            guard let choice = WatchApprovalChoice(receiptName: answer) else { return .unavailable }
            reply = .decision(choice)
        } else { reply = .option(answer) }
        return await answerNativeAsk(grant, reply: reply)
    }

    func answerNativeAsk(_ grant: WatchNativeAskGrant, reply: WatchAskReply) async -> WatchNativeAskResult {
        if nativeAskState(grant) == .settled { return .settledElsewhere }
        guard nativeAskIsCurrent(grant), !usedNativeAsks.contains(grant.ask.id),
              let body = reply.body(for: grant.ask) else { return .unavailable }
        // Consume before the first suspension. Unknown delivery and errors never cause an automatic retry.
        usedNativeAsks.insert(grant.ask.id)
        let capable = await nativeCapability(grant)
        guard capable == true, nativeAskIsCurrent(grant) else {
            if nativeAskState(grant) == .settled { return .settledElsewhere }
            // Nothing left the watch. Only when no reading arrived at all may the person try this same request again;
            // it is still listed under the same incarnation, and nothing here tries again by itself.
            if capable == nil, nativeOwnerIsCurrent(grant), !Task.isCancelled,
               asks.contains(where: { $0.incarnation == grant.incarnation && $0.ask == grant.ask }) {
                usedNativeAsks.remove(grant.ask.id)
                haptic(.failed)
                return .notSent
            }
            return .unavailable
        }
        // No suspension between this source-generation check and dispatch.
        guard nativeOwnerIsCurrent(grant), !Task.isCancelled,
              let data = try? JSONSerialization.data(withJSONObject: body),
              let request = grant.owner.request(WatchAsksWire.path + "/" + Self.pathPart(grant.ask.id),
                  query: WatchAsksWire.query(session: grant.session, bot: grant.bot), method: "POST", body: data) else { return .unavailable }
        // The question's card says the answer is on its way. Nothing is shown as chosen before the gateway confirms it.
        let chat = attentionKey(grant.bot)
        note(grant.ask, .sending, chat: chat)
        changed()
        guard let result = try? await fetch(request), nativeOwnerIsCurrent(grant), !Task.isCancelled else {
            // It left the watch and nothing clear came back: the card says so and the next reading settles it.
            note(grant.ask, .unknown, chat: chat)
            changed()
            return .unavailable
        }
        let object = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]
        let outcome: WatchNativeAskResult
        if result.1 == 200, object?["ok"] as? Bool == true, object?["status"] as? String == "resolved",
           object?["id"] as? String == grant.ask.id,
           object?["kind"] as? String == (grant.ask.isApproval ? "approval" : "question") {
            outcome = .answered
            note(grant.ask, .answered(reply.words(for: grant.ask) ?? ""), chat: chat)
        } else if (result.1 == 409 && object?["error"] as? String == "already_answered")
                    || (result.1 == 410 && object?["error"] as? String == "ask_gone") {
            outcome = .settledElsewhere
            settledNativeIncarnations.insert(grant.incarnation)
            // "Answered" only on the gateway's word that it was; a question that is gone may have timed out.
            note(grant.ask, result.1 == 409 ? .elsewhere : .gone, chat: chat)
        } else if [400, 403, 413, 422].contains(result.1), object?["ok"] as? Bool == false, object?["error"] is String {
            // The plugin's own clear no (invalid_params, invalid_choice, wrong_kind, command_too_long…): nothing was
            // done. The request keeps waiting; this watch never sends for it again.
            forget(grant.ask.id, chat: chat)
            changed()
            haptic(.failed)
            return .refused
        } else {
            note(grant.ask, .unknown, chat: chat)
            changed()
            return .unavailable
        }
        asks.removeAll { $0.incarnation == grant.incarnation }
        observedAsks[attentionKey(grant.bot)] = asks
        requestRevision += 1
        rebuildBots()
        changed()
        haptic(outcome == .answered ? .sent : .failed)
        // A card with more questions lists the next one now: read it at once, so it can follow on the same screen.
        if outcome == .answered, grant.ask.batch?.hasMore == true, let open = openConversation {
            asksRefreshNeeded = true
            Task { await refreshAsks(open) }
        }
        return outcome
    }

    private static func key(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A session id as one path segment.
    static func pathPart(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
    }
}

/// Follows the chat after a send: the first person's row newer than `baseline` is the message, the bot's newest row
/// after it is the answer so far. Done once an answer is in and no turn runs; without the plugin's ledger, once the
/// answer has stayed the same for two reads.
nonisolated struct WatchReplyWatch: Sendable {
    enum Step: Equatable, Sendable { case waiting, text(String), done(String?) }

    let baseline: Int
    private var shown: String?
    private var unchanged = 0
    private var sawWorking = false
    private var rawTip: Int?

    init(baseline: Int) { self.baseline = baseline }

    mutating func step(_ page: WatchHistoryPage, working: Bool?) -> Step {
        if working == true { sawWorking = true }
        let newer = page.messages.filter { (WatchHistory.row($0.id) ?? 0) > baseline }
        guard let sent = newer.firstIndex(where: \.isUser) else { return .waiting }
        let answer = newer[(sent + 1)...].last { !$0.isUser && !$0.approval && $0.question == nil && !$0.note }?.text
        let tip = page.rowIDs.max() ?? newer.compactMap { WatchHistory.row($0.id) }.max()
        let sentID = WatchHistory.row(newer[sent].id) ?? baseline
        let advanced = (tip ?? baseline) > sentID
        let fresh = answer != shown
        unchanged = fresh || tip != rawTip ? 0 : unchanged + 1
        rawTip = tip
        shown = answer
        // A silent/hidden-only terminal turn has no bubble to wait for. Raw progress and a
        // subsequent idle state settle it; an early idle read before admission must not.
        if working == false, sawWorking || advanced || answer != nil { return .done(fresh ? answer : nil) }
        if working == nil, advanced, unchanged >= 2 { return .done(fresh ? answer : nil) }
        return fresh ? answer.map(Step.text) ?? .waiting : .waiting
    }
}

nonisolated private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

/// A read-only shared prompt and its observed incarnation. A new generation or changed semantics revokes sheets.
nonisolated private struct LiveAsk: Equatable {
    var ask: WatchAsk
    let incarnation = UUID().uuidString

    var message: WatchMessage {
        var message = ask.message()
        message.askGeneration = ask.generation
        message.askIncarnation = incarnation
        return message
    }
}

/// The wrist taps of the live questions and approvals: one came in, an answer was taken, one wasn't.
enum WatchAskHaptic: Equatable, Sendable {
    case arrived, sent, failed

    @MainActor func play() {
        let type: WKHapticType = switch self {
        case .arrived: .notification
        case .sent: .success
        case .failed: .failure
        }
        WKInterfaceDevice.current().play(type)
    }
}
