// [watch] The iPhone's side of the Apple Watch app (#1149): it hands the watch every saved Hermes gateway (address,
// name, a short-lived sign-in, whether it needs this iPhone's SSH tunnel or stands behind Cloudflare Access),
// which one is current and each gateway's bots with their Bot Chats (the current one's from its live Bots list, the
// others' from the roster each last left on disk), through WatchConnectivity's application context; each bot's face
// follows as a small PNG file when it changes. Sent again when the saved gateways change (a
// sign-in, a switch, a renewed cookie or token: `AccountVault.didChange`) and when the Bots list does. Only while a
// paired watch has the app: without one (and on iPad or Mac) this class builds, reads, observes and sends nothing
// (`watchPresent`). Neither the refresh cookie, a Nous refresh token nor a Cloudflare Access key ever leaves the phone
// (`WatchSignIn`): the watch gets what runs out by itself, and the phone renews it. Nothing secret is logged.
//
// The handoff also carries the iPhone's dictation setting (`WatchDictationSource.phone`, from Settings › Voice: Live
// Words and Words From), sent again when it changes.
//
// It also sends a message for the watch (`WatchRelayMessage`): a watch app can't open the gateway's WebSocket (TN3135)
// and the gateway takes prompts no other way, so the phone sends it as the Ask Bot shortcut does.
//
// The bot menu on the watch: the handoff carries the models starred here (`ModelPrefs.favorites`, named and with their
// thinking levels from the cached catalog), sent again when the stars or the catalog change; and the phone reads or
// changes a Bot Chat's model and thinking level for the watch (`WatchRelaySettings`) the way the chat's model menu
// does, on its own socket (`ShareSender.chatSettings`).

import Foundation
import WatchConnectivity

@MainActor final class WatchSync: NSObject {
    static let shared = WatchSync()

    private var roster: WatchSyncRoster?
    private struct ObservedWait {
        let account: StoredAccount
        let profile: String
        let session: String
        let at: Double
        var binding: String? = nil
    }
    private var waits: [String: ObservedWait] = [:]
    private var asksDirty = false

    /// Keep observations in memory before activation, without building rows or fingerprinting credentials.
    /// A replay gets the original observation time, never the activation time.
    func observedWait(runtime: String, account: StoredAccount, profile: String, session: String?, waiting: Bool) {
        if waiting, let session {
            if waits[runtime]?.account != account || waits[runtime]?.profile != profile || waits[runtime]?.session != session {
                waits[runtime] = ObservedWait(account: account, profile: profile, session: session,
                                              at: clock().timeIntervalSince1970)
            }
        } else { waits[runtime] = nil }
        if watchReady { bindWaits() } else { asksDirty = true }
        schedule()
    }

    private func bindWaits() {
        guard watchReady else { return }
        for runtime in Array(waits.keys) where waits[runtime]?.binding == nil {
            guard let wait = waits[runtime] else { continue }
            work.bindings += 1
            guard let binding = WatchOwnerResolver.binding(for: wait.account) else { waits[runtime] = nil; continue }
            waits[runtime]?.binding = binding
        }
    }
    private var lastSent: Data?
    private var asksHint: String?
    private var lastSentHint: String?

    private lazy var asksSender = WatchAsksHintSender { [weak self] nonce in self?.sendAsksHint(nonce) }

    /// Both approvals and questions wake the same read-only discovery, independently of notification presentation.
    func asksAttention(identity: String? = nil) {
        guard watchReady else { asksDirty = true; return }
        asksSender.attention(identity: identity)
    }

    func asksAttention(remote: [String: Any]?) {
        guard watchReady else { asksDirty = true; return }
        let identity = remote.flatMap { remote -> String? in
            guard let request = remote["request"] as? String, !request.isEmpty else { return nil }
            // Resolution is a distinct invalidation even when the original request was already seen.
            return ["account", "profile", "session", "request"].map { remote[$0] as? String ?? "" }.joined(separator: "|")
                + "|\(remote["settled"] as? Bool == true)"
        }
        asksAttention(identity: identity)
    }

    private func sendAsksHint(_ nonce: String) {
        asksHint = nonce
        guard watchReady else { return }
        let session = WCSession.default
        // Retain the roster context without rebuilding faces or reading credentials for each invalidation.
        WatchAsksHintSender.deliver(nonce: nonce, reachable: session.isReachable, context: session.applicationContext,
            update: { try deliver($0); lastSentHint = nonce },
            transfer: { session.transferUserInfo($0) },
            message: { _ in Self.sendAsksHint(session, nonce: nonce) })
    }

