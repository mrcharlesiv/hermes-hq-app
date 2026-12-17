// Alerts (port of the web app's HermesNotifications, HermesPlatform.swift, build 240): the notification center's
// delegate (set before launch finishes, so a tap or an Approve/Deny that cold-launches the app is never dropped), the
// categories, local alerts raised from the gateway socket for every chat but the one on screen (Messages rules), the
// in-app reply peek, the app icon's badge, and where a tapped alert goes. Alert text never reaches AppLog.

@preconcurrency import UserNotifications
import Intents
import UIKit

@MainActor final class NotificationHub: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationHub()

    static let approvalCategory = "DISPATCH_APPROVAL"
    static let localApprovalCategory = "DISPATCH_APPROVAL_LOCAL"

    /// Who a chat's alerts are from, by runtime id and by stored id (AppModel keeps it current).
    struct Entry: Equatable {
        var who: NotificationWho
        var stored: String
        var profile: String
        /// The id the lists' unread markers count this chat by (a bot's chat: its canonical id).
        var badge: String
        /// [all-gateways] Owning gateway account id when the alert comes from a pooled secondary gateway.
        var accountId: String? = nil
        var owner: String? = nil
    }

    /// Opens a chat (stored id, bot profile). Nil until the signed-in app is up: a tap that cold-launched waits in `pending`.
    var ownerForAccountId: ((String) -> String?)?
    var accountIdForOwner: ((String) -> String?)?
    var unambiguousLegacyOwner: (() -> String?)?
    var openChat: ((_ stored: String, _ profile: String?) -> Void)? { didSet { deliverPending() } }
    /// [all-gateways] Opens a chat on a specific gateway account (promoting it seamlessly when needed).
    var openScopedChat: ((_ accountId: String, _ stored: String, _ profile: String?) -> Void)? { didSet { deliverPending() } }
    /// Compatibility observer for old tests/callers; notification actions never invoke it.
    var answerScopedLocal: (([AnyHashable: Any], Bool) async -> Void)?
    /// The bot's face for a profile (for the peek and Communication Notifications), and whether it is the bot's photo
    /// ([photoheads] the peek draws a photo as an app-icon tile and cuts only a head round).
    var face: ((_ profile: String) -> BotFaces.Face?)?
    /// [all-gateways] Scoped face lookup for pooled secondary gateways.
    var scopedFace: ((_ accountId: String, _ profile: String) -> BotFaces.Face?)?
    /// The window the peek drops into.
    var window: (() -> UIWindow?)?
    /// [groups] Whether a stored session id is a group member's hidden turn session (the room alerts its replies itself).
    var isRoomMemberSession: ((_ stored: String) -> Bool)?
    /// A tapped alert came from another gateway account (its push tag): says which, instead of opening a chat (UX study
    /// #262). `chat`: the chat it would have opened (stored id, bot profile), for a switch to that gateway.
    var otherGateway: ((_ account: String, _ chat: (stored: String, profile: String?)?) -> Void)? { didSet { deliverPending() } }
    /// [device-access] Opens a bot's email or text draft (DraftsStore) in its composer: the draft's id.
    var openDraft: ((_ id: String) -> Void)? { didSet { deliverPending() } }
    /// [tasks] A task's alert (`kind: "task"`, pushed or this phone's own due reminder): that task's sheet.
    var openScopedTask: ((String, String, String?) -> Void)? { didSet { deliverPending() } }
    var openTask: ((_ id: String, _ profile: String?) -> Void)? { didSet { deliverPending() } }

    /// A cold launch has one navigation request, not a chat and a task that can replay
    /// in handler-installation order. Carry the push owner until the gateway is known.
    private enum PendingTap {
        case chat(String, String?, String?)
        case task(String, String?, String?)
        case scopedChat(String, String, String?)
    }
    private var pending: PendingTap?
    private var pendingOther: (account: String, chat: (stored: String, profile: String?)?)?
    private var pendingDraft: String?
    private(set) var epoch = 0
    private var localRequestNotices: [String: [String: String]] = [:]
    private var withdrawnNotices = Set<String>()
    private var seen = Set<String>()
    private var order: [String] = []
    /// The chat on screen (nil on a list), by runtime id and by stored id.
    var viewing: String?
    var viewingStored: String?
    private weak var directoryClient: (any GatewayClient)?
    private var directory: [String: Entry] = [:]
    private var directoryOrder: [String] = []
    private var badge = NotificationBadge()
    private(set) var badgeCount = 0
    private var savedFaces: [String: Int] = [:]

    // MARK: Launch

    func install() {
        #if DEBUG
        // UI tests: Settings › Notifications as on a fresh install (all on, previews on, setup not yet offered).
        if UserDefaults.standard.bool(forKey: "HQDebugResetNotificationPrefs") {
            for key in [NotificationPrefs.key, NotificationPrefs.bannersKey, "hermes.pushSetup.offeredLevel", AddOnUpdate.byHandKey, PluginUpdateReminder.autoCheckOffKey] { UserDefaults.standard.removeObject(forKey: key) }
            // [addon-reminder] and every account's quiet reminder
            for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("push.addOnReminder.") {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        #endif
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(Set(Self.categories()))
    }

    static func categories() -> [UNNotificationCategory] {
        // No notification transport has a one-use answer capability bound to the exact
        // owner, request incarnation, command digest and expiry. All alerts are review-only.
        return [UNNotificationCategory(identifier: approvalCategory, actions: [], intentIdentifiers: [], options: []),
                UNNotificationCategory(identifier: localApprovalCategory, actions: [], intentIdentifiers: [], options: [])]
    }

    /// [tasks] A task push reached the app: the Tasks list reads again.
    static let taskPushed = Notification.Name("hq.tasks.pushed")

    private func deliverPending() {
        switch pending {
        case let .chat(stored, profile, account):
            if let openChat {
                if let account, let accountIdForOwner {
                    guard let accountId = accountIdForOwner(account) else { pending = nil; return }
                    guard let openScopedChat else { return }
                    pending = nil
                    openScopedChat(accountId, stored, profile)
                } else if let account, let owner = PushRegistrar.shared.owner, account != owner {
                    pending = nil
                    pendingOther = (account, (stored, profile))
                } else { pending = nil; openChat(stored, profile) }
            }
        case let .task(id, profile, account):
            if let openTask {
                if let account, let accountIdForOwner {
                    guard let accountId = accountIdForOwner(account) else { pending = nil; return }
                    guard let openScopedTask else { return }
                    pending = nil
                    openScopedTask(accountId, id, profile)
                } else if let account, let owner = PushRegistrar.shared.owner, account != owner {
                    pending = nil
                    pendingOther = (account, nil)
                } else { pending = nil; openTask(id, profile) }
            }
        case let .scopedChat(accountId, stored, profile):
            if let openScopedChat {
                pending = nil
                openScopedChat(accountId, stored, profile)
            }
        case nil: break
        }
        if let pendingOther, let otherGateway { self.pendingOther = nil; otherGateway(pendingOther.account, pendingOther.chat) }
        if let pendingDraft, let openDraft { self.pendingDraft = nil; openDraft(pendingDraft) }
    }

    // MARK: Directory

    func bindDirectory(to client: any GatewayClient) {
        guard directoryClient !== client else { return }
        directoryClient = client
        directory.removeAll()
        directoryOrder.removeAll()
    }

    func label(runtime: String?, entry: Entry) {
        for key in [runtime, entry.stored].compactMap({ $0 }) where NotificationRules.valid(key) {
            if directory[key] == entry { continue }
            directoryOrder.removeAll { $0 == key }
            directory[key] = entry
            directoryOrder.append(key)
        }
        while directoryOrder.count > 512 { directory[directoryOrder.removeFirst()] = nil }
    }

    func entry(_ session: String, profile: String? = nil, stored: String? = nil) -> Entry? {
        guard let entry = directory[session], profile == nil || entry.profile == profile,
              stored == nil || entry.stored == stored else { return nil }
        return entry
    }

    private static let savedFacesKey = "hqn.pushFaces.signatures"
    private var persistsFaceSignatures = false

    /// [battery] Load persisted face signatures on the shared singleton so unchanged bot faces aren't re-rendered and
    /// written to Keychain on every launch (fresh test instances stay isolated in memory).
    private func ensurePersistedFacesLoaded() {
        guard self === Self.shared, !persistsFaceSignatures else { return }
        persistsFaceSignatures = true
        if let saved = UserDefaults.standard.dictionary(forKey: Self.savedFacesKey) as? [String: Int] {
            for (k, v) in saved where savedFaces[k] == nil { savedFaces[k] = v }
        }
    }

    /// The bot's round face for pushed alerts, saved where the extension reads it (by account and profile).
    /// `signature` names what the face is drawn from (its head record): an unchanged bot is never drawn or written again.
    func saveFace(profile: String, signature: Int, account: String?, image: () -> UIImage?) {
        guard let account, !profile.isEmpty else { return }
        ensurePersistedFacesLoaded()
        let key = account + "\n" + profile
        guard savedFaces[key] != signature, let png = Self.roundPNG(image()) else { return }
        if PushFaces.save(png, account: account, profile: profile) {
            savedFaces[key] = signature
            if persistsFaceSignatures { UserDefaults.standard.set(savedFaces, forKey: Self.savedFacesKey) }
        }
    }

    /// [photoheads] Whether `saveFace` would draw and write this face (false: already saved as it is).
    func needsFace(profile: String, signature: Int, account: String) -> Bool {
        ensurePersistedFacesLoaded()
        return !profile.isEmpty && savedFaces[account + "\n" + profile] != signature
    }

    static func roundPNG(_ image: UIImage?) -> Data? {
        guard let image else { return nil }
        let size = CGSize(width: dp(120), height: dp(120)), rect = CGRect(origin: .zero, size: size)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).pngData { _ in
            UIBezierPath(ovalIn: rect).addClip()
            image.draw(in: rect)
        }
    }

    // MARK: Badge

    /// The lists' unread markers (Bots tab + Sessions tab ids): the icon's badge.
    func setUnread(_ ids: [String]) {
        let prefs = NotificationPrefs.load()
        badge.markers(ids, enabled: prefs.enabled, active: UIApplication.shared.applicationState == .active)
        applyBadge(prefs.enabled ? badge.count : 0)
    }

    func becameActive() {
        badge.becameActive()
        applyBadge(NotificationPrefs.load().enabled ? badge.count : 0)
    }

    private var badgeTask: Task<Void, Never>?

    private func applyBadge(_ count: Int) {
        guard count != badgeCount else { return }
        badgeCount = count
        guard badgeTask == nil else { return }
        badgeTask = Task { @MainActor [weak self] in
            var applied = -1
            while let self, applied != self.badgeCount {
                let target = self.badgeCount
                applied = target
                try? await UNUserNotificationCenter.current().setBadgeCount(target)
            }
            self?.badgeTask = nil
        }
    }

    // MARK: Local alerts

    var remoteDelivers: (String, String?) -> Bool = { PushRegistrar.shared.delivers($0, owner: $1) }
    /// A deterministic local-delivery seam for notification policy tests.
    var socketAlert: ((String, String, String, Entry?) -> Void)?
    var delivery: ((UNNotificationRequest) async throws -> Void)?
    var authorization: (() async -> Bool)?
    var deliveredInventory: (() async -> [UNNotificationRequest])?
    var removeDelivered: (([String]) -> Void)?

    private func deliveredRequests() async -> [UNNotificationRequest] {
        if let deliveredInventory { return await deliveredInventory() }
        return await UNUserNotificationCenter.current().deliveredNotifications().map(\.request)
    }

    private func removeDeliveredRequests(_ ids: [String]) {
        if let removeDelivered { removeDelivered(ids) }
        else { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids) }
    }

    private func postSocket(kind: String, session: String, id: String, text: String, entry: Entry?) {
        if let socketAlert { socketAlert(kind, session, id, entry); return }
        let current = epoch
        Task { _ = await self.post(kind: kind, session: session, id: id, text: text, entry: entry, epoch: current) }
    }

    private var fallbackTasks: [String: Task<Void, Never>] = [:]
    private var fallbackReplies: [String: String] = [:]
    private var recentReplies: [String: Date] = [:]
    private func replyKey(owner: String, profile: String, stored: String, body: String) -> String {
        NotificationScope.thread(owner: owner, profile: profile, stored: stored) + ":" + NotificationText.preview(body)
    }
    /// A bounded correlation window; only a matching reply (not another same-chat kind)
    /// cancels a waiting socket peek. Payloads without event IDs use normalized preview.
    func observedReply(owner: String, profile: String, stored: String, body: String) -> Bool {
        recentReplies = recentReplies.filter { Date().timeIntervalSince($0.value) < 60 }
        let key = replyKey(owner: owner, profile: profile, stored: stored, body: body)
        let duplicate = recentReplies[key] != nil
        if recentReplies.count >= 256 { recentReplies.removeAll() }
        recentReplies[key] = Date()
        let scope = NotificationScope.thread(owner: owner, profile: profile, stored: stored)
        if fallbackReplies[scope] == key { cancelFallback(owner: owner, profile: profile, stored: stored) }
        return duplicate
    }
    var fallbackDelay: Duration = .seconds(20)
    var foreground: () -> Bool = { ViewingBeat.inFront }
    var fallbackPeek: ((Entry, String) -> Void)?
    private var fallbackBackgroundObserver: NSObjectProtocol?

    func cancelFallback(owner: String, profile: String, stored: String) {
        let scope = NotificationScope.thread(owner: owner, profile: profile, stored: stored)
        fallbackTasks.removeValue(forKey: scope)?.cancel()
    }

    private func scheduleFallback(runtime: String, text: String, entry: Entry?) {
        guard foreground(), let entry, let owner = entry.owner, let accountId = entry.accountId,
              accountIdForOwner?(owner) == accountId,
              !(directoryClient?.account.id == accountId && (viewing == runtime || viewingStored == entry.stored)),
              let generation = PushRegistrar.shared.loginGeneration(owner) else { return }
        if fallbackBackgroundObserver == nil {
            fallbackBackgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.fallbackTasks.values.forEach { $0.cancel() }
                    self?.fallbackTasks.removeAll()
                }
            }
        }
        guard !GroupPrompt.isRoomPass(text),
              !(directoryClient?.account.id == accountId && isRoomMemberSession?(entry.stored) == true) else { return }
        let scope = NotificationScope.thread(owner: owner, profile: entry.profile, stored: entry.stored)
        let reply = replyKey(owner: owner, profile: entry.profile, stored: entry.stored, body: text)
        guard recentReplies[reply].map({ Date().timeIntervalSince($0) < 60 }) != true else { return }
        fallbackReplies[scope] = reply
        fallbackTasks.removeValue(forKey: scope)?.cancel()
        let deadline = Date().addingTimeInterval(60)
        let admitted = epoch
        fallbackTasks[scope] = Task { [weak self] in
            guard let self else { return }
            do { try await Task.sleep(for: self.fallbackDelay) } catch { return }
            guard !Task.isCancelled, self.foreground(), self.epoch == admitted, Date() < deadline,
                  self.accountIdForOwner?(owner) == accountId,
                  PushRegistrar.shared.loginGeneration(owner) == generation else { return }
            self.fallbackTasks[scope] = nil
            self.recentReplies[reply] = Date()
            let prefs = NotificationPrefs.load()
            guard prefs.enabled, prefs.kinds["turnDone"] != false, NotificationPrefs.banners(),
                  !(self.directoryClient?.account.id == accountId && (self.viewing == runtime || self.viewingStored == entry.stored)),
                  BotMutes.allows(kind: "message.complete", account: owner, profile: entry.profile, mutes: BotMutes.stored()),
                  ProjectMutes.allows(kind: "message.complete", account: owner, session: entry.stored, levels: ProjectMutes.stored()) else { return }
            let copy = Self.peekCopy(entry: entry, body: text, previews: prefs.previews)
            if let fallbackPeek = self.fallbackPeek { fallbackPeek(entry, copy.body) }
            else { self.showPeek(name: copy.title, body: text, entry: entry) }
        }
    }

    /// A frame's event from the gateway socket for a chat the directory knows (`runtime`): a finished or failed reply.
    func observeTurnEnd(runtime: String, seq: Int?, failed: Bool, text: String, entry: Entry?) {
        let kind = failed ? "turnError" : "message.complete"
        let scope = NotificationScope.thread(owner: entry?.owner ?? PushRegistrar.shared.owner ?? "",
                                             profile: entry?.profile ?? "", stored: entry?.stored ?? runtime)
        let key = "\(scope):\(runtime):\(seq.map(String.init) ?? String(text.hashValue)):\(kind)"
        guard remember(key) else { return }
        // Once the gateway's push plugin delivers these, local copies would duplicate them (its push still peeks here).
        guard !remoteDelivers(kind, entry?.owner ?? PushRegistrar.shared.owner) else {
            if !failed { scheduleFallback(runtime: runtime, text: NotificationText.preview(text), entry: entry) }
            AppLog.trace("notify", "local \(kind) \(AppLog.tag(runtime)) skipped: push plugin delivers it")
            return
        }
        let session = entry?.stored ?? runtime
        guard NotificationRules.shouldPost(session: session, active: UIApplication.shared.applicationState == .active,
                                           viewing: viewing ?? viewingStored, viewingStored: viewingStored),
              runtime != viewing else { return }
        let shown = failed ? text : NotificationText.preview(text)
        postSocket(kind: kind, session: session, id: key, text: shown, entry: entry)
    }

    /// [all-gateways] A finished or failed reply observed on a pooled secondary gateway's WebSocket.
    /// Secondary sockets defer to that owner's APNs registration. Without a relay,
    /// the local fallback uses the same owner/session/event key as a primary socket.
    func observeSecondaryTurnEnd(accountId: String, runtime: String, seq: Int?, failed: Bool, text: String, entry: Entry) {
        let kind = failed ? "turnError" : "message.complete"
        let scope = NotificationScope.thread(owner: entry.owner ?? "", profile: entry.profile, stored: entry.stored)
        let key = "\(scope):\(runtime):\(seq.map(String.init) ?? String(text.hashValue)):\(kind)"
        guard remember(key) else { return }
        if remoteDelivers(kind, entry.owner) {
            if !failed { scheduleFallback(runtime: runtime, text: NotificationText.preview(text), entry: entry) }
            return
        }
        let session = entry.stored.isEmpty ? runtime : entry.stored
        let shown = failed ? text : NotificationText.preview(text)
        postSocket(kind: kind, session: session, id: key, text: shown, entry: entry)
    }

    /// [v0.23.6] Active claim ownership per notification key (`notification.show` / `notification.clear`).
    private(set) var claimStore = NotificationClaimStore()

    /// [settings] [v0.23.6] Track claim ownership on `notification.show` and post credit alerts when backgrounded.
    func observeNotificationShow(key: String, sessionId: String? = nil, id: String? = nil, text: String,
                                 detail: String? = nil, level: String? = nil) {
        let marker = "credits:\(key):\(id ?? String(text.hashValue))"
        _ = claimStore.show(key: key, sessionId: sessionId, id: id, text: text, detail: detail, level: level, deliveredId: marker)
        observeCredits(key: key, id: id, text: text)
    }

    /// [v0.23.6] Withdraw session or account claims on `notification.clear`; dismiss delivered alerts only when no owner remains.
    func observeNotificationClear(key: String, sessionId: String? = nil, scope: NotificationClearScope?) {
        let outcome = claimStore.clear(key: key, sessionId: sessionId, scope: scope)
        if case .cleared(let ids) = outcome, !ids.isEmpty {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: Array(ids))
        }
    }

    /// [settings] Credits paused or restored (`notification.show` with key `credits.depleted` / `credits.restored`): an alert
    /// while the app is not in front (in front, the person is looking; docs/spec/3x-settings.md §15c).
    func observeCredits(key: String, id: String?, text: String) {
        guard Self.creditKeys.contains(key), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let marker = "credits:\(key):\(id ?? String(text.hashValue))"
        guard remember(marker), !PushRegistrar.shared.delivers("credits"),
              UIApplication.shared.applicationState != .active else { return }
        let current = epoch
        Task { _ = await self.post(kind: "credits", session: "", id: marker, title: "Credits", about: text, epoch: current) }
    }
    nonisolated static let creditKeys: Set<String> = ["credits.depleted", "credits.restored"]

    /// [settings] A background process of a chat finished (spec §15b): an alert unless that chat is on screen and the app in front.
    func observeBackground(processId: String, runtime: String, stored: String?, text: String, entry: Entry?) {
        guard remember("background:\(processId)"), !PushRegistrar.shared.delivers("backgroundDone") else { return }
        let session = entry?.stored ?? stored ?? runtime
        guard NotificationRules.shouldPost(session: session, active: UIApplication.shared.applicationState == .active,
                                           viewing: viewing ?? viewingStored, viewingStored: viewingStored) else { return }
        let current = epoch
        Task { _ = await self.post(kind: "backgroundDone", session: session, id: "background-" + processId, text: text, entry: entry, epoch: current) }
    }

    /// A request the app holds for a chat (approval, question, password): it alerts when that chat isn't on screen.
    func observeRequest(id: String, kind: PromptKind, runtime: String, params: JSONValue, entry: Entry?) {
        guard remember("request:\(entry?.owner ?? ""):\(params["request_id"]?.string ?? id)") else { return }
        let alertKind = kind == .approval ? "approval.request" : "input"
        if PushRegistrar.shared.delivers(alertKind, owner: entry?.owner) { return }
        let session = entry?.stored ?? runtime
        guard NotificationRules.shouldPost(session: session, active: UIApplication.shared.applicationState == .active,
                                           viewing: viewing ?? viewingStored, viewingStored: viewingStored),
              runtime != viewing else { return }
        let text: String, about: String
        switch kind {
        case .approval:
            switch params["kind"]?.string {
            case "access":
                let path = NotificationText.preview(params["path"]?.string ?? "")
                text = path.isEmpty ? "Folder access needed" : "Folder access needed: \(path)"
                about = NotificationText.preview(params["risk"]?.string ?? params["description"]?.string ?? "")
            case "network":
                let site = NotificationText.preview(params["label"]?.string ?? params["host"]?.string ?? "")
                text = site.isEmpty ? "Website access needed" : "Website access needed: \(site)"
                about = NotificationText.preview(params["risk"]?.string ?? params["description"]?.string ?? "")
            default:
                text = NotificationText.commandSummary(params["command"]?.string ?? "")
                about = NotificationText.preview(params["description"]?.string ?? "")
            }
        case .clarify:
            text = NotificationText.preview(params["questions"]?.array?.first?["question"]?.string ?? params["question"]?.string ?? "")
            about = ""
        default:
            text = NotificationText.preview(NotificationText.valueRequestLine(kind, params: params))
            about = ""
        }
        let current = epoch
        let approvalInfo = kind == .approval ? LocalApprovalIdentity.fields(params: params, runtime: runtime,
            generation: entry?.owner.flatMap { PushRegistrar.shared.loginGeneration($0) }) : [:]
        let immutable = approvalInfo["request"] ?? ""
        let notice = "request-" + (entry?.owner ?? "") + ":" + (immutable.isEmpty ? id : immutable)
        if let owner = entry?.owner { localRequestNotices[owner, default: [:]][id] = notice }
        Task { _ = await self.post(kind: alertKind, session: runtime, id: notice, text: text, about: about,
                                   request: immutable, entry: entry, approvalInfo: approvalInfo, epoch: current) }
    }

    private func withdrawalKey(_ id: String, owner: String?, generation: String? = nil) -> String {
        guard let owner else { return "epoch:\(epoch)\n" + id }
        return owner + "\n" + (generation ?? PushRegistrar.shared.loginGeneration(owner) ?? "retired") + "\n" + id
    }

    private func remember(_ key: String) -> Bool {
        guard !seen.contains(key) else { return false }
        seen.insert(key); order.append(key)
        if order.count > 512 { seen.remove(order.removeFirst()) }
        return true
    }

    /// One local alert. `text` is what it previews (a reply, question, command or failure reason); `title`/`about` are
    /// the Settings test's own words or an approval's description.
    @discardableResult
    func post(kind: String, session: String, id: String = UUID().uuidString, title: String? = nil, text: String? = nil,
              about: String? = nil, request: String = "", entry: Entry? = nil, approvalInfo: [String: String] = [:], epoch: Int? = nil) async -> Bool {
        let observed = epoch ?? self.epoch
        var scopedEntry = entry ?? directory[session]
        if scopedEntry?.accountId == nil { scopedEntry?.accountId = directoryClient?.account.id }
        if scopedEntry?.owner == nil { scopedEntry?.owner = PushRegistrar.shared.owner }
        let postingAccount = scopedEntry?.accountId ?? directoryClient?.account.id
        let postingOwner = scopedEntry?.owner ?? PushRegistrar.shared.owner
        let postingGeneration = postingOwner.flatMap { PushRegistrar.shared.loginGeneration($0) }
        let prefs = NotificationPrefs.load()
        guard kind == "test" || prefs.allows(NotificationPrefs.preference(kind)) else {
            AppLog.trace("notify", "\(kind) \(AppLog.tag(session)) skipped: preference off")
            return false
        }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard NotificationText.mayPost(observed: observed, current: self.epoch),
              postingOwner == nil || (postingGeneration != nil && postingGeneration == postingOwner.flatMap({ PushRegistrar.shared.loginGeneration($0) })) else {
            AppLog.trace("notify", "\(kind) \(AppLog.tag(session)) skipped: sign-out epoch changed mid-post")
            return false
        }
        let active = UIApplication.shared.applicationState == .active
        let entry = scopedEntry
        // Per-bot Mute on this iPhone: a muted bot's finished replies neither alert nor peek; approvals still do.
        guard postingOwner.map({ BotMutes.allows(kind: kind, account: $0, profile: entry?.profile ?? "", mutes: BotMutes.stored()) }) ?? BotMuteCenter.shared.allows(kind: kind, profile: entry?.profile ?? "") else {
            AppLog.note("notify", "muted \(kind) \(AppLog.tag(session))")
            return false
        }
        // [project-mute] The chat's project is on Only When It Needs Me or Mute: no alert and no peek for what it quiets.
        guard postingOwner.map({ ProjectMutes.allows(kind: kind, account: $0, session: entry?.stored ?? session, levels: ProjectMutes.stored()) }) ?? ProjectMuteCenter.shared.allows(kind: kind, session: entry?.stored ?? session) else {
            AppLog.note("notify", "project quiets \(kind) \(AppLog.tag(session))")
            return false
        }
        let authorized = await authorization?() ?? (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional)
        guard postingOwner == nil || (postingGeneration != nil && postingGeneration == postingOwner.flatMap({ PushRegistrar.shared.loginGeneration($0) })) else { return false }
        guard authorized else {
            // No permission: inside the app a reply still peeks.
            AppLog.trace("notify", "\(kind) \(AppLog.tag(session)) skipped: not authorized")
            if kind == "message.complete", active, let entry { showPeek(name: entry.who.sender, body: text ?? "", entry: entry) }
            return false
        }
        let copy = NotificationText.notification(kind: kind, who: entry?.who, text: text, title: title, body: about,
                                                 previews: prefs.previews)
        let content = UNMutableNotificationContent()
        content.title = copy.title
        content.subtitle = copy.subtitle
        content.body = copy.body
        content.sound = .default
        content.interruptionLevel = .active
        content.relevanceScore = NotificationRules.relevance(kind: kind, session: session, viewing: viewingStored)
        let stored = entry?.stored ?? session
        let entryAccountId = postingAccount
        if !session.isEmpty, let postingOwner {
            content.threadIdentifier = NotificationScope.thread(owner: postingOwner, profile: entry?.profile ?? "", stored: stored)
        }
        content.userInfo = NotificationText.localInfo(session: session, stored: stored, request: request, kind: kind,
                                                      profile: entry?.profile ?? "", accountId: entryAccountId, owner: postingOwner)
        for (key, value) in approvalInfo { content.userInfo[key] = value }
        // Local socket alerts are review-only. A complete authenticated, immutable
        // capability is not supplied by the current producer; never offer answer buttons.
        content.categoryIdentifier = ""
        let chat = entry?.badge ?? stored
        if prefs.enabled, badge.alert(kind: kind, chat: chat, active: active) {
            content.badge = NSNumber(value: badge.count)
            badgeCount = badge.count
        }
        var final: UNNotificationContent = content
        let resolvedFace: BotFaces.Face? = entry.flatMap { e in
            if let aid = e.accountId { return scopedFace?(aid, e.profile) }
            return face?(e.profile)
        }
        let png = resolvedFace.flatMap { Self.roundPNG($0.image) }   // [intents] made once: the alert's and the donation's
        if let entry, !entry.who.sender.isEmpty, let png {
            let who = NotificationText.sanitized(entry.who)
            let name = !who.group.isEmpty ? who.group : copy.subtitle
            final = PushFaces.message(content, sender: who.sender, profile: entry.profile, face: png, chat: name, conversation: stored)
        }
        donateConversation(kind: kind, entry: entry, subtitle: copy.subtitle, stored: stored, face: png)   // [intents] not waited for
        do {
            guard !withdrawnNotices.contains(withdrawalKey(id, owner: postingOwner, generation: postingGeneration)) else { return false }
            let notification = UNNotificationRequest(identifier: id, content: final, trigger: nil)
            if let delivery { try await delivery(notification) }
            else { try await center.add(notification) }
            guard !withdrawnNotices.contains(withdrawalKey(id, owner: postingOwner, generation: postingGeneration)), postingOwner == nil || (postingGeneration != nil && postingGeneration == postingOwner.flatMap({ PushRegistrar.shared.loginGeneration($0) })) else {
                center.removePendingNotificationRequests(withIdentifiers: [id])
                removeDeliveredRequests([id])
                return false
            }
            AppLog.note("notify", "posted \(kind) \(AppLog.tag(session))")
            return true
        } catch {
            AppLog.swallowed("notify", "post \(kind) \(AppLog.tag(session))", error)
            return false
        }
    }

    // MARK: Peek

    static func peekCopy(entry: Entry, body: String, previews: Bool) -> NotificationCopy {
        NotificationText.notification(kind: "message.complete", who: entry.who, text: body, previews: previews)
    }

    private func showPeek(name: String, body: String, entry: Entry) {
        guard NotificationPrefs.banners(), let window = window?() else { return }
        let copy = Self.peekCopy(entry: entry, body: body, previews: NotificationPrefs.load().previews)
        let resolvedFace = entry.accountId == nil ? face?(entry.profile) : entry.accountId.flatMap { scopedFace?($0, entry.profile) }
        let alert = PeekAlert(name: copy.title, body: copy.body, chat: copy.subtitle,
                              session: entry.stored, profile: entry.profile, accountId: entry.accountId, face: resolvedFace)
        PresenceNotice.shared.dismiss(up: true)   // [presence] one banner at the banner spot: the newer one wins
        showRoutePeek(alert, in: window)
        AppLog.note("notify", "peek")
    }

    private func showRoutePeek(_ alert: PeekAlert, in window: UIWindow) {
        let client = directoryClient
        ReplyPeek.shared.show(alert, in: window) { [weak self, weak client] alert in
            self?.tappedPeek(alert, originatingClient: client)
        }
    }

    func tappedPeek(_ alert: PeekAlert, originatingClient: (any GatewayClient)?) {
        if let accountId = alert.accountId {
            guard accountIdForOwner != nil else { return }
            openScoped(accountId: accountId, stored: alert.session, profile: alert.profile)
        } else {
            guard let originatingClient, directoryClient === originatingClient else { return }
            open(alert.session, profile: alert.profile)
        }
    }

    // MARK: Sign-out

    func clear(owner: String) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let pendingRequests = await center.pendingNotificationRequests()
        func belongs(_ info: [AnyHashable: Any]) -> Bool {
            let opened = PushSeal.trustedOpened(info, ownedKeys: PushSealKeys.owned(), locked: PushSealKeys.locked())
            guard info["seal"] == nil || !opened.isEmpty else { return false }
            return NotificationRules.account(opened) == owner ||
                (NotificationRules.account(opened) == nil && NotificationRules.target(opened) != nil && unambiguousLegacyOwner?() == owner)
        }
        center.removeDeliveredNotifications(withIdentifiers: delivered.filter { belongs($0.request.content.userInfo) }.map { $0.request.identifier })
        center.removePendingNotificationRequests(withIdentifiers: pendingRequests.filter { belongs($0.content.userInfo) }.map(\.identifier))
        directory = directory.filter { $0.value.owner != owner }
        directoryOrder.removeAll { directory[$0] == nil }
        localRequestNotices[owner] = nil
        withdrawnNotices = withdrawnNotices.filter { !$0.hasPrefix(owner + "\n") }
        // Do not reset another owner's badge, viewing state, donation or notification inventory.
    }

    func clear() {
        epoch += 1
        directoryClient = nil
        seen.removeAll(); order.removeAll(); directory.removeAll(); directoryOrder.removeAll(); savedFaces.removeAll()
        badge = NotificationBadge(); badgeCount = 0; pending = nil; pendingOther = nil; pendingDraft = nil; viewing = nil; viewingStored = nil
        ReplyPeek.shared.dismiss(up: true)
        INInteraction.deleteAll { _ in }
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests(); center.removeAllDeliveredNotifications()
        Task { try? await center.setBadgeCount(0) }
    }

    /// An approval answered anywhere (the plugin's silent settle push): its alert, saved answer and notice go.
    func settle(request: String, owner: String? = nil) async {
        guard let owner = owner ?? unambiguousLegacyOwner?() else { return }
        PushRegistrar.shared.withdraw(request, owner: owner)
        withdrawnNotices.insert(withdrawalKey("request-" + owner + ":" + request, owner: owner))
        if withdrawnNotices.count > 512 { withdrawnNotices = Set(withdrawnNotices.sorted().suffix(256)) }
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications().filter {
            let info = PushSeal.trustedOpened($0.request.content.userInfo, ownedKeys: PushSealKeys.owned(), locked: PushSealKeys.locked())
            let remote = info["dispatch"] as? [String: Any]
            return NotificationRules.account(info) == owner && ((remote?["request"] as? String) ?? (info["request"] as? String)) == request
        }.map { $0.request.identifier }
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// UX study #257: requests the app held that went (answered here or elsewhere, withdrawn, expired): their local
    /// alerts (`request-<id>`) leave Notification Center, so no stale Approve is left to tap.
    func aliasLocalRequest(owner: String, previous: String, current: String) {
        if let notice = localRequestNotices[owner]?.removeValue(forKey: previous) {
            localRequestNotices[owner, default: [:]][current] = notice
        }
    }

    func withdrawLocal(requests: Set<String>, owner: String? = nil) {
        guard !requests.isEmpty, let owner = owner ?? unambiguousLegacyOwner?() else { return }
        let ids = requests.compactMap { localRequestNotices[owner]?.removeValue(forKey: $0) }
        withdrawnNotices.formUnion(ids.map { withdrawalKey($0, owner: owner) })
        if withdrawnNotices.count > 512 { withdrawnNotices = Set(withdrawnNotices.sorted().suffix(256)) }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
    }

    /// A chat came on screen: withdraw its delivered alerts.
    func withdrawDelivered(thread: String) {
        guard NotificationRules.valid(thread), let owner = PushRegistrar.shared.owner,
              let profile = directory[thread]?.profile else { return }
        Task { await withdrawDeliveredNow(thread: thread, owner: owner, profile: profile) }
    }

    /// Match canonical threads and payload-qualified legacy alerts. Never remove by
    /// raw session alone: another gateway can have exactly the same session id.
    func withdrawDeliveredNow(thread: String, owner: String? = nil, profile: String? = nil) async {
        guard NotificationRules.valid(thread), let owner = owner ?? PushRegistrar.shared.owner,
              let profile = profile ?? directory[thread]?.profile else { return }
        cancelFallback(owner: owner, profile: profile, stored: thread)
        let ids = await deliveredRequests().filter {
            let content = $0.content
            var info = PushSeal.trustedOpened(content.userInfo, ownedKeys: PushSealKeys.owned(), locked: PushSealKeys.locked())
            guard !info.isEmpty else { return false }
            if NotificationRules.account(info) == nil {
                if let accountId = info["gatewayAccountId"] as? String {
                    if accountIdForOwner?(owner) == accountId { info["account"] = owner }
                } else if unambiguousLegacyOwner?() == owner {
                    info["account"] = owner
                }
            }
            return NotificationScope.matches(info: info, thread: content.threadIdentifier,
                                             owner: owner, profile: profile, stored: thread)
        }.map(\.identifier)
        if !ids.isEmpty { removeDeliveredRequests(ids) }
        AppLog.note("notify", "read: \(ids.count) withdrawn")
    }

    // MARK: Delegate

    // The completion-handler forms, finished on the main thread: with the async forms Swift calls UIKit's completion from
    // a background thread, and UIKit raises "Call must be made on main thread" (a tapped alert crashed the app).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        let box = UnsafeTransfer((notification, completionHandler))
        DispatchQueue.main.async {
            MainActor.assumeIsolated { box.value.1(self.present(box.value.0)) }
        }
    }

    private func present(_ notification: UNNotification) -> UNNotificationPresentationOptions {
        let content = notification.request.content
        // [device-access] A bot's draft waiting on this phone (DraftsStore): always shown, it's for no chat.
        if !(notification.request.trigger is UNPushNotificationTrigger), content.userInfo["deviceDraft"] is String { return [.banner, .list, .sound] }
        // [update-flow] A Hermes update ended while its sheet wasn't on screen: always shown.
        if !(notification.request.trigger is UNPushNotificationTrigger), content.userInfo[HermesUpdate.alertKey] is String { return [.banner, .list, .sound] }
        // [phone-calls] The assistant on a call asks something, or background time ran out: always shown (the call's
        // sheet wasn't on screen when it was posted).
        if !(notification.request.trigger is UNPushNotificationTrigger), content.userInfo[PhoneAlerts.alertKey] is String { return [.banner, .list, .sound] }
        let info = PushSeal.trustedOpened(content.userInfo, ownedKeys: PushSealKeys.owned(), locked: PushSealKeys.locked())
        guard !info.isEmpty else { return [] }
        if notification.request.trigger is UNPushNotificationTrigger, info["dispatch"] == nil { return [] }
        let kind: String
        let muteKind: String
        if let remote = info["dispatch"] as? [String: Any] {
            if ["turnDone", "message.complete"].contains(remote["kind"] as? String ?? ""),
               let owner = remote["account"] as? String, let profile = remote["profile"] as? String,
               let stored = remote["session"] as? String {
                if observedReply(owner: owner, profile: profile, stored: stored, body: content.body) { return [.list, .badge] }
            }
            // [device-access] A bot's request reached the app on screen as a presented push (the add-on sends it silent;
            // a simulator only delivers it with words): answered, never shown.
            if remote["kind"] as? String == "device" {
                Task { await DeviceAccessCenter.shared.woke(owner: remote["account"] as? String) }
                return []
            }
            // Issue 784: a chat read on another device reached the app on screen as a presented push (silent from the
            // add-on; a simulator only delivers it with words): its alerts go, and nothing shows.
            if remote["kind"] as? String == "read" {
                if let session = remote["session"] as? String, let owner = remote["account"] as? String,
                   let profile = remote["profile"] as? String {
                    Task { await self.withdrawDeliveredNow(thread: session, owner: owner, profile: profile) }
                }
                return []
            }
            // [tasks] The list changed on the computer: read it again (the alert still shows).
            if remote["kind"] as? String == "task" { NotificationCenter.default.post(name: NotificationHub.taskPushed, object: nil) }
            if remote["settled"] as? Bool == true {
                let request = remote["request"] as? String ?? ""
                Task { await self.settle(request: request, owner: remote["account"] as? String) }
                return []
            }
            // UX study #261: its real kind, so only a finished reply borrows the peek (questions keep iOS's banner).
            kind = NotificationRules.pushedKind(remote)
            muteKind = BotMutes.pushKind(remote)
        } else {
            kind = info["kind"] as? String ?? ""
            muteKind = kind
        }
        // Resolve ownership below before applying viewing or mute rules; focus is not ownership.
        let target = NotificationRules.target(info)
        let session = target?.session ?? ""
        // Only local notifications carry a trusted gateway id. Remote taps use the push owner check.
        let resolvedAccountId = NotificationRules.account(info).flatMap { accountIdForOwner?($0) }
            ?? (notification.request.trigger is UNPushNotificationTrigger ? nil : info["gatewayAccountId"] as? String)
        let gatewayAccountId = resolvedAccountId == directoryClient?.account.id ? nil : resolvedAccountId
        // Per-bot Mute: a muted bot's finished reply shows nothing while the app is open (the extension already made it quiet).
        if let owner = NotificationRules.account(info), let profile = target?.profile,
           !BotMutes.allows(kind: muteKind, account: owner, profile: profile, mutes: BotMutes.stored()) { return [] }
        if let profile = target?.profile ?? (gatewayAccountId == nil ? directory[session]?.profile : nil), NotificationRules.account(info) == nil, !BotMuteCenter.shared.allows(kind: muteKind, profile: profile) {
            AppLog.trace("notify", "incoming \(kind) \(AppLog.tag(session)) presented as nothing: bot muted")
            return []
        }
        // [project-mute] As a muted bot's: the extension already made it quiet, and it shows nothing in the open app.
        if !(NotificationRules.account(info).map { ProjectMutes.allows(kind: muteKind, account: $0, session: session, levels: ProjectMutes.stored()) } ?? ProjectMuteCenter.shared.allows(kind: muteKind, session: session)) {
            AppLog.trace("notify", "incoming \(kind) \(AppLog.tag(session)) presented as nothing: project quiets it")
            return []
        }
        // [mac] Stress test 2026-10-28 #31: a Mac app runs while another app is in front, where the window (and a peek in
        // it) goes unseen: only the frontmost app counts as looking, so a covered one gets the system's banner. iOS asks
        // here only while the app is on screen.
        // [viewing] 2026-11-19: UIKit's state stays "active" on the Mac with another app in front (measured), so the
        // Mac's own frontmost state is asked; a covered window showed nothing for its chat's replies.
        let looking = !DeviceWord.isMac || ViewingBeat.inFront
        // [all-gateways] A secondary gateway's alert never matches the primary gateway's currently viewed chat.
        if gatewayAccountId == nil {
            guard NotificationRules.shouldPost(session: session, active: looking, viewing: viewing ?? viewingStored, viewingStored: viewingStored)
            else {
                AppLog.trace("notify", "incoming \(kind) \(AppLog.tag(session)) presented as nothing: chat on screen")
                return []
            }
        }
        // [groups] A room member's hidden session: its reply is the room's, which the app alerts itself (and never for a
        // "(pass)"), so the add-on's push for it shows nothing. A "(pass)" pushed for a session the app doesn't know as a
        // room's (an add-on before 0.9.41, a room from another device) shows nothing either.
        if kind == "message.complete", (gatewayAccountId == nil && isRoomMemberSession?(session) == true) || GroupPrompt.isRoomPass(content.body) {
            AppLog.trace("notify", "incoming \(kind) \(AppLog.tag(session)) presented as nothing: a group member's turn")
            return []
        }
        // While the app is on screen another chat's finished reply is the app's own notice (the peek): iOS's banner
        // would cover the chat's title. The sound and Notification Center stay; approvals keep the banner.
        if kind == "message.complete", looking, NotificationPrefs.banners(), let target, let window = window?() {
            let entry = gatewayAccountId == nil ? self.entry(target.session, profile: target.profile, stored: target.session) : nil
            let name = entry?.who.sender.isEmpty == false ? entry!.who.sender : content.title
            let profile = target.profile ?? entry?.profile
            let resolvedFace: BotFaces.Face? = profile.flatMap { p in
                if let gatewayAccountId { return scopedFace?(gatewayAccountId, p) }
                return face?(p)
            }
            let alert = PeekAlert(name: name, body: content.body, chat: content.subtitle, session: target.session, profile: profile,
                                  accountId: resolvedAccountId, face: resolvedFace)
            PresenceNotice.shared.dismiss(up: true)   // [presence] one banner at the banner spot
            showRoutePeek(alert, in: window)
            AppLog.note("notify", "peek")
            return [.list, .sound, .badge]
        }
        if !looking { AppLog.trace("notify", "incoming \(kind) \(AppLog.tag(session)) as a banner: another app in front") }
        return [.banner, .list, .sound, .badge]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let box = UnsafeTransfer((response, completionHandler))
        Task { @MainActor in
            await self.respond(box.value.0)
            box.value.1()     // on the main actor
        }
    }

    private func respond(_ response: UNNotificationResponse) async {
        let delivered = response.notification.request.content.userInfo
        if !(response.notification.request.trigger is UNPushNotificationTrigger), let draft = delivered["deviceDraft"] as? String {
            // [device-access] A bot's email or text: its composer, filled in (nothing is sent until Send there).
            AppLog.note("notify", "response draft")
            if let openDraft { openDraft(draft) } else { pendingDraft = draft }
            return
        }
        if !(response.notification.request.trigger is UNPushNotificationTrigger), let key = delivered[HermesUpdate.alertKey] as? String {
            // [update-flow] The update's sheet, with how it ended.
            AppLog.note("notify", "response hermes update")
            let shown = response.notification.request.content
            HermesUpdateCenter.shared.open(key, title: shown.title, body: shown.body)
            return
        }
        if !(response.notification.request.trigger is UNPushNotificationTrigger), delivered[PhoneAlerts.alertKey] is String {
            // [phone-calls] That call's chat, then its call sheet.
            AppLog.note("notify", "response phone call")
            PhoneAlerts.open(delivered)
            return
        }
        let info = PushSeal.trustedOpened(delivered, ownedKeys: PushSealKeys.owned(), locked: PushSealKeys.locked())
        let action = response.actionIdentifier
        let remote = info["dispatch"] as? [String: Any]
        if response.notification.request.trigger is UNPushNotificationTrigger, remote == nil { return }
        let actionSession = (remote?["session"] as? String) ?? (info["kind"] != nil ? NotificationRules.target(info)?.session : nil)
        AppLog.note("notify", "response \(action == UNNotificationDefaultActionIdentifier ? "open" : action) \(AppLog.tag(actionSession))")
        if action == "approve" || action == "deny" {
            // Includes old local, remote, watch-mirrored and background actions.
            // Authentication of a dispatch is not a one-use answer capability.
            await reviewApproval(info)
            return
        }
        let taskInfo = remote ?? info.reduce(into: [String: Any]()) { result, pair in
            if let key = pair.key as? String { result[key] = pair.value }
        }
        if taskInfo["kind"] as? String == "task",
           let id = (taskInfo["task_id"] as? String) ?? (taskInfo["request"] as? String), !id.isEmpty {
            pending = .task(id, taskInfo["profile"] as? String, NotificationRules.account(info))
            deliverPending()
            return
        }
        // UX study #262: an alert from a gateway this phone switched away from would open a chat id this gateway
        // doesn't have; it says where it came from instead.
        let target = NotificationRules.target(info)
        // [all-gateways] A local alert from a pooled secondary gateway routes straight to that gateway + chat.
        if action == UNNotificationDefaultActionIdentifier,
           !(response.notification.request.trigger is UNPushNotificationTrigger), remote == nil,
           let gatewayAccountId = info["gatewayAccountId"] as? String, !gatewayAccountId.isEmpty, let target {
            if let owner = NotificationRules.account(info), let resolve = accountIdForOwner,
               resolve(owner) != gatewayAccountId { return }
            openScoped(accountId: gatewayAccountId, stored: target.session, profile: target.profile)
            return
        }
        let account = NotificationRules.account(info)
        if target != nil, remote?["kind"] as? String != "task",
           action == UNNotificationDefaultActionIdentifier, account != nil {
            if let target { open(target.session, profile: target.profile, account: account) }
            return
        }
        if let account, let owner = PushRegistrar.shared.owner, account != owner {
            AppLog.note("notify", "alert from another gateway")
            let chat = target.map { (stored: $0.session, profile: $0.profile) }
            if let otherGateway { otherGateway(account, chat) } else { pendingOther = (account, chat) }
            return
        }
        if action == "approve" || action == "deny" {
            if let target { open(target.session, profile: target.profile, account: account) }
            return
        }
        // No owner yet (a cold launch): the account goes with the waiting tap and is checked when the app is up.
        if let target { open(target.session, profile: target.profile, account: PushRegistrar.shared.owner == nil ? account : nil) }
    }

    var reviewOnlyFeedback: ((String) -> Void)?
    private static let reviewRoutesKey = "hq.notifications.reviewRoutes.v1"

    /// Called only when the owning chat actually arrives, not when a routing attempt starts.
    func reviewArrived(owner: String, profile: String, stored: String) {
        let key = NotificationScope.thread(owner: owner, profile: profile, stored: stored)
        var routes = UserDefaults.standard.dictionary(forKey: Self.reviewRoutesKey) as? [String: String] ?? [:]
        guard let generation = routes[key] else { return }
        if generation != PushRegistrar.shared.loginGeneration(owner) {
            routes[key] = nil
            UserDefaults.standard.set(routes, forKey: Self.reviewRoutesKey)
            return
        }
        guard reviewOnlyFeedback != nil || window?() != nil else { return }
        routes[key] = nil
        UserDefaults.standard.set(routes, forKey: Self.reviewRoutesKey)
        let words = "Not sent. Open the chat to review."
        if let reviewOnlyFeedback { reviewOnlyFeedback(words) }
        else if let window = window?() { MenusHUD.show(words, in: window) }
    }

    private func reviewApproval(_ deliveredInfo: [AnyHashable: Any]) async {
        let info: [AnyHashable: Any] = (deliveredInfo["dispatch"] as? [String: Any])?.reduce(into: [:]) { $0[$1.key] = $1.value } ?? deliveredInfo
        let words = "Not sent. Open the chat to review."
        if let target = NotificationRules.target(info) {
            let owner = NotificationRules.account(info) ?? (info["gatewayAccountId"] as? String).flatMap { ownerForAccountId?($0) }
            if let owner, let generation = PushRegistrar.shared.loginGeneration(owner) {
                let key = NotificationScope.thread(owner: owner, profile: target.profile ?? "", stored: target.session)
                var routes = UserDefaults.standard.dictionary(forKey: Self.reviewRoutesKey) as? [String: String] ?? [:]
                if routes.count >= 64 { routes.removeAll() }
                routes[key] = generation
                UserDefaults.standard.set(routes, forKey: Self.reviewRoutesKey)
            }
            if let accountId = info["gatewayAccountId"] as? String,
               owner == nil || accountIdForOwner?(owner!) == accountId {
                openScoped(accountId: accountId, stored: target.session, profile: target.profile)
            } else { open(target.session, profile: target.profile, account: owner) }
            UIApplication.shared.requestSceneSessionActivation(nil, userActivity: nil, options: nil)
        }
        if let reviewOnlyFeedback { reviewOnlyFeedback(words) }
    }

    func respondLocalApproval(info: [AnyHashable: Any], approve: Bool, isPush: Bool, category: String) async {
        guard !isPush else { return }
        await reviewApproval(info)
    }

    func open(_ stored: String, profile: String?) { open(stored, profile: profile, account: nil) }

    func openScoped(accountId: String, stored: String, profile: String?) {
        pending = .scopedChat(accountId, stored, profile)
        deliverPending()
    }

    private func open(_ stored: String, profile: String?, account: String?) {
        pending = .chat(stored, profile, account)
        deliverPending()
    }

    /// A link or tap that arrived before the app was up.
    func queueOpen(_ stored: String, profile: String?) { open(stored, profile: profile) }

    #if DEBUG
    func queueOwnedChat(_ stored: String, profile: String?, owner: String?) {
        open(stored, profile: profile, account: owner)
    }

    /// A task's alert tapped before the app was up (AlertDebugHooks): kept, as `respond` keeps one.
    func queueTask(_ id: String, profile: String?, account: String? = nil) {
        pending = .task(id, profile, account)
    }
    #endif
}

/// Hands a value the system gave on its own thread to the main actor (UserNotifications types aren't Sendable).
nonisolated struct UnsafeTransfer<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}