import Observation
import WatchKit

extension WatchAccount {
    /// Roster/preview updates are not a new login, nor are the new cookies or token of a renewed one: the iPhone's binding
    /// names the sign-in and stays when it is renewed. Without a binding only the same credentials are the same login.
    nonisolated static func sameLogin(_ a: Self?, _ b: Self?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.id == b.id && a.url == b.url && a.reviewBinding == b.reviewBinding && a.overSSH == b.overSSH
            && a.behindAccess == b.behindAccess && (a.reviewBinding != nil || (a.bearer == b.bearer && a.cookies == b.cookies))
    }
}

@MainActor @Observable final class WatchStore {
    private(set) var source: any WatchConversationSource
    private(set) var revision = 0 { didSet { reconcileOrder() } }
    /// The first screen: the bots list, or a notice in its place.
    private(set) var appState: WatchAppState
    private(set) var chatStates: [String: WatchChatState] = [:]
    var working: Set<String> { Set(chatStates.filter { $0.value.isBusy }.keys) }

    func state(in conversation: String) -> WatchChatState {
        _ = revision
        if let state = chatStates[conversation], state.isBusy { return state }
        let messages = source.messages(in: conversation)
        if messages.contains(where: \.approval) { return .awaitingApproval }
        return messages.contains(where: \.asksQuestion) ? .awaitingAnswer : .idle
    }
    private var replies: [String: Task<Void, Never>] = [:]
    /// The source for a gateway the iPhone handed over (tests put a stub gateway behind it).
    private let live: (WatchAccount) -> any WatchConversationSource
    private var asksSources: [String: LiveWatchConversationSource] = [:]

    private func pooled(_ account: WatchAccount) -> any WatchConversationSource {
        if let source = asksSources[account.id], source.account.url == account.url {
            source.update(account: account)
            return source
        }
        asksSources.removeValue(forKey: account.id)?.stopRosterAsks()
        let next = live(account)
        if let source = next as? LiveWatchConversationSource { asksSources[account.id] = source }
        return next
    }

    /// Only gateways whose bots are shown are polled; removing a gateway synchronously invalidates its reads.
    private func reconcileAskSources() {
        let visible = isAllGateways ? handoff?.accounts ?? [] : selectedGateway.map { [$0] } ?? []
        let readable = visible.filter { $0.reachesWatch && $0.hasSession && $0.knowsRoster(phoneCurrent: $0.id == handoff?.active?.id) }
        let keep = Set(readable.map(\.id))
        for id in Array(asksSources.keys) where !keep.contains(id) {
            asksSources.removeValue(forKey: id)?.stopRosterAsks()
        }
        for account in readable where account.id != readingGateway?.id {
            guard let next = pooled(account) as? LiveWatchConversationSource, next !== source else { continue }
            next.invalidateNativeAnswers()
            next.start(changed: { [weak self, weak next] in
                guard let self, let next, self.asksSources[account.id] === next else { return }
                self.revision += 1
            }, failed: { _ in })
        }
    }

    /// Which dictation the chat's microphone uses (the iPhone's setting, or the pick in the watch's Settings).
    private(set) var dictationChoice: WatchDictationChoice
    private let defaults: UserDefaults
    /// What the iPhone last handed over, and which of its gateways the watch is on (`WatchGatewayChoice`).
    private(set) var handoff: WatchHandoff?
    private(set) var gatewayChoice: WatchGatewayChoice
    /// The watch's own switches (Settings): Inline Approvals, Inline Questions, Auto-Send After Silence.
    private(set) var local: WatchLocalSettings
    /// Settings › Chat scrolling: which transcript a chat opens with (`WatchChatScrolling`).
    private(set) var chatScrolling: WatchChatScrolling
    /// All Gateways Together: the iPhone's switch until the person flips the watch's own (`WatchAllGatewaysChoice`).
    private(set) var allChoice: WatchAllGatewaysChoice
    /// Bots of the combined carousel that were opened here (`WatchAllGateways.id`), so their unread badge stays gone.
    private var readInAll: Set<String> = []
    /// When this watch last saw something happen with a bot (a message it sent, an answer it read), seconds since 1970 by
    /// `WatchAllGateways.id`. It moves a bot up in Recent Activity only while newer than what the iPhone sent.
    private var localActivity: [String: Double] = [:]
    private let now: () -> Date
    /// The order on screen (row ids). It follows `idealBots` only while the carousel stands and no chat is open, so a
    /// bot never moves under a finger or under the one in the middle (`reconcileOrder`).
    @ObservationIgnored private var shownOrder: [String]?
    private var carouselIsMoving = false
    private var openChats: Set<String> = []
    /// What was typed or dictated and has not reached its chat (`WatchOutbox`).
    private var outbox: WatchOutbox
    private var openedReaders: [String: Reader] = [:]
    /// Rises when an open chat belongs to another gateway or person than the one now read: the screen goes to the list.
    private(set) var abandonedChats = 0
    /// The picture of a bot on a gateway for the combined carousel (the demo draws bundled ones).
    private let faces: (WatchAccount, WatchRosterBot) -> WatchAvatar?

    init(source: any WatchConversationSource = DemoWatchConversationSource(), appState: WatchAppState = .bots,
         defaults: UserDefaults = .standard, handoff: WatchHandoff? = nil, now: @escaping () -> Date = Date.init,
         live: @escaping (WatchAccount) -> any WatchConversationSource = { LiveWatchConversationSource(account: $0, relay: PhoneRelay(), cache: .shared) },
         faces: @escaping (WatchAccount, WatchRosterBot) -> WatchAvatar? = {
             WatchAvatar.remote(WatchFaces.expected(profile: $1.profile, gateway: $0.id))
         }) {
        self.source = source
        self.appState = appState
        self.defaults = defaults
        self.dictationChoice = WatchDictationChoice.load(defaults)
        self.gatewayChoice = WatchGatewayChoice.load(defaults)
        self.handoff = handoff
        self.local = WatchLocalSettings.load(defaults)
        self.chatScrolling = WatchChatScrolling.load(defaults)
        self.outbox = WatchOutbox.load(defaults)
        self.live = live
        self.faces = faces
        self.now = now
        self.allChoice = WatchAllGatewaysChoice.load(defaults)
        if let handoff {
            gatewayChoice.phoneSent(current: handoff.active?.id)
            allChoice.phoneSent(handoff.allGateways)
        }
        watch(source)
    }