    private nonisolated static func sendAsksHint(_ session: WCSession, nonce: String) {
        session.sendMessage([WatchAsksHint.key: nonce], replyHandler: { @Sendable _ in }, errorHandler: { @Sendable _ in
            // Context above is the durable fallback; never send an answer or request body here.
        })
    }
    /// Face keys already handed to the watch, by gateway and profile.
    var faces = WatchFaceLedger()   // internal: tests read and set it
    /// The other gateways' saved rosters (`WatchParkedRosters`).
    private let parkedRosters = WatchParkedRosters()
    private var pending: Task<Void, Never>?
    /// What tells this class of a change. They exist only while a watch is there (`observe`).
    private var observers: [NSObjectProtocol] = []
    var isObserving: Bool { !observers.isEmpty }   // internal: tests read it
    /// A change of the Bots list came while no watch was there: the list is read again when one is (`rosterSource`).
    private var rosterMissed = false
    /// Whether a paired watch has the app, as WatchConnectivity says once it is activated. Never on iPad or Mac.
    /// Tests put their own.
    var watchPresent: @MainActor () -> Bool = {
        guard WCSession.isSupported() else { return false }
        let session = WCSession.default
        return session.activationState == .activated && session.isPaired && session.isWatchAppInstalled
    }
    /// What puts a handoff into the application context; tests put their own.
    var deliver: @MainActor ([String: Any]) throws -> Void = { try WCSession.default.updateApplicationContext($0) }
    /// What sends a face file; tests put their own.
    var transferFace: @MainActor @Sendable (URL, [String: Any]) -> Void = { _ = WCSession.default.transferFile($0, metadata: $1) }
    /// The saved gateways as a handoff reads them (the Keychain); tests put their own.
    var savedAccounts: @MainActor () -> (saved: SavedAccounts?, unread: Bool) = { WatchSync.read(AccountVault.app.load) }
    /// What renews a sign-in that has run out (`renewSignIns`); tests put their own.
    var renewSignIn: @MainActor (StoredAccount) async -> Void = { await WatchSignIn.renew($0) }
    private var renewal: Task<Void, Never>?
    /// How long changes are gathered before one handoff (`schedule`).
    var quiet: Duration = .seconds(1)
    /// What was done for the watch, counted. Without a watch every count stays at zero.
    private(set) var work = WatchSyncWork()
    private var lastDictation: WatchDictationSource?
    private var lastGroupBy: BotGroupBy?
    private var started = false
    /// The ids of the messages the watch relayed, and who waits for the one being sent.
    private var relayLedger = WatchRelayLedger()
    /// Every answer owed for an id that is being sent: the first arrival's and the ones that came while it was sent.
    private var relayWaiters: [String: [UncheckedReply]] = [:]
    /// The clock of the relay (`begin` and `finish` both read it); tests set theirs.
    var clock: @MainActor () -> Date = { Date() }
    /// How long a send may take before the watch is told it is unconfirmed: longer than the slowest send on this side
    /// (`ShareSender`: `session.resume` 60 s + `prompt.submit` 60 s) and shorter than the watch's own wait
    /// (`WatchLinkTransport.sendLimit`), so the watch hears the iPhone's words, not its own timeout.
    var relayLimit: Duration = .seconds(160)
    /// What sends a relayed message (the Ask Bot shortcut's way, `WatchRelaySend`); tests put their own.
    var sendRelayed: @MainActor (WatchRelayMessage) async throws -> Void = { relay in
        _ = try await WatchRelaySend.send(relay)
    }

    func start() {
        guard !started, WCSession.isSupported() else { return }
        started = true
        WCSession.default.delegate = self
        WCSession.default.activate()
        // Nothing else until a watch is there: `watchStateChanged`, when activation ends and when a watch comes or goes.
    }

    /// A watch was paired or unpaired, or the app came to it or left it: the observers exist only while one is there,
    /// and a watch that has just come is handed everything.
    func watchStateChanged() {
        let ready = watchReady
        observe(ready)
        if ready {
            bindWaits()
            if asksDirty {
                // One durable read-only invalidation, including settlements whose roster bytes did not change.
                asksHint = UUID().uuidString
                asksDirty = false
            }
        }
        schedule()
    }

    private func observe(_ on: Bool) {
        guard on != isObserving else { return }
        let center = NotificationCenter.default
        guard on else {
            for observer in observers { center.removeObserver(observer) }
            observers = []
            return
        }
        // No queue: the vault posts inside its lock, so an observer only hands the work to the main actor and returns.
        // The saved gateways; the bot menu's models (a star added or removed, a catalog read that names them or their
        // levels); the gateways' grouping; the app icon; a bot's face.
        observers = [AccountVault.didChange, ModelPrefs.didChange, ModelCatalogCache.didStore, AllGatewaysMode.didChange,
                     GatewayGroupPrefs.didChange, AppIcons.changed, BotFaces.didChange].map { name in
            center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                Task { @MainActor in self?.schedule() }
            }
        }
        // Settings › Voice writes Live Words and Words From to the defaults; only a change of the result is sent.
        lastDictation = Self.dictation
        lastGroupBy = BotGroupBy.saved
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor in self?.dictationMaybeChanged() }
        })
    }

    /// The iPhone's dictation setting as the watch uses it.
    static var dictation: WatchDictationSource {
        WatchDictationSource.phone(liveWordsOn: LiveWords.isOn, wordsFromDevice: LiveWords.source == .device)
    }

    private func dictationMaybeChanged() {
        // Filter › Group By is a defaults key too (`BotGroupBy.key`): the list's grouping follows it.
        let group = BotGroupBy.saved
        if group != lastGroupBy { lastGroupBy = group; schedule() }
        let now = Self.dictation
        guard now != lastDictation else { return }
        lastDictation = now
        schedule()
    }

    /// The Bots list changed for the current gateway (`StoredAccount.key`).
    /// `manual`: the person's Sort By › Manual for it (`BotStore.rowsManual`), else Recent Activity.
    func rosterChanged(bots: [Bot], account: String, manual: Bool = false) {
        // Nobody to tell: no rows are built and the list is not kept. A watch that comes later is handed the list as it
        // is then (`rosterSource`, read in `send`).
        guard watchReady else { roster = nil; rosterMissed = true; return }
        rosterMissed = false
        let next = WatchSyncRoster(account: account, bots: bots, manual: manual)
        work.rosters += 1
        // Called on every change of the Bots list: only what the watch lists (order, unread, pins, times, sort) is news.
        guard roster?.account != next.account || roster?.manual != next.manual || roster?.rows != next.rows else { return }
        roster = next
        rosterMissed = false
        schedule()
    }

    /// Signed out or switched: the old gateway's bots stop being sent.
    func rosterCleared() {
        roster = nil
        rosterMissed = false
        schedule()
    }

    /// Changes come in bursts (a renewal writes the Keychain, then the roster follows): sent once it is quiet.
    func schedule() {
        guard watchReady else { return }
        pending?.cancel()
        let quiet = quiet
        pending = Task { [weak self] in
            try? await Task.sleep(for: quiet)
            guard !Task.isCancelled else { return }
            self?.send()
        }
    }

    private var watchReady: Bool { watchPresent() }

    /// The watch's roster names faces its disk lacks: send them again, parked gateways' included.
    func watchLacks(_ items: [WatchFaceRequest]) {
        for item in items { faces.forget(WatchFaceLedger.key(gateway: item.gateway, profile: item.profile)) }
        AppLog.note("watch", "watch asked for \(items.count) face(s)")
        schedule()
    }

    /// The current Bots list, read from the store when the watch asks (`AppModel` sets it), so an answer doesn't rest on
    /// the last change this class heard of.
    var rosterSource: (@MainActor () -> WatchSyncRoster?)? {
        didSet { rosterMissed = true; schedule() }
    }

    /// The watch's question as it arrives: sign-ins that have run out are renewed first, so the answer carries ones that
    /// work. What can't be renewed in time goes as it is, and the watch says that it expired.
    func renewAndAnswerHandoffRequest(limit: Duration = WatchSignIn.limit) async -> [String: Any] {
        let renewal = renewSignIns()
        try? await untilDeadline(.now + limit, late: { GatewayFailure.timeout }) { await renewal.value }
        return answerHandoffRequest()
    }

    /// One round at a time: a second question joins the round that is running.
    private func renewSignIns() -> Task<Void, Never> {
        if let renewal { return renewal }
        let now = clock(), renew = renewSignIn
        let due = (savedAccounts().saved?.accounts ?? []).filter { WatchSignIn.ranOut($0, now: now) }
        let task = Task { [weak self] in
            await withTaskGroup(of: Void.self) { group in
                for stored in due { group.addTask { await renew(stored) } }
            }
            self?.renewal = nil
        }
        renewal = task
        return task
    }

    /// The watch asks for a handoff (`WatchHandoffRequest`): the roster is read again from the Bots list and the handoff is
    /// built from the state of this moment, sent as the context too when it differs from the last one, and returned for the
    /// reply (an identical context may not be delivered again, a reply always is).
    func answerHandoffRequest() -> [String: Any] {
        if let fresh = rosterSource?() { roster = fresh }
        pending?.cancel()
        let data = send(force: true)
        return WatchHandoffRequest.reply(data)
    }

    @discardableResult
    private func send(force: Bool = false) -> Data? {
        guard force || watchReady else { return nil }
        if rosterMissed, let fresh = rosterSource?() { roster = fresh; rosterMissed = false }
        let (saved, unread) = savedAccounts()
        work.reads += 1
        let parkedBots = saved.map { parkedRosters.bots(for: $0) } ?? [:]
        let parked = parkedBots.mapValues { WatchParkedRoster.rows(bots: $0) }
        let parkedManual = parkedRosters.manualGateways
        let models = saved.map { Self.favoriteModels(for: $0) } ?? [:]
        var handoff = Self.handoff(saved: saved, roster: roster, dictation: Self.dictation, models: models, parked: parked,
                                   parkedManual: parkedManual, allGateways: AllGatewaysMode.isOn, gatewayOrder: GatewayGroupPrefs.order,
                                   groupBy: BotGroupBy.saved.rawValue, icon: AppIcons.handoffName, accountsUnread: unread)
        for a in handoff.accounts.indices {
            for b in handoff.accounts[a].bots.indices {
                let bot = handoff.accounts[a].bots[b]
                let matches = waits.values.filter { $0.account.key == handoff.accounts[a].id && $0.binding != nil && $0.binding == handoff.accounts[a].reviewBinding
                    && $0.profile == bot.profile && $0.session == bot.session }
                if let wait = matches.max(by: { $0.at < $1.at }) {
                    handoff.accounts[a].bots[b].attention = true
                    handoff.accounts[a].bots[b].attentionSession = wait.session
                    handoff.accounts[a].bots[b].attentionObservedAt = wait.at
                }
            }
        }
        handoff = Self.fit(handoff)
        // StoredAccount.key is the wire identity; BotFaces uses GatewayAccount.id. Never use the
        // ambient primary store for another gateway's identically named profile.
        let photoAccounts = Dictionary((saved?.accounts ?? []).compactMap { stored in
            stored.gatewayAccount.map { (stored.key, $0.id) }
        }, uniquingKeysWith: { first, _ in first })
        handoff = Self.faceVersions(handoff) { gateway, profile in
            guard let account = photoAccounts[gateway] else { return nil }
            return BotFaces.shared.sharePhoto(profile, accountId: account)?.fingerprint
        }
        guard let data = try? handoff.encoded() else { return nil }
        guard watchReady else { return data }
        if data != lastSent || asksHint != lastSentHint {
            do {
                var context: [String: Any] = [WatchHandoff.contextKey: data]
                if let asksHint { context[WatchAsksHint.key] = asksHint }
                try deliver(context)
                work.handoffs += 1
                lastSent = data
                lastSentHint = asksHint
                AppLog.note("watch", "handed \(handoff.accounts.count) gateway(s) to the watch")
            } catch {
                AppLog.note("watch", "handoff not sent (\((error as NSError).code))")
            }
        }
        let usable = Set(handoff.accounts.filter(\.reachesWatch).map(\.id))
        sendFaces(current: handoff.current, parked: parkedBots.filter { usable.contains($0.key) }, usable: usable, photoAccounts: photoAccounts)
        return data
    }

    /// Every gateway's bots with their own registered photo store. File metadata names the gateway,
    /// profile and the same face version advertised in the application context.
    private func sendFaces(current: String?, parked: [String: [Bot]], usable: Set<String>, photoAccounts: [String: String]) {
        struct Due { let gateway: String; let key: String; let bot: Bot; let photo: URL?; let isCurrent: Bool }
        var due: [Due] = []
        var all = parked
        if let roster, usable.contains(roster.account) { all[roster.account] = roster.bots }
        for (gateway, bots) in all {
            for bot in bots.filter({ !$0.hidden }).prefix(WatchParkedRoster.maxBots) {
                let photo = photoAccounts[gateway].flatMap { BotFaces.shared.sharePhoto(bot.id, accountId: $0) }
                let key = Self.faceVersion(head: ShareRosterRows.imageKey(head: bot.head, profile: bot.id), photo: photo?.fingerprint)
                guard faces.isDue(WatchFaceLedger.key(gateway: gateway, profile: bot.id), faceKey: key) else { continue }
                due.append(Due(gateway: gateway, key: key, bot: bot, photo: photo?.url, isCurrent: gateway == current))
            }
        }
        guard !due.isEmpty else { return }
        // Not recorded as sent yet: `didFinish` does that when the transfer ends without an error.
        for item in due { faces.queued(WatchFaceLedger.key(gateway: item.gateway, profile: item.bot.id), faceKey: item.key) }
        let transfer = transferFace
        Task.detached(priority: .utility) {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("WatchFaces", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for item in due {
                let png: Data?
                if let photo = item.photo { png = ShareRosterWriter.photoPNG(at: photo) }
                else { png = ShareRosterWriter.face(for: item.bot) }
                guard let png else {
                    await MainActor.run { WatchSync.shared.faces.finished(WatchFaceLedger.key(gateway: item.gateway, profile: item.bot.id), faceKey: item.key, error: true) }
                    continue
                }
                let file = folder.appendingPathComponent(UUID().uuidString + ".png")
                guard (try? png.write(to: file)) != nil else {
                    await MainActor.run { WatchSync.shared.faces.finished(WatchFaceLedger.key(gateway: item.gateway, profile: item.bot.id), faceKey: item.key, error: true) }
                    continue
                }
                let metadata = [item.isCurrent ? "face" : "gatewayFace": item.bot.id, "gateway": item.gateway, "faceKey": item.key]
                await transfer(file, metadata)
            }
        }
    }

    nonisolated static func faceVersion(head: String, photo: String?) -> String { head + "|" + (photo ?? "") }

    /// The exact same face version is advertised in the roster and attached to its PNG transfer.
    nonisolated static func faceVersions(_ input: WatchHandoff, photo: (String, String) -> String?) -> WatchHandoff {
        var handoff = input
        for a in handoff.accounts.indices {
            for b in handoff.accounts[a].bots.indices {
                let bot = handoff.accounts[a].bots[b]
                handoff.accounts[a].bots[b].faceKey = faceVersion(head: bot.faceKey ?? "", photo: photo(handoff.accounts[a].id, bot.profile))
            }
        }
        return fit(handoff)
    }

    /// The models starred for a gateway (`GatewayAccount.id`), named as the iPhone's menus name them and with the
    /// thinking levels its cached catalog lists (none cached: the whole scale, as the chat's menu assumes).
    static func favoriteModels(account: String) -> [WatchModelChoice] {
        let keys = ModelPrefs(accountId: account).favorites
        guard !keys.isEmpty else { return [] }
        let rows = ModelCatalogCache.shared.rawProviders(account: account)
        return keys.compactMap { key in
            guard let split = key.range(of: "::") else { return nil }
            let provider = String(key[..<split.lowerBound]), id = String(key[split.upperBound...])
            guard !provider.isEmpty, !id.isEmpty else { return nil }
            let row = rows.first { $0.matches(provider) }
            return watchChoice(ModelOptions.describe(id: id, provider: provider, row: row), caps: row?.capabilities[id])
        }
    }

    /// A starred model as the watch offers it, with its levels as the chat's menu reads them (`ModelMenuModel`).
    nonisolated static func watchChoice(_ choice: ModelChoice, caps: ModelCapabilities?) -> WatchModelChoice {
        WatchModelChoice(id: choice.id, name: choice.name, provider: choice.provider, providerName: choice.providerName,
                         efforts: caps?.reasoning == false ? [] : caps?.supportedReasoningEfforts,
                         canTurnOff: caps?.canDisableReasoning != false)
    }

    /// The models starred for each Hermes gateway of `saved` (by `StoredAccount.key`): every gateway's own stars, so the
    /// bot menu works on whichever gateway the watch is looking at (a change still goes through the iPhone, which does
    /// it on its current gateway only). Reading them is a preferences read and a cached catalog, no network.
    static func favoriteModels(for saved: SavedAccounts) -> [String: [WatchModelChoice]] {
        var result: [String: [WatchModelChoice]] = [:]
        for stored in saved.accounts where WatchSignIn.usable(stored) {
            if let account = stored.gatewayAccount { result[stored.key] = favoriteModels(account: account.id) }
        }
        return result
    }

    /// The most the application context carries. It is a property list the system keeps small; a handoff over this
    /// loses the other gateways' bots (largest first) before anything else, and the watch then says to open them on
    /// the iPhone. Not measured against the system's own limit on a device.
    nonisolated static let contextBudget = 100_000

    /// What the watch gets: Hermes gateways only (an OpenClaw gateway speaks another protocol); bots for the current
    /// gateway (its live Bots list, else its saved one) and for each other gateway that has a saved roster (`parked`, by
    /// `StoredAccount.key`; `WatchParkedRoster`); one without says so (`rosterKnown` false). `models` are the starred
    /// models of each gateway (by `StoredAccount.key`); a gateway missing from it sends none (nil).
    /// The saved sign-ins, and whether they could not be read: "nobody is signed in" and "can't tell" are not the same.
    nonisolated static func read(_ load: () throws(GatewayFailure) -> SavedAccounts?) -> (saved: SavedAccounts?, unread: Bool) {
        do { return (try load(), false) } catch { return (nil, true) }
    }

    nonisolated static func handoff(saved: SavedAccounts?, roster: WatchSyncRoster?,
                                    dictation: WatchDictationSource? = nil,
                                    models: [String: [WatchModelChoice]] = [:],
                                    parked: [String: [WatchRosterBot]] = [:],
                                    parkedManual: Set<String> = [],
                                    allGateways: Bool? = nil, gatewayOrder: [String]? = nil,
                                    groupBy: String? = nil, icon: String? = nil, accountsUnread: Bool = false,
                                    reviewDefaults: UserDefaults = .standard) -> WatchHandoff {
        guard let saved else {
            return WatchHandoff(current: nil, accounts: [], dictation: dictation, allGateways: allGateways,
                                gatewayOrder: gatewayOrder, groupBy: groupBy, icon: icon,
                                accountsUnread: accountsUnread ? true : nil)
        }
        let accounts: [WatchAccount] = saved.accounts.compactMap { stored in
            guard stored.resolvedEngine == .hermes else { return nil }
            let key = stored.key
            let behindAccess = stored.ssh == nil && stored.access != nil
            let bearer = WatchSignIn.bearer(of: stored)
            let known = WatchSignIn.usable(stored) && (roster?.account == key || parked[key] != nil)
            let label = URL(string: stored.url).map { GatewayNaming.title(url: $0, label: stored.label) } ?? stored.url
            return WatchAccount(
                id: key, label: label, url: stored.url,
                cookies: WatchSignIn.cookies(of: stored), bearer: bearer?.token, bearerExpiresAt: bearer?.expiresAt,
                overSSH: stored.ssh != nil, behindAccess: behindAccess ? true : nil,
                bots: behindAccess ? [] : roster?.account == key ? roster?.rows ?? [] : parked[key] ?? [],
                models: models[key],
                rosterKnown: known,
                sort: Self.sort(roster?.account == key ? roster?.manual == true : parkedManual.contains(key), known: known),
                reviewBinding: WatchOwnerResolver.binding(for: stored, defaults: reviewDefaults), cardHandoffVersion: 3,
                notificationOwner: PushPolicy.owner(url: stored.url, username: stored.username),
                notificationAccount: stored.gatewayAccount?.id)
        }
        let current = accounts.contains { $0.id == saved.current } ? saved.current : nil
        // The iPhone's group order names gateways by `GatewayAccount.id`; the watch knows them by `StoredAccount.key`.
        let keyByGateway = Dictionary(saved.accounts.compactMap { stored in stored.gatewayAccount.map { ($0.id, stored.key) } },
                                      uniquingKeysWith: { first, _ in first })
        return fit(WatchHandoff(current: current, accounts: accounts, dictation: dictation,
                                allGateways: allGateways, gatewayOrder: gatewayOrder.map { $0.compactMap { keyByGateway[$0] } },
                                groupBy: groupBy, icon: icon))
    }

    /// The Sort By the watch is told for a gateway whose roster the iPhone has (nil for one it hasn't: nothing to order).
    nonisolated static func sort(_ manual: Bool, known: Bool) -> String? {
        known ? (manual ? WatchSortMode.manual : WatchSortMode.recent).rawValue : nil
    }

    /// Keeps the handoff inside `contextBudget`: the other gateways' rosters go first, the biggest one first.
    nonisolated static func fit(_ handoff: WatchHandoff, budget: Int = contextBudget) -> WatchHandoff {
        var handoff = handoff
        // The grey preview lines are the least needed part: they go first (every gateway's), then whole rosters.
        if ((try? handoff.encoded().count) ?? 0) > budget {
            for a in handoff.accounts.indices { for b in handoff.accounts[a].bots.indices { handoff.accounts[a].bots[b].preview = nil } }
        }
        while ((try? handoff.encoded().count) ?? 0) > budget,
              let index = handoff.accounts.indices.filter({ handoff.accounts[$0].id != handoff.current && !handoff.accounts[$0].bots.isEmpty })
                  .max(by: { handoff.accounts[$0].bots.count < handoff.accounts[$1].bots.count }) {
            handoff.accounts[index].bots = []
            handoff.accounts[index].rosterKnown = false
        }
        return handoff
    }
}