    #if DEBUG
    /// The integer after a DEBUG launch flag, if any.
    static func intArgument(_ flag: String, _ arguments: [String]) -> Int? {
        arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? Int(arguments[$0 + 1]) : nil }
    }
    #endif

    /// The store a launch starts with. The watch has no sign-in of its own: until the iPhone hands a gateway over,
    /// there is none, and the notice says where to add one. DEBUG `-WatchDemoScreen` runs the demo fixtures instead.
    static func launch(arguments: [String] = ProcessInfo.processInfo.arguments) -> WatchStore {
        #if DEBUG
        WatchPerfMonitor.startIfAsked(arguments)
        WatchPerfMonitor.extra = {
            let cache = WatchRichCache.shared
            return "cache=\(cache.count) cacheChars=\(cache.characters) parses=\(cache.parses)"
        }
        if let screen = WatchDemoScreen(arguments: arguments) {
            let demo = screen.longHistory.map(DemoWatchConversationSource.init(longHistory:))
                ?? (screen == .heavy && Self.intArgument("-WatchDemoPaged", arguments) != nil
                    ? DemoWatchConversationSource(heavyPaged: Self.intArgument("-WatchDemoPaged", arguments) ?? 30)
                    : screen == .heavy ? DemoWatchConversationSource(heavy: true)
                    : screen.isRich ? DemoWatchConversationSource(rich: true) : DemoWatchConversationSource(asking: screen.asksQuestion))
            // DEBUG compact, made-up transcript for matching bubble/material screenshots on both watch sizes.
            if screen == .question, arguments.contains("-WatchBubbleSample") {
                demo.conversations["scout"] = [
                    WatchMessage(id: "sample-user", isUser: true, text: "Plan a walk."),
                    WatchMessage(id: "sample-bot", isUser: false, text: "Try the short loop."),
                    WatchMessage(id: "sample-note", isUser: false, text: "Map checked.", note: true),
                    WatchMessage(id: "sample-question", isUser: false, text: "Which trail?",
                                 question: WatchQuestion(options: ["Short loop", "Ridge path"]))
                ]
            }
            demo.beforePrepend = { rows in
                await WatchRichCache.shared.prepareOlder(rows)
                await WatchScrollGate.shared.beforePrepend()
            }
            // Exercise the indicator against measured, very different heights without a network (`thread`: the chat
            // under the thread, for the crown after Back).
            if screen == .chat || screen == .thread, arguments.contains("-WatchMixedHistory") {
                let rows = WatchDemoRich.chat + WatchDemoHeavy.chat(count: 2)
                demo.conversations["atlas"] = (0..<(Self.intArgument("-WatchMixedHistory", arguments) ?? 160)).map { index in
                    let row = rows[index % rows.count]
                    return WatchMessage(id: "mixed-\(index)", isUser: row.isUser, text: row.text,
                                        attachments: index.isMultiple(of: 12) ? [.image("Trail preview")] : [], cards: row.cards)
                }
            }
            // DEBUG `-WatchDemoBots N`: a roster of N bots (baseline measurements).
            if let count = Self.intArgument("-WatchDemoBots", arguments) { demo.fillRoster(count) }
            if screen == .historyLoading { demo.pageDelay = .seconds(3600) }
            if screen == .historyStart { demo.pageDelay = .seconds(3) }
            if screen == .historyError { demo.failingPages = 1 }
            if let level = WatchDemoScreen.thinking(arguments) { demo.setLevel(level, for: "atlas") }
            // DEBUG `-WatchDemoGroups`: made-up sections for the bots list's Group By.
            // `-WatchDemoGroups pinned` also pins two of them.
            if let flag = arguments.firstIndex(of: "-WatchDemoGroups") {
                demo.fileInSections(pinned: arguments.indices.contains(flag + 1) && arguments[flag + 1] == "pinned")
            }
            // The demo's own defaults, as if the iPhone had said Hermes (its simulated recording and countdown);
            // `-WatchDictation device` stands for an iPhone that dictates on the device.
            let defaults = UserDefaults(suiteName: "WatchDemo") ?? .standard
            if !arguments.contains("-WatchDemoRelaunch") { defaults.removePersistentDomain(forName: "WatchDemo") }
            var choice = WatchDictationChoice()
            choice.phoneSent(WatchDemoScreen.dictation(arguments) ?? .hermes)
            choice.save(defaults)
            // DEBUG `-WatchInline approvals,questions` and `-WatchAutoSend off`: the switches as a person set them.
            var local = WatchLocalSettings()
            if let flag = arguments.firstIndex(of: "-WatchInline"), arguments.indices.contains(flag + 1) {
                let kinds = arguments[flag + 1].split(separator: ",")
                local.approvals = kinds.contains("approvals")
                local.questions = kinds.contains("questions")
            }
            if let flag = arguments.firstIndex(of: "-WatchAutoSend"), arguments.indices.contains(flag + 1) {
                local.autoSend = arguments[flag + 1] != "off"
            }
            // DEBUG `-WatchBotsView list|carousel`: the Bots View setting as a person set it.
            if let flag = arguments.firstIndex(of: "-WatchBotsView"), arguments.indices.contains(flag + 1),
               let view = WatchBotsView(rawValue: arguments[flag + 1]) { local.botsView = view }
            // DEBUG `-WatchGroupBy sections|none`: Settings › Group By as a person set it.
            if let flag = arguments.firstIndex(of: "-WatchGroupBy"), arguments.indices.contains(flag + 1),
               let group = WatchGroupBy(rawValue: arguments[flag + 1]) { local.groupBy = group }
            local.save(defaults)
            // DEBUG `-WatchChatScrolling standard|light`: Settings › Chat scrolling as a person set it.
            if let flag = arguments.firstIndex(of: "-WatchChatScrolling"), arguments.indices.contains(flag + 1),
               let mode = WatchChatScrolling(rawValue: arguments[flag + 1]) { mode.save(defaults) }
            if screen.isGatewayDemo { return WatchDemoGateways.store(screen: screen, defaults: defaults) }
            if screen.isLiveAsks { return WatchDemoLiveAsks.store(defaults: defaults) }
            if screen.isChatOpens { return WatchDemoChatOpens.store(screen: screen, defaults: defaults) }
            return WatchStore(source: demo, appState: screen.appState, defaults: defaults)
        }
        #endif
        let link = WatchLink.shared
        let store = WatchStore(source: NoGatewayWatchConversationSource(), appState: .launch(gateways: []))
        #if DEBUG
        // `-WatchChatCache clear`: start with no chat kept (measurements).
        if let index = arguments.firstIndex(of: "-WatchChatCache"), arguments.indices.contains(index + 1), arguments[index + 1] == "clear" {
            Task { await WatchChatCache.shared.removeAll() }
        }
        WatchNetworkCost.shared.start()
        if let index = arguments.firstIndex(of: "-WatchPrefetch"), arguments.indices.contains(index + 1), arguments[index + 1] == "off" {
            WatchNetworkCost.shared.forcedOff = true
        }
        // Tests and screenshots against a local fixture gateway: `-WatchHandoff <base64 WatchHandoff JSON>`.
        if let index = arguments.firstIndex(of: "-WatchHandoff"), arguments.indices.contains(index + 1),
           let data = Data(base64Encoded: arguments[index + 1]), let handoff = WatchHandoff.decode(data) {
            store.take(handoff)
            return store
        }
        #endif
        link.onHandoff = { [weak store] in store?.take($0) }
        store.askPhone = { await link.askForHandoffNow() }
        store.phoneReachable = { link.phoneReachable }
        link.onReachability = { [weak store] in store?.phoneReachabilityChanged() }
        link.vault.removeEarlier()
        link.onAsksAttention = { [weak store] in store?.asksAttention() }
        link.onFace = { [weak store] in store?.facesChanged($0) }
        let saved = link.vault.load()
        // No gateway handed over (or none with a session): no chat is kept.
        if saved == nil { Task { await WatchChatCache.shared.removeAll() } }
        WatchNetworkCost.shared.start()
        store.take(saved)
        link.start()
        return store
    }

    /// The iPhone's gateways changed (or the watch started with the last ones it sent): its current gateway is used.
    var dictation: WatchDictationSource { dictationChoice.effective }

    /// The recorder for Hermes dictation in this chat: the demo simulates it; a gateway transcribes a real take.
    func dictationEngine(for conversation: String, autoSend: Bool = true) -> any WatchDictationEngine {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-WatchVoiceCapSwitch") { return WatchDemoCappedEngine() }
        if let failing = FailingDemoDictationEngine.from(ProcessInfo.processInfo.arguments) { return failing }
        #endif
        if source is DemoWatchConversationSource { return DemoWatchDictationEngine(autoSend: autoSend) }
        #if DEBUG
        // No microphone in the outbox demo: made-up words, the app's own path after them.
        if ProcessInfo.processInfo.arguments.contains("opensOutbox") { return DemoWatchDictationEngine(autoSend: autoSend) }
        #endif
        let source = source
        let owner = voiceOwner(in: conversation)
        let login = (source as? LiveWatchConversationSource)?.account
        return RecordingWatchDictationEngine(
            transcribe: { [weak self] audio, mime in
                // A new session does not lose the take: the words come back, and sending them is bound to `owner` again.
                guard let now = self?.voiceOwner(in: conversation), now.source == owner.source,
                      WatchAccount.sameLogin(now.account, owner.account) else { throw WatchDictationFailure.signInExpired }
                if let live = source as? LiveWatchConversationSource {
                    guard let login, WatchAccount.sameLogin(live.account, login) else { throw WatchDictationFailure.signInExpired }
                    return try await live.transcribe(audio, mime: mime, in: conversation, admittedAccount: login)
                }
                return try await source.transcribe(audio, mime: mime, in: conversation)
            },
            speechToTextEnabled: { await source.speechToTextEnabled(in: conversation) })
    }

    /// Picked in the watch's Settings: wins until the iPhone's setting changes.
    func chooseDictation(_ value: WatchDictationSource) {
        dictationChoice.choose(value)
        dictationChoice.save(defaults)
    }

    /// The Settings switches; each is kept on the watch at once.
    func setInlineApprovals(_ on: Bool) { local.approvals = on; local.save(defaults) }
    func setInlineQuestions(_ on: Bool) { local.questions = on; local.save(defaults) }
    func setAutoSend(_ on: Bool) { local.autoSend = on; local.save(defaults) }
    /// Settings › Chat scrolling: the transcript a chat opens with from now on (an open chat keeps its own).
    func setChatScrolling(_ mode: WatchChatScrolling) { chatScrolling = mode; mode.save(defaults) }
    /// Settings › Bots View: the carousel or the list; the bots screen follows at once.
    func setBotsView(_ view: WatchBotsView) { local.botsView = view; local.save(defaults) }
    /// Settings › Group By (shown with the list only): this watch's own choice from now on.
    func setGroupBy(_ groupBy: WatchGroupBy) { local.groupBy = groupBy; local.save(defaults) }
    /// What the list does: the watch's own choice, else the iPhone's, else None.
    var groupBy: WatchGroupBy { WatchGroupBy.effective(local: local.groupBy, phone: handoff?.groupBy) }

    func take(_ handoff: WatchHandoff?) {
        self.handoff = handoff
        if let handoff {
            dictationChoice.phoneSent(handoff.dictation)
            dictationChoice.save(defaults)
            // The iPhone's current gateway changing is a real change: the watch follows it (v2/docs/watch.md).
            gatewayChoice.phoneSent(current: handoff.active?.id)
            gatewayChoice.save(defaults)
            allChoice.phoneSent(handoff.allGateways)
            allChoice.save(defaults)
            // Signed out of a gateway: its unsent words go with it.
            if handoff.accountsUnread != true {
                editOutbox { box in box.keep { item in handoff.accounts.contains { $0.id == item.gateway && $0.url == item.url } } }
            }
        }
        useSelectedGateway()
        reconcileOrder()
    }

    // MARK: All Gateways Together

    /// The mode is in effect: the switch is on and there are two gateways the watch can use to combine.
    var isAllGateways: Bool { allChoice.effective && WatchAllGateways.isAvailable(handoff) }
    /// The Settings switch and the list's first row exist only with two gateways.
    var offersAllGateways: Bool { WatchAllGateways.isAvailable(handoff) }

    /// The switch in Settings, or the list's "All Gateways" row.
    func setAllGateways(_ on: Bool) {
        guard on != allChoice.effective else { return }
        allChoice.choose(on)
        allChoice.save(defaults)
        useSelectedGateway()
    }

    /// The combined carousel, in the iPhone's order of gateways.
    private var allBots: [WatchBot] {
        guard let handoff else { return [] }
        return WatchAllGateways.bots(handoff, read: readInAll, activity: localActivity, avatar: faces).map { bot in
            var bot = bot
            if let gateway = bot.gateway {
                bot.pendingApprovals = asksSources[gateway]?.bots.first { $0.id == bot.conversation }?.pendingApprovals ?? 0
            }
            return bot
        }
    }

    /// A bot tapped in the combined carousel on another gateway than the one being read: that gateway's own source
    /// takes over, as when it is picked in the list, but the mode stays on.
    func focus(_ bot: WatchBot) {
        guard isAllGateways, let id = WatchAllGateways.gatewayToOpen(bot, current: selectedGateway?.id),
              let handoff, let account = handoff.accounts.first(where: { $0.id == id }), account.reachesWatch else { return }
        gatewayChoice.choose(id, in: handoff)
        gatewayChoice.save(defaults)
        useSelectedGateway()
    }

    /// Changes only when the live request projection changes, not on transcript streaming ticks.
    var requestRevision: Int {
        let _ = revision
        return (source as? LiveWatchConversationSource)?.requestRevision ?? 0
    }
    /// Identity of the source actually reading this chat, not a selection that may have fallen back in All Gateways.
    var readingGateway: WatchAccount? { (source as? LiveWatchConversationSource)?.account }

    /// The watch's selection, before any read-source fallback.
    var selectedGateway: WatchAccount? { handoff.flatMap { gatewayChoice.selected(in: $0) } }

    /// The arrow beside the name and the list behind it: only with more than one gateway to choose from.
    var showsGatewaySwitcher: Bool { WatchGateways.showsSwitcher(handoff) }

    var gatewayRows: [WatchGatewayRow] {
        guard let handoff else { return [] }
        return WatchGateways.rows(handoff, selected: selectedGateway?.id, allActive: offersAllGateways ? isAllGateways : nil)
    }

    /// A row of the gateway list: "All Gateways" turns the mode on; a gateway turns it off and is read from now on.
    func pickGatewayRow(_ id: String) {
        if id == WatchAllGateways.rowID { setAllGateways(true); return }
        selectGateway(id)
    }

    /// Picked in the gateway list. The other gateway's own session reads it from now on, and nothing of the last one
    /// stays: running replies stop, chats and chat states are cleared, errors are the new gateway's.
    func selectGateway(_ id: String) {
        guard let handoff, let account = handoff.accounts.first(where: { $0.id == id }), account.reachesWatch else { return }
        // A gateway picked in the list is that gateway alone: the combined list goes away (as on the iPhone).
        let wasAll = isAllGateways
        if allChoice.effective { allChoice.choose(false); allChoice.save(defaults) }
        guard account.id != selectedGateway?.id else {
            if wasAll { useSelectedGateway() }
            return
        }
        gatewayChoice.choose(id, in: handoff)
        gatewayChoice.save(defaults)
        useSelectedGateway()
    }

    private func useSelectedGateway() {
        defer { reconcileAskSources() }
        retryPhase = .idle
        // In the combined list the bots show whichever gateway is being read: one the watch can't read from doesn't
        // blank the carousel while another has bots.
        if isAllGateways, let handoff, let account = allReadable(handoff) {
            if !updateInPlace(account) { replace(pooled(account), state: .bots) }
            return
        }
        guard let handoff, let account = selectedGateway else {
            replace(NoGatewayWatchConversationSource(), state: .noGateway)
            return
        }
        guard !account.overSSH else {
            replace(NoGatewayWatchConversationSource(), state: .sshOnly)
            return
        }
        guard account.reachesWatch else {
            replace(NoGatewayWatchConversationSource(), state: .accessOnly)
            return
        }
        guard account.hasSession else {
            replace(NoGatewayWatchConversationSource(), state: signInState)
            return
        }
        guard account.knowsRoster(phoneCurrent: account.id == handoff.active?.id) else {
            replace(NoGatewayWatchConversationSource(), state: .rosterMissing)
            return
        }
        if !updateInPlace(account) { replace(pooled(account), state: .bots) }
    }

    /// The same gateway as the one being read (its id and address), the bots list on screen: the handoff's roster and
    /// credentials go into the source where it stands. Chats open, replies on their way and questions on screen stay as
    /// they are (the iPhone hands over again whenever a bot says something). False: another gateway or a notice on
    /// screen, which `replace` starts afresh.
    private func updateInPlace(_ account: WatchAccount) -> Bool {
        guard appState == .bots, let live = source as? LiveWatchConversationSource,
              live.account.id == account.id, live.account.url == account.url else { return false }
        live.update(account: account)
        revision += 1
        return true
    }

    /// The gateway read in the mode: the one picked or the iPhone's current one if the watch can use it, else the
    /// first one in the combined list that it can.
    private func allReadable(_ handoff: WatchHandoff) -> WatchAccount? {
        func ok(_ account: WatchAccount) -> Bool { account.reachesWatch && account.hasSession }
        if let selected = selectedGateway, ok(selected) { return selected }
        return WatchAllGateways.ordered(handoff).first(where: ok)
    }

    private var outboxReaderEpoch: UInt = 0
    private var outboxLooks: Set<String> = []

    private func replace(_ next: any WatchConversationSource, state: WatchAppState) {
        outboxReaderEpoch &+= 1
        if let outgoing = source as? LiveWatchConversationSource {
            outgoing.invalidateNativeAnswers()
            if let open = outgoing.openConversation { outgoing.close(open) }
        }
        replies.values.forEach { $0.cancel() }
        replies = [:]
        chatStates = [:]
        source = next
        appState = state
        revision += 1
        watch(next)
        // A chat on screen that the new reader still serves is opened on it; another gateway's or person's is left.
        for conversation in openChats where !ownerChanged(in: conversation) { next.open(conversation) }
        if state == .bots, openChats.contains(where: ownerChanged(in:)) { abandonedChats += 1 }
    }

    private func watch(_ source: any WatchConversationSource) {
        (source as? LiveWatchConversationSource)?.activateNativeAnswers()
        let epoch = outboxReaderEpoch
        (source as? LiveWatchConversationSource)?.refreshedChat = { [weak self, weak source] conversation, session, data in
            guard let self, let source, source === self.source, epoch == self.outboxReaderEpoch,
                  self.openChats.contains(conversation), !self.ownerChanged(in: conversation) else { return }
            // Reuse this refresh's bytes, never start an outbox polling loop or an extra history read.
            let matches = self.outbox.items.filter {
                $0.profile == conversation && $0.session == session && self.readsChat(of: $0) &&
                ($0.state == .unknown || $0.maybeSent == true) && $0.state != .sending &&
                !self.outboxLooks.contains($0.id) && WatchSubmission.stored($0.id, in: data)
            }
            self.editOutbox { box in for item in matches { box.remove(item.id) } }
        }
        source.start(changed: { [weak self, weak source] in
            guard let self, let source, source === self.source || self.asksSources.values.contains(where: { $0 === source }) else { return }
            self.revision += 1
        }, failed: { [weak self, weak source] failure in
            guard let self, let source, source === self.source else { return }
            self.failed(failure)
        })
    }

    /// One face's file arrived: only the views that show it read it again. A bot's address is already where the file
    /// lands (`WatchFaces.expected`), so the list is rebuilt only for a bot that stood on another file of that name (an
    /// older flat one) and now gets the gateway's own.
    private func facesChanged(_ face: URL) {
        WatchAvatarImages.shared.invalidate(face)
        guard let live = source as? LiveWatchConversationSource else { return }
        let moves = live.bots.contains { bot in
            guard case .remote(let url)? = bot.avatar else { return false }
            return url != face && url.lastPathComponent == face.lastPathComponent
        }
        if moves { live.rebuildBots(); revision += 1 }
    }

    /// The gateway can't be used: no answer (the unreachable screens) or the session is over (refresh on iPhone).
    func failed(_ failure: WatchFailure) {
        switch failure {
        case .signInExpired:
            (source as? LiveWatchConversationSource)?.invalidateNativeAnswers()
            appState = signInState
        // An open chat says it itself and asks again; the whole screen is not taken from it.
        case .unreachable where !openChats.isEmpty: break
        case .unreachable: gatewayDidNotAnswer(host: (source as? LiveWatchConversationSource)?.account.host)
        case .gateway, .unreadable: break
        }
    }

    /// The gateway's name beside the clock; a notice screen has no source of its own, so the chosen gateway names it.
    var environmentName: String {
        #if DEBUG
        // -WatchGatewayName <text>: a long name for the header's ellipsis and overlap checks.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-WatchGatewayName"), i + 1 < args.count { return args[i + 1] }
        #endif
        if isAllGateways { return WatchAllGateways.shortTitle }
        let name = source.environmentName
        return name.isEmpty ? selectedGateway?.label ?? "" : name
    }

    /// Whether the iPhone can be asked right now; tests put their own.
    @ObservationIgnored var phoneReachable: @MainActor () -> Bool = { true }
    private var signInState: WatchAppState { phoneReachable() ? .signInExpired : .signInExpiredPhoneAway }

    /// The iPhone came back or left: the words about an expired sign-in follow (`WatchRootView` then asks it to renew).
    func phoneReachabilityChanged() {
        guard appState.needsSignIn, appState != signInState else { return }
        appState = signInState
    }

    /// Try Again on an unreachable screen or on "Signed Out".
    private(set) var retryPhase: WatchRetryPhase = .idle
    /// Asks the iPhone for its sign-in now (`WatchLink.askForHandoffNow`): a changed one reaches `take` before this
    /// returns. Does nothing without an iPhone (demo, tests).
    @ObservationIgnored var askPhone: @MainActor () async -> Void = {}

    /// A read of the chosen gateway (the roster at launch or on refresh) got no answer: the bots list gives way to
    /// the unreachable screen. A tailnet host gets the words about the iPhone. Not for a single chat's failure.
    func gatewayDidNotAnswer(host: String?) {
        appState = .noAnswer(from: host)
    }

    /// Ask the gateway again. While it's asking, a second tap does nothing; an answer brings the bots back, no answer
    /// leaves the screen as it was. Signed out, the iPhone is asked first; nothing here runs without a tap.
    func tryAgain() {
        let signedOut = appState.needsSignIn
        guard signedOut || appState.isUnreachable, retryPhase == .idle else { return }
        retryPhase = .trying
        Task { [weak self] in
            guard let self else { return }
            let asked = self.source
            // A changed sign-in reaches `take`, which starts the gateway afresh.
            if signedOut { await self.askPhone() }
            // Another gateway was picked, or a new sign-in came: that one's screen is not this tap's to change.
            guard asked === self.source else { return }
            // The same sign-in (the iPhone is away, or has no other): the gateway is asked once whether it takes it now.
            let answered = await asked.reconnect()
            guard asked === self.source else { return }
            self.retryPhase = .idle
            if answered, self.appState.isUnreachable || self.appState.needsSignIn { self.appState = .bots }
        }
    }
    var bots: [WatchBot] {
        _ = revision
        let ideal = idealBots
        guard let order = shownOrder else { return withPreviews(ideal) }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return withPreviews(ideal.enumerated().sorted { (rank[$0.element.id] ?? Int.max, $0.offset) < (rank[$1.element.id] ?? Int.max, $1.offset) }.map(\.element))
    }

    // MARK: Last message preview (the bots list's grey lines)

    /// What this watch saw last in a chat, by `WatchAllGateways.id`: a message it sent, an answer it read, the chat's
    /// last line as it was when the chat closed. It stands in for the iPhone's line only while it is newer than the
    /// iPhone's own `lastActive`; a handoff with a newer message wins again.
    @ObservationIgnored private var localPreview: [String: (text: String?, at: Double)] = [:]

    private func previewKey(_ conversation: String) -> String {
        WatchAllGateways.id(gateway: selectedGateway?.id ?? "", profile: conversation)
    }

    private func notePreview(_ text: String?, user: Bool = false, in conversation: String) {
        let key = previewKey(conversation)
        localPreview[key] = (WatchPreview.line(text, user: user), now().timeIntervalSince1970.rounded(.up))
    }

    private func withPreviews(_ bots: [WatchBot]) -> [WatchBot] {
        guard !localPreview.isEmpty else { return bots }
        return bots.map { bot in
            let key = bot.gateway != nil ? bot.id : previewKey(bot.id)
            guard let mine = localPreview[key], let line = mine.text, mine.at > (bot.lastActive ?? 0) else { return bot }
            var bot = bot
            bot.preview = line
            return bot
        }
    }

    /// The order the iPhone's Sort By asks for, with what this watch knows of newer activity (`WatchBotOrder`).
    private var idealBots: [WatchBot] {
        // Pinned bots are first whatever the sort and the view (`WatchBotOrder.pinnedFirst`); in All Gateways Together
        // the pins of every gateway come first, then each gateway's group.
        if isAllGateways { return WatchBotOrder.pinnedFirst(allBots, pinned: \.pinned) }
        let base = source.bots.sorted { $0.activity == $1.activity ? $0.id < $1.id : $0.activity > $1.activity }
        guard let sort = base.first?.sort else { return WatchBotOrder.pinnedFirst(base, pinned: \.pinned) }   // the demo, or an iPhone that sent no sort
        let gateway = selectedGateway?.id ?? ""
        var mine: [String: Double] = [:]
        for bot in base { if let t = localActivity[WatchAllGateways.id(gateway: gateway, profile: bot.id)] { mine[bot.id] = t } }
        let ids = WatchBotOrder.arranged(base.map { WatchBotOrder.Entry(id: $0.id, pinned: $0.pinned, lastActive: $0.lastActive) },
                                         mode: sort, activity: mine)
        let byID = Dictionary(base.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return ids.compactMap { byID[$0] }
    }

    /// Follow the ideal order when nothing is moving; else keep what is on screen (new bots go last).
    private func reconcileOrder() {
        if !carouselIsMoving && openChats.isEmpty { shownOrder = idealBots.map(\.id) } else { shownOrder = bots.map(\.id) }
    }

    /// Fetch this bot's chat ahead of the tap: the carousel has stood on it for more than 0.6 s, or the list shows it with
    /// something unread. The newest page goes into the source's kept chats; what the source allows (one read at a time,
    /// once a minute per bot, app on screen, not on a metered link) is its own business. A bot of another gateway in
    /// All Gateways Together is not read from here.
    func prefetch(_ bot: WatchBot) {
        guard WatchAllGateways.gatewayToOpen(bot, current: selectedGateway?.id) == nil else { return }
        source.prefetch(bot.conversation)
    }

    /// The carousel's finger or fling started (`true`) or it came to rest (`false`: a pending change applies now).
    func carouselMoving(_ moving: Bool) {
        guard moving != carouselIsMoving else { return }
        carouselIsMoving = moving
        if !moving { reconcileOrder(); revision += 1 }
    }

    /// The chat is about to give way to the list (the view puts the carousel back on the same bot right after): a
    /// pending change applies now, while the list is still covered.
    func willReturnToList() {
        guard !openChats.isEmpty else { return }
        openChats = []
        reconcileOrder(); revision += 1
    }

    /// Something happened with this bot here: a reply read, a message sent.
    private func noteActivity(_ conversation: String) {
        guard let gateway = selectedGateway?.id else { return }
        localActivity[WatchAllGateways.id(gateway: gateway, profile: conversation)] = now().timeIntervalSince1970.rounded(.up)
    }
    /// A bot of the gateway being read by its profile (a chat's route names it so), or of the combined list by its id.
    func bot(_ id: String) -> WatchBot? {
        _ = revision
        if let found = source.bots.first(where: { $0.id == id }) { return found }
        return isAllGateways ? allBots.first { $0.id == id } : nil
    }
    func messages(in conversation: String) -> [WatchMessage] {
        _ = revision
        guard !ownerChanged(in: conversation) else { return [] }
        let messages = source.messages(in: conversation)
        let notice = outboxRefusals[conversation] == reader(in: conversation)
            ? [WatchMessage(id: "outbox-full-" + conversation, isUser: false, text: WatchDictation.notSentNotice, note: true)] : []
        let account = voiceOwner(in: conversation).account
        let waiting = outbox.items.filter {
            $0.profile == conversation && $0.gateway == account?.id ?? "" && $0.url == account?.url ?? ""
        }
        guard !waiting.isEmpty else { return messages + notice }
        // "Answer the bot first" only while there is something to answer.
        let asks = messages.contains { $0.approval || $0.asksQuestion }
        return messages + waiting.map { item in
            var message = item.message
            if item.state == .waiting, !asks { message.delivery = .failed }
            return message
        } + notice
    }
    /// Whose chat a screen shows: the gateway and the signed-in person (`WatchAccount.id` names both), and the bot.
    /// A new session, a renewed sign-in or a new source object is the same chat.
    private struct Reader: Equatable {
        var gateway: String?
        var url: String?
        /// Only without an account (the demo, a notice screen).
        var source: ObjectIdentifier?
        var profile: String
    }
    private func reader(in conversation: String) -> Reader {
        let account = voiceOwner(in: conversation).account
        return Reader(gateway: account?.id, url: account?.url, source: account == nil ? ObjectIdentifier(source) : nil,
                      profile: conversation)
    }
    /// The open chat was another gateway's or person's: nothing of it is shown or sent.
    func ownerChanged(in conversation: String) -> Bool {
        guard let opened = openedReaders[conversation] else { return false }
        return opened != reader(in: conversation)
    }
    func history(in conversation: String) -> WatchHistoryStatus {
        _ = revision
        return ownerChanged(in: conversation) ? .loading : source.history(in: conversation)
    }
    /// The chat came on screen / left it. Only the chat on screen keeps its messages in memory.
    func open(_ conversation: String) {
        #if DEBUG
        WatchPerfMonitor.mark("open \(conversation)")
        #endif
        openedReaders[conversation] = reader(in: conversation)
        let opening = openChats.insert(conversation).inserted
        source.open(conversation); revision += 1
        if opening { lookForUnsent(in: conversation) }
    }
    func close(_ conversation: String) {
        #if DEBUG
        WatchPerfMonitor.mark("close \(conversation)")
        #endif
        // What the chat ended with is what the list's grey line says (the newest message that has words).
        if let line = WatchPreview.line(of: messages(in: conversation).filter { $0.delivery == nil }) {
            localPreview[previewKey(conversation)] = (line, now().timeIntervalSince1970.rounded(.up))
        }
        openedReaders[conversation] = nil
        source.close(conversation); openChats.remove(conversation); revision += 1
        // The parsed messages stay: `WatchRichCache` has its own limits, and opening the chat again parses nothing.
    }
    func loadOlder(in conversation: String) {
        #if DEBUG
        if source.history(in: conversation) == .more { WatchPerfMonitor.begin("chat.older") }
        #endif
        source.loadOlder(in: conversation)
    }
    /// The app is back on screen: the open chat's questions and approvals are read again (a live gateway).
    func resumed() {
        for conversation in openChats { lookForUnsent(in: conversation) }
        source.resumed()
        for extra in asksSources.values where extra !== source { extra.resumed() }
    }

    /// Notification routing selects only a known signed-in Bot Chat; its payload is never an answer target.
    func notificationBot(_ target: WatchNotificationTarget) -> WatchBot? {
        guard let handoff, let resolved = target.resolve(in: handoff) else { return nil }
        if !isAllGateways { selectGateway(resolved.account.id) }
        guard let bot = bots.first(where: { $0.conversation == resolved.bot.profile &&
            ($0.gateway ?? selectedGateway?.id) == resolved.account.id }) else { return nil }
        focus(bot)
        guard appState == .bots, readingGateway?.id == resolved.account.id,
              readingGateway?.bots.first(where: { $0.profile == bot.conversation })?.session == target.session else { return nil }
        return bot
    }

    func asksAttention() {
        guard appState == .bots else { return }
        for source in asksSources.values { source.asksAttention() }
    }
    func markRead(_ bot: String) {
        source.markRead(bot)
        if let gateway = selectedGateway?.id { readInAll.insert(WatchAllGateways.id(gateway: gateway, profile: bot)) }
        revision += 1
    }
    func approve(_ choice: String, in conversation: String) {
        source.approve(choice, in: conversation)
        revision += 1
    }
    func approve(_ choice: WatchApprovalChoice, in conversation: String) { approve(choice.receiptName, in: conversation) }
    /// The request still waiting for a decision in this chat.
    func pendingApproval(in conversation: String) -> WatchMessage? { messages(in: conversation).first(where: \.approval) }
    /// The question still waiting for an answer in this chat.
    func pendingQuestion(in conversation: String) -> WatchMessage? { messages(in: conversation).first(where: \.asksQuestion) }
    /// The chat's newest question, answered or not: what the question sheet shows, also while the chosen answer animates.
    func latestQuestion(in conversation: String) -> WatchMessage? { messages(in: conversation).last { $0.question != nil } }
    /// An answer to a question, sent at the tap. False when the question no longer takes one (answered already).
    @discardableResult func answer(_ option: String, toQuestion messageID: String, in conversation: String) -> Bool {
        guard source.answer(option, toQuestion: messageID, in: conversation) else { return false }
        revision += 1
        return true
    }
    struct VoiceOwner: Equatable {
        let source: ObjectIdentifier
        let account: WatchAccount?
        let profile: String
        let session: String?
        static func == (a: Self, b: Self) -> Bool {
            a.source == b.source && a.profile == b.profile && a.session == b.session && WatchAccount.sameLogin(a.account, b.account)
        }
    }
    func voiceOwner(in conversation: String) -> VoiceOwner {
        let account = (source as? LiveWatchConversationSource)?.account ?? readingGateway
        return VoiceOwner(source: ObjectIdentifier(source), account: account, profile: conversation,
                   session: account?.bots.first { $0.profile == conversation }?.session)
    }
    @discardableResult func send(_ text: String, in conversation: String, owner: VoiceOwner? = nil, sendID: String? = nil,
                                 dispatched: ((Bool) -> Void)? = nil) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard owner == nil || owner == voiceOwner(in: conversation),
              !ownerChanged(in: conversation),
              !(source is LiveWatchConversationSource) || voiceOwner(in: conversation).session != nil,
              (source as? LiveWatchConversationSource)?.showsPrevious(conversation) != true,
              !text.isEmpty, state(in: conversation) == .idle else { return false }
        if !(source is LiveWatchConversationSource) {
            source.send(text, in: conversation)
            noteActivity(conversation)
            notePreview(text, user: true, in: conversation)
            revision += 1
        }
        startReply(to: text, in: conversation, sendID: sendID, dispatched: dispatched)
        return true
    }

    // MARK: Words are never lost (`WatchOutbox`)

    private var outboxRefusals: [String: Reader] = [:]

    func unsent(_ id: String) -> WatchUnsent? { _ = revision; return outbox[id] }

    private func editOutbox(_ change: (inout WatchOutbox) -> Void) {
        let before = outbox
        change(&outbox)
        guard outbox != before else { return }
        outbox.save(defaults)
        revision += 1
    }

    /// Typed or dictated words: kept as the person's bubble and sent at once when they can be. `owner` is whom they were
    /// written for. Answers the entry's id.
    @discardableResult func post(_ text: String, in conversation: String, owner: VoiceOwner? = nil) -> String {
        let id = hold(text, in: conversation, owner: owner)
        deliver(id)
        return id
    }

    /// Keeps the words without sending them yet.
    @discardableResult func hold(_ text: String, in conversation: String, owner: VoiceOwner? = nil) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = WatchEventsWire.clientID()
        guard !text.isEmpty else { return id }
        let owner = owner ?? voiceOwner(in: conversation)
        var kept = false
        editOutbox {
            kept = $0.add(WatchUnsent(id: id, gateway: owner.account?.id ?? "", url: owner.account?.url ?? "", profile: conversation,
                                    session: owner.session, text: text, state: .failed,
                                    after: (source as? LiveWatchConversationSource)?.newestRow(conversation)))
        }
        outboxRefusals[conversation] = kept ? nil : reader(in: conversation)
        revision += 1
        return id
    }

    func markSending(_ id: String) { editOutbox { $0.update(id) { $0.state = .sending; $0.reason = nil } } }

    #if DEBUG
    func markWaiting(_ id: String) { mark(id, .waiting) }
    #endif

    private func mark(_ id: String, _ state: WatchDelivery, reason: String? = nil) {
        editOutbox { $0.update(id) { $0.state = state; $0.reason = reason } }
    }

    /// The entry's chat is the one the watch reads now.
    private func readsChat(of item: WatchUnsent) -> Bool {
        let account = voiceOwner(in: item.profile).account
        return item.gateway == account?.id ?? "" && item.url == account?.url ?? ""
    }

    /// One ID-only look per uncertain entry on opening/foregrounding, never a send or a delivery-state change.
    /// A refresh settles from its existing page instead. In-flight admission is synchronous, shared with tap checks.
    func lookForUnsent(in conversation: String) {
        guard openChats.contains(conversation), !ownerChanged(in: conversation),
              let live = source as? LiveWatchConversationSource else { return }
        let owner = voiceOwner(in: conversation)
        let epoch = outboxReaderEpoch
        for item in outbox.items where item.profile == conversation && readsChat(of: item) &&
            (item.state == .unknown || item.maybeSent == true) && item.state != .sending {
            guard let session = item.session, outboxLooks.insert(item.id).inserted else { continue }
            Task { [weak self] in
                guard let self else { return }
                defer { self.outboxLooks.remove(item.id) }
                guard self.outboxReaderEpoch == epoch, self.source === live,
                      self.voiceOwner(in: conversation) == owner, self.outbox[item.id] == item else { return }
                let found = await live.holds(id: item.id, profile: conversation, session: session)
                guard found == true, self.outboxReaderEpoch == epoch, self.source === live,
                      self.openChats.contains(conversation), !self.ownerChanged(in: conversation),
                      self.voiceOwner(in: conversation) == owner, self.outbox[item.id] == item else { return }
                self.editOutbox { $0.remove(item.id) }
            }
        }
    }

    /// One try, only for the bot and Bot Chat the words were written for.
    func deliver(_ id: String) {
        guard let item = outbox[id], item.state != .sending, !outboxLooks.contains(id), readsChat(of: item) else { return }
        let conversation = item.profile
        let owner = voiceOwner(in: conversation)
        if let session = item.session, session != owner.session { return mark(id, .failed) }
        if state(in: conversation) != .idle || source.messages(in: conversation).contains(where: { $0.approval || $0.asksQuestion }) {
            let asking = source.messages(in: conversation).contains { $0.approval || $0.asksQuestion }
            return mark(id, asking ? .waiting : .failed)
        }
        markSending(id)
        let source = self.source
        if let live = source as? LiveWatchConversationSource {
            _ = live.takeFailure(id)   // a try nobody waited for may have left one
            live.pinnedRoads[id] = item.maybeSent == true ? item.road : nil
            live.tookRoad = { [weak self] id, road in
                // Once an entry that may have arrived has a road, it keeps it: the other road has another id.
                self?.editOutbox { $0.update(id) { if $0.maybeSent != true || $0.road == nil { $0.road = road } } }
            }
        }
        let admitted = send(item.text, in: conversation, owner: owner, sendID: id) { [weak self] sent in
            guard let self else { return }
            if sent { return self.editOutbox { $0.remove(id) } }
            let live = source as? LiveWatchConversationSource
            switch live?.takeFailure(id) {
            case .notSent(let reason): self.mark(id, .failed, reason: reason)
            case .unknown, nil:
                self.mark(id, live == nil ? .failed : .unknown)
                if live != nil { self.editOutbox { $0.update(id) { $0.maybeSent = true } } }
            }
        }
        if !admitted { mark(id, .failed) }
    }

    enum Retry: Equatable { case started, askMoved, checked }

    /// A tap on an unsent bubble. An unknown outcome is checked against the chat first; words written for a Bot Chat the
    /// bot has left are sent to the current one only with `moved: true` (the person said so).
    @discardableResult func retry(_ id: String, moved: Bool = false) async -> Retry {
        guard let item = outbox[id], item.state != .sending, !outboxLooks.contains(id), readsChat(of: item) else { return .checked }
        // Anything that may have arrived is looked for before it goes again, however long ago that was.
        let mayHaveArrived = item.state == .unknown || item.maybeSent == true
        // A look that finds nothing only says so: the tap after that one sends, under the same id.
        if mayHaveArrived, let live = source as? LiveWatchConversationSource {
            let firstLook = item.state == .unknown
            if let session = item.session {
                markSending(id)
                switch await live.holds(id: id, profile: item.profile, session: session) {
                case true?: editOutbox { $0.remove(id) }; return .checked
                case false?:
                    if firstLook { mark(id, .notFound); return .checked }
                case nil:
                    if item.after != nil { mark(id, .unknown, reason: "Couldn't check."); return .checked }
                    if firstLook { mark(id, .notFound, reason: "Look at the chat first."); return .checked }
                }
                mark(id, item.state)
                // Another gateway was chosen during the look: these words are not that one's to ask about or send.
                guard readsChat(of: item) else { return .checked }
            } else if firstLook {
                mark(id, .notFound)
                return .checked
            }
        }
        let current = voiceOwner(in: item.profile).session
        if let session = item.session, let current, session != current {
            guard moved else { return .askMoved }
            editOutbox { $0.update(id) { $0.session = current; $0.after = nil } }
        }
        deliver(id)
        return .started
    }

    func discard(_ id: String) { editOutbox { $0.remove(id) } }

    /// Local admission isn't delivery. The voice draft stays in review until a transport actually accepts it.
    func sendDraft(_ text: String, in conversation: String, owner: VoiceOwner) async -> Bool {
        await withCheckedContinuation { continuation in
            if !send(text, in: conversation, owner: owner, dispatched: { continuation.resume(returning: $0) }) {
                continuation.resume(returning: false)
            }
        }
    }

    func startReply(to text: String, in conversation: String, sendID: String? = nil, dispatched: ((Bool) -> Void)? = nil) {
        guard state(in: conversation) == .idle else { dispatched?(false); return }
        chatStates[conversation] = .working
        let source = self.source
        let admittedAccount = (source as? LiveWatchConversationSource)?.account
        let admittedBot = (source as? LiveWatchConversationSource)?.roster(conversation)
        replies[conversation] = Task { [weak self] in
            var dispatchAnswered = false
            var didDispatch = false
            let answer: @MainActor (Bool) -> Void = { sent in
                guard !dispatchAnswered else { return }
                dispatchAnswered = true
                didDispatch = sent
                if sent {
                    if source is LiveWatchConversationSource {
                        source.send(text, in: conversation)
                        self?.noteActivity(conversation)
                        self?.notePreview(text, user: true, in: conversation)
                        self?.revision += 1
                    }
                    WKInterfaceDevice.current().play(.success)
                }
                dispatched?(sent)
            }
            defer { if !dispatchAnswered { answer(false) } }
            do {
                guard let self else { return }
                try Task.checkCancellation()
                guard source === self.source,
                      WatchAccount.sameLogin((source as? LiveWatchConversationSource)?.account, admittedAccount),
                      (source as? LiveWatchConversationSource)?.roster(conversation)?.session == admittedBot?.session else { throw CancellationError() }
                let stream: AsyncThrowingStream<String, Error>
                if let live = source as? LiveWatchConversationSource, let admittedAccount {
                    stream = live.reply(to: text, in: conversation, admittedAccount: admittedAccount,
                                        admittedBot: admittedBot, sendID: sendID, dispatched: answer)
                } else {
                    answer(true)
                    stream = source.reply(to: text, in: conversation)
                }
                let id = UUID().uuidString
                for try await partial in stream {
                    try Task.checkCancellation()
                    self.chatStates[conversation] = .streaming
                    source.appendReply(.init(id: id, isUser: false, text: partial), in: conversation)
                    self.revision += 1
                }
                self.chatStates[conversation] = .idle
                self.replies[conversation] = nil
                if didDispatch {
                    self.noteActivity(conversation)
                    self.notePreview(source.messages(in: conversation).last { !$0.isUser }?.text, in: conversation)
                }
                self.revision += 1
            } catch {
                self?.chatStates[conversation] = .idle
                self?.replies[conversation] = nil
                self?.revision += 1
            }
        }
    }

    // MARK: Bot menu (#1149)

    /// The models the bot menu offers: the favourites starred on the iPhone.
    var favoriteModels: [WatchModelChoice] { _ = revision; return source.favoriteModels }
    /// The bot's main chat: its model and thinking level, nil until read.
    func chatSettings(for bot: String) -> WatchChatSettings? { _ = revision; return source.chatSettings(for: bot) }
    func loadChatSettings(for bot: String) async {
        await source.loadChatSettings(for: bot)
        revision += 1
    }
    /// Changes them; throws `WatchSettingsFailure` when the iPhone or the gateway didn't.
    func applyChatSettings(_ settings: WatchChatSettings, for bot: String) async throws {
        do {
            _ = try await source.applyChatSettings(settings, for: bot)
            revision += 1
        } catch let failure as WatchSettingsFailure {
            revision += 1
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            revision += 1
            throw WatchSettingsFailure.phoneAway
        }
    }
}