/// What `WatchSync` did for the watch: Bots lists turned into rows, sign-ins fingerprinted for a waiting chat, reads of
/// the saved gateways, handoffs put into the application context.
nonisolated struct WatchSyncWork: Equatable, Sendable {
    var rosters = 0
    var bindings = 0
    var reads = 0
    var handoffs = 0
}

/// The current gateway's bots as the watch lists them: the Bots list's order, no hidden bots.
nonisolated struct WatchSyncRoster: Sendable {
    let account: String
    let bots: [Bot]
    /// Filter › Sort By › Manual is on for this gateway (else Recent Activity).
    var manual = false

    /// Each bot's section name as the Bots list files it (`BotList.compose`: a pinned bot is in Pinned, so it has none).
    static func sections(_ bots: [Bot]) -> [String: String] {
        var named: [String: String] = [:]
        for block in BotList.compose(bots) {
            guard case .user(let name) = block.id else { continue }
            for bot in block.bots { named[bot.id] = name }
        }
        return named
    }

    var rows: [WatchRosterBot] {
        let sections = Self.sections(bots)
        return bots.filter { !$0.hidden }.map {
            WatchRosterBot(profile: $0.id, name: $0.name, session: $0.canonicalSessionId, unread: $0.unread,
                           faceKey: ShareRosterRows.imageKey(head: $0.head, profile: $0.id),
                           pinned: $0.pinned, lastActive: $0.lastActive?.timeIntervalSince1970.rounded(),
                           preview: WatchPreview.line(RosterPreview.cleanPreviewText($0.preview)), section: sections[$0.id], attention: $0.needsInput != nil)
        }
    }
}

extension WatchSync: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in WatchSync.shared.watchStateChanged() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    /// A different watch was paired: activate again for it, and hand it everything afresh.
    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
        Task { @MainActor in
            WatchSync.shared.lastSent = nil
            WatchSync.shared.faces.forgetAll()
            WatchSync.shared.watchStateChanged()
        }
    }
    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let installed = session.isWatchAppInstalled
        Task { @MainActor in
            if !installed { WatchSync.shared.lastSent = nil; WatchSync.shared.faces.forgetAll() }
            WatchSync.shared.watchStateChanged()
        }
    }

    /// A face file's transfer ended: sent only if it did without an error, else it is due again at the next sync.
    nonisolated func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let meta = fileTransfer.file.metadata
        guard let gateway = meta?["gateway"] as? String, let key = meta?["faceKey"] as? String,
              let profile = (meta?["face"] ?? meta?["gatewayFace"]) as? String else { return }
        let failed = error != nil
        Task { @MainActor in
            WatchSync.shared.faces.finished(WatchFaceLedger.key(gateway: gateway, profile: profile), faceKey: key, error: failed)
            if failed { AppLog.note("watch", "face not delivered"); WatchSync.shared.schedule() }
        }
    }

    /// The watch lacks these faces (`WatchFaceRequest`): forgotten, so the next sync sends them again.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let items = WatchFaceRequest.items(in: userInfo) else { return }
        Task { @MainActor in WatchSync.shared.watchLacks(items) }
    }

    /// The watch asks to send a message to a bot's Bot Chat; the answer says whether it went.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        if WatchHandoffRequest.isRequest(message) {
            let reply = UncheckedReply(replyHandler)
            Task { @MainActor in reply.call(await WatchSync.shared.renewAndAnswerHandoffRequest()) }
            return
        }
        if let items = WatchFaceRequest.items(in: message) {
            Task { @MainActor in WatchSync.shared.watchLacks(items) }
            replyHandler(WatchRelayMessage.reply(error: nil))
            return
        }
        if let settings = WatchRelaySettings(message) { return Self.relaySettings(settings, reply: UncheckedReply(replyHandler)) }
        guard let relay = WatchRelayMessage(message) else { replyHandler(WatchRelayMessage.reply(error: "Not sent.")); return }
        let reply = UncheckedReply(replyHandler)
        Task { @MainActor in await WatchSync.shared.relay(relay, reply: reply) }
    }

    /// A face request sent without a reply handler (a watch that has none): the same work, nothing to answer.
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let items = WatchFaceRequest.items(in: message) else { return }
        Task { @MainActor in WatchSync.shared.watchLacks(items) }
    }
}

/// WatchConnectivity's reply handler isn't marked Sendable. Each request answers through it exactly once: the handoff,
/// message and settings branches from the main actor, the face request and an unknown message right away on
/// WatchConnectivity's own queue (the handler may be called from any queue).
nonisolated struct UncheckedReply: @unchecked Sendable {
    let handler: ([String: Any]) -> Void
    init(_ handler: @escaping ([String: Any]) -> Void) { self.handler = handler }
    func call(_ value: [String: Any]) { handler(value) }
}

extension WatchSync {
    /// Sends what the watch relays, once per id (`WatchRelayLedger`): an id that is being sent waits for that send's
    /// outcome, one that was sent gets its outcome again. The answer goes to `reply` (and to the ones that waited).
    func relay(_ relay: WatchRelayMessage, reply: UncheckedReply) async {
        let id = relay.id
        let started = clock()
        let begin = relayLedger.begin(id: id, now: started)
        // A send that was still going when the ledger let go of its id: whoever waited for it is told it is unconfirmed.
        for lapsed in relayLedger.takeLapsed() { answer(lapsed, error: WatchRelayMessage.unconfirmed) }
        switch begin {
        case .answered(let error):
            reply.call(WatchRelayMessage.reply(error: error))
            return
        case .wait:
            if let id { relayWaiters[id, default: []].append(reply) }
            return
        case .send:
            break
        }
        // The watch's own wait is longer than this (`relayLimit`): a send that outlasts it ends as unconfirmed, here
        // and for the watch, and a later outcome of that send still updates the ledger.
        var watchdog: Task<Void, Never>?
        if let id {
            relayWaiters[id, default: []].append(reply)
            watchdog = Task { [weak self, limit = relayLimit] in
                try? await Task.sleep(for: limit)
                guard !Task.isCancelled else { return }
                self?.lapse(id)
            }
        }
        let outcome: WatchRelayLedger.Outcome
        // The iPhone sends on its own current gateway only; the watch may be looking at another one.
        if let gateway = relay.gateway, let current = (try? AccountVault.app.load())?.current, gateway != current {
            outcome = .failed(WatchRelayMessage.otherGateway)
        } else {
            do {
                try await sendRelayed(relay)
                outcome = .sent
            } catch {
                outcome = Self.outcome(of: error)
                AppLog.note("watch", "relay not sent (\(outcome.words == WatchRelayMessage.unconfirmed ? "unconfirmed" : "failed"))")
            }
        }
        watchdog?.cancel()
        relayLedger.finish(id: id, outcome: outcome, now: clock())
        if let id { answer(id, error: outcome.words) } else { reply.call(WatchRelayMessage.reply(error: outcome.words)) }
    }

    /// Answers everyone who waits for `id`, once (an id answered by `lapse` has no waiters left).
    private func answer(_ id: String, error: String?) {
        for waiter in relayWaiters.removeValue(forKey: id) ?? [] { waiter.call(WatchRelayMessage.reply(error: error)) }
    }

    /// `relayLimit` ran out with the send of `id` still going.
    private func lapse(_ id: String) {
        relayLedger.finish(id: id, outcome: .unconfirmed(WatchRelayMessage.unconfirmed), now: clock())
        answer(id, error: WatchRelayMessage.unconfirmed)
    }

    /// What a send's error says about the message: failures before `prompt.submit` mean nothing went out and the id may
    /// be sent again; `unconfirmed`, and an error nobody told apart, mean it may have, so the id is kept.
    nonisolated static func outcome(of error: Error) -> WatchRelayLedger.Outcome {
        guard let failure = error as? ShareFailure else { return .unconfirmed(WatchRelayMessage.unconfirmed) }
        switch failure {
        case .unconfirmed: return .unconfirmed(WatchRelayMessage.unconfirmed)
        default: return .failed("Not sent. Open HQ on your iPhone and try again.")
        }
    }
}

extension WatchRelayMessage {
    /// Where the message was written. `MessageOrigin` cleans the name and drops a generic one ("Apple Watch").
    var origin: MessageOrigin { MessageOrigin(kind: .watch, name: deviceName) }
}

extension WatchSync {
    /// The watch's bot menu reads or changes a Bot Chat's model and thinking level: done here as the chat's model menu
    /// does it (`ShareSender.chatSettings`), answered with what the chat has afterwards.
    nonisolated fileprivate static func relaySettings(_ settings: WatchRelaySettings, reply: UncheckedReply) {
        Task { @MainActor in
            // As for a message: the iPhone changes a chat on its own current gateway only; the watch may be on another.
            if let gateway = settings.gateway, let current = (try? AccountVault.app.load())?.current, gateway != current {
                reply.call(WatchRelayMessage.reply(error: WatchRelayMessage.otherGatewaySettings))
                return
            }
            guard let roster = AskRoster.read(), let bot = roster.bots.first(where: { $0.profile == settings.profile }) else {
                reply.call(WatchRelayMessage.reply(error: "Open HQ on your iPhone so \(settings.name) appears, then try again."))
                return
            }
            do {
                let state = try await ShareSender().chatSettings(bot: bot, model: settings.model, provider: settings.provider,
                                                                 reasoning: settings.reasoning, roster: roster)
                AppLog.note("watch", settings.reads ? "chat settings read" : "chat settings changed")
                reply.call(WatchRelaySettings.reply(model: state.model, provider: state.provider, reasoning: state.reasoning))
            } catch let failure as ShareFailure {
                AppLog.note("watch", "chat settings not changed (\(failure.name))")
                reply.call(WatchRelayMessage.reply(error: Self.words(failure)))
            } catch {
                reply.call(WatchRelayMessage.reply(error: "Not changed. Open HQ on your iPhone and try again."))
            }
        }
    }

    /// A share's failure as the watch says it: the gateway's own words, or the app's.
    nonisolated static func words(_ failure: ShareFailure) -> String {
        switch failure {
        case .refused(let words) where !words.isEmpty: words
        case .tailscaleOff: failure.message
        case .noChat: "Open this bot in HQ on your iPhone once, then try again."
        case .timedOut: "That took too long. Try again."
        default: "Not changed. Open HQ on your iPhone and try again."
        }
    }
}
