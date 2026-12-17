// Remote notifications through the gateway's hermes-hq-push plugin (port of the web app's HermesPush, build 240). The
// plugin is optional: without it (404 on both names) local alerts keep working. Each signed-in saved gateway has
// an independent registration worker; UI focus selects only the Settings facade, never revokes another owner.
// State retains legacy UserDefaults keys for migration. Never logs tokens, keys or alert text: AppLog gets
// content-free breadcrumbs only.

import UIKit
import UserNotifications

@MainActor final class PushRegistrar {
    static let shared = PushRegistrar()

    typealias Call = @MainActor (_ path: String, _ method: String, _ body: [String: Any]?) async -> (status: Int, body: [String: Any]?)

    /// Authenticated gateway call for the signed-in account; nil while nobody is signed in. 0 = no answer.
    var call: Call?
    /// [#595] Cold background fallback (e.g. approving/denying from Apple Watch while the iPhone app was terminated and
    /// `call` is still nil): resolves the saved Keychain account matching `owner` and posts directly via `AccountREST`.
    var headlessCall: (@MainActor (_ owner: String) -> Call?)? = { owner in
        let vault = AccountVault.app
        guard let saved = try? vault.load() else { return nil }
        guard let stored = saved.accounts.first(where: {
            $0.hasSession && PushPolicy.owner(url: $0.url, username: $0.username) == owner
        }) else { return nil }
        return AppModel.pushCall(stored, vault: vault)
    }
    /// The signed-in account (PushPolicy.owner), set after each sign-in and cleared on sign-out.
    private(set) var owner: String?
    /// Asked by Settings (`pluginState`) and the setup offer; the latest answer.
    private var pluginStateValue: PushPolicy.PluginState = .unknown
    private(set) var lastPluginState: PushPolicy.PluginState {
        get { owner.flatMap { registrations[$0]?.lastPluginState } ?? pluginStateValue }
        set { pluginStateValue = newValue }
    }
    /// The focused gateway's latest version; other owners retain theirs in their workers.
    private var pluginVersionValue: String?
    private(set) var lastPluginVersion: String? {
        get { owner.flatMap { registrations[$0]?.lastPluginVersion } ?? pluginVersionValue }
        set { pluginVersionValue = newValue }
    }
    /// [live-steps] The signed-in gateway's add-on pushes a reply's steps to its Lock Screen card (0.9.22's `liveSteps`).
    private var liveStepsOfferedValue = false
    private(set) var liveStepsOffered: Bool {
        get { owner.flatMap { registrations[$0]?.liveStepsOffered } ?? liveStepsOfferedValue }
        set { liveStepsOfferedValue = newValue }
    }
    /// [task-ideas] The last status read said the add-on serves Ideas (0.9.39+).
    private var taskIdeasServedValue = false
    private(set) var taskIdeasServed: Bool {
        get { owner.flatMap { registrations[$0]?.taskIdeasServed } ?? taskIdeasServedValue }
        set { taskIdeasServedValue = newValue }
    }
    var onStateChange: (() -> Void)?
    /// Posted after each registration attempt: an open Notifications page reads the plugin and "On" again (the setup
    /// can finish in the background, after the bot installed the add-on, while the page shows "Add-on Needed").
    nonisolated static let didRegister = Notification.Name("HQPushDidRegister")

    private let defaults: UserDefaults
    private let registrationOwner: String?
    private var ledgerKey: String { registrationOwner.map { "hermes.push.ledger." + $0 } ?? "hermes.push.ledger" }
    /// Registration workers never share mutable ledgers or retry epochs. The facade retains
    /// the answer queue and the focused gateway's Settings interface.
    private(set) var registrations: [String: PushRegistrar] = [:]
    private var retiring = false
    private var socketOnly = false
    /// A legacy ledger alone does not prove that the current channel can authenticate delivery.
    private var authenticatedDelivery = false
    private var retiringOwners = Set<String>()
    private var finishedRetirements = Set<String>()
    private var reactivationRequested = Set<String>()
    private var authenticatedIncarnations: [String: String] = [:]
    private var retiredIncarnations: [String: String] = [:]
    private var forgettingOwners = Set<String>()
    private var desiredOwnerCalls: [String: Call] = [:]
    private var desiredOwnerHosts: [String: String] = [:]
    private final class HostOperations {
        var held = false
        var waiters: [CheckedContinuation<Void, Never>] = []
        func acquire() async {
            if !held { held = true; return }
            await withCheckedContinuation { waiters.append($0) }
        }
        func release() {
            if waiters.isEmpty { held = false }
            else { waiters.removeFirst().resume() }
        }
    }
    private var hostOperations: [String: HostOperations] = [:]
    private var hostOperation = HostOperations()
    private var authenticationRejected: (() -> Void)?

    func loginGeneration(_ owner: String) -> String? {
        guard !retiringOwners.contains(owner), !(registrationOwner == owner && retiring) else { return nil }
        let key = "hermes.push.login." + owner
        if let value = defaults.string(forKey: key) { return value }
        let value = UUID().uuidString
        defaults.set(value, forKey: key)
        return value
    }

    /// Fence admission synchronously, before any sign-out await.
    @discardableResult func retire(_ departing: String, incarnation: String? = nil) -> Bool {
        if let incarnation, let current = authenticatedIncarnations[departing], incarnation != current,
           !(retiringOwners.contains(departing) && retiredIncarnations[departing] == incarnation) { return false }
        if retiringOwners.contains(departing) {
            // A replacement may itself sign out while its predecessor's DELETE is
            // draining. Coalesce physical teardown, not the two login decisions.
            if let incarnation, authenticatedIncarnations[departing] == incarnation,
               retiredIncarnations[departing] != incarnation {
                retiredIncarnations[departing] = incarnation
                reactivationRequested.remove(departing)
                defaults.set(UUID().uuidString, forKey: "hermes.push.login." + departing)
            }
            return true
        }
        retiringOwners.insert(departing)
        finishedRetirements.remove(departing)
        retiredIncarnations[departing] = incarnation ?? authenticatedIncarnations[departing] ?? "legacy"
        defaults.set(UUID().uuidString, forKey: "hermes.push.login." + departing)
        if let worker = registrations[departing] {
            worker.retiring = true
            worker.epoch = UUID()
        }
        return true
    }

    func activate(_ owner: String, incarnation: String? = nil) {
        // UI attachment is not authentication. Only a verified new login can revive retirement.
        guard let incarnation, !incarnation.isEmpty else { return }
        if retiringOwners.contains(owner), retiredIncarnations[owner] == incarnation { return }
        let incarnationKey = "hermes.push.incarnation." + owner
        if let previous = authenticatedIncarnations[owner] ?? defaults.string(forKey: incarnationKey), previous != incarnation {
            defaults.set(UUID().uuidString, forKey: "hermes.push.login." + owner)
            registrations[owner]?.epoch = UUID()
        }
        defaults.set(incarnation, forKey: incarnationKey)
        authenticatedIncarnations[owner] = incarnation
        // A fresh login waits behind PUT → DELETE, including a budget-exceeding removal.
        if retiringOwners.contains(owner), !finishedRetirements.contains(owner) {
            reactivationRequested.insert(owner)
            return
        }
        retiringOwners.remove(owner)
        finishedRetirements.remove(owner)
        registrations[owner]?.retiring = false
    }
    var ownerCall: ((String) -> Call?)?

    private static let ownerLedgersKey = "hermes.push.ownerLedgers.v2"

    private static func ownerLedgers(_ defaults: UserDefaults) -> [String: PushLedger] {
        defaults.data(forKey: ownerLedgersKey).flatMap { try? JSONDecoder().decode([String: PushLedger].self, from: $0) } ?? [:]
    }

    /// Commit the authoritative map before consuming the old single-owner ledger.
    private func migrateLedgers() {
        var all = Self.ownerLedgers(defaults)
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("hermes.push.ledger.") {
            let owner = String(key.dropFirst("hermes.push.ledger.".count))
            if all[owner] == nil { all[owner] = PushLedger.decode(value as? Data) }
        }
        let legacy = ledger
        let owners = Set(legacy.owed + [legacy.owner, legacy.candidate].compactMap { $0 })
        for owner in owners {
            var target = all[owner] ?? PushLedger()
            if legacy.owner == owner, all[owner] == nil { target.registered(owner, kinds: legacy.kinds) }
            if legacy.candidate == owner || legacy.owed.contains(owner) { target.owe(owner) }
            all[owner] = target
        }
        guard let data = try? JSONEncoder().encode(all) else { return }
        defaults.set(data, forKey: Self.ownerLedgersKey)
        // Unknown legacy ownership stays pending until an owner is independently known.
        if !legacy.unknown {
            ledger = PushLedger()
            defaults.removeObject(forKey: "hermes.push.ledger")
            defaults.removeObject(forKey: "hermes.push.registered")
        }
    }

    func reconcileOwners(_ calls: [String: Call], hosts: [String: String] = [:]) {
        desiredOwnerCalls = calls
        desiredOwnerHosts.merge(hosts) { _, new in new }
        let blockedHosts = Set(retiringOwners.filter { !finishedRetirements.contains($0) }.map { hosts[$0] ?? desiredOwnerHosts[$0] ?? $0 })
        let eligible = calls.keys.filter { !retiringOwners.contains($0) && !blockedHosts.contains(hosts[$0] ?? $0) }
        let winners = Dictionary(grouping: eligible, by: { hosts[$0] ?? $0 })
            .compactMapValues { $0.sorted().first }
        // Fence displaced workers before yielding; their in-flight PUT drains under
        // the same host lock before any successor PUT or retirement DELETE.
        for (owner, worker) in registrations {
            let displaced = calls[owner] == nil || winners[hosts[owner] ?? desiredOwnerHosts[owner] ?? owner] != owner
            if displaced && !worker.socketOnly { worker.epoch = UUID() }
            worker.socketOnly = displaced
            if calls[owner] == nil { worker.call = nil }
        }
        migrateLedgers()
        for (owner, call) in calls where !retiringOwners.contains(owner) {
            let worker = registrations[owner] ?? PushRegistrar(defaults: defaults, registrationOwner: owner)
            let host = hosts[owner] ?? owner
            let operations = hostOperations[host] ?? HostOperations()
            hostOperations[host] = operations
            worker.hostOperation = operations
            let incarnation = authenticatedIncarnations[owner]
            worker.authenticationRejected = { [weak self] in
                guard let self, self.retire(owner, incarnation: incarnation) else { return }
                Task { await self.forget(owner, call: call, incarnation: incarnation) }
            }
            worker.socketOnly = winners[host] != owner
            worker.call = call
            worker.token = token
            worker.availableOverride = availableOverride
            worker.isAuthorized = isAuthorized
            worker.outsideChats = { [defaults] in defaults.bool(forKey: "hermes.push.outside." + owner) }
            worker.setOwner(owner)
            registrations[owner] = worker
        }
        // Actual removals go through forget/unregister before credentials are discarded.
        for owner in Array(registrations.keys) where calls[owner] == nil {
            registrations[owner]?.call = nil
        }
    }

    func rememberOutsideChats(_ enabled: Bool) {
        guard let owner else { return }
        defaults.set(enabled, forKey: "hermes.push.outside." + owner)
    }

    func delivers(_ kind: String, owner: String?) -> Bool {
        if let owner, retiringOwners.contains(owner) { return false }
        guard let owner else { return delivers(kind) }
        return registrations[owner]?.delivers(kind) ?? (self.owner == owner && delivers(kind))
    }
    private let answersVault: PushAnswersVault
    private var epoch = UUID()
    private var ledger: PushLedger
    private var answers: PushAnswers
    private var routes: [String: String]
    private var legacyStatus = false
    private var absentUntil = Date.distantPast
    private var token: String?
    private var tokenWaiters: [CheckedContinuation<String?, Never>] = []
    private var syncing = false, syncAgain = false
    private var removingCount = 0, puttingCount = 0
    private var removing: Bool { removingCount > 0 }
    private var putting: Bool { puttingCount > 0 }
    /// A registration asked for while a removal ran (a switch whose DELETE outlived its 4 s): it runs once that ends.
    private var registerAfterRemoval = false
    private var putWaiters: [CheckedContinuation<Void, Never>] = []
    private var flushing = false, flushAgain = false
    /// A registration that couldn't reach the gateway while it may hold this device: retried when the app is next opened.
    private var retryValue = false
    private(set) var retry: Bool {
        get { retryValue || registrations.values.contains { $0.retry } }
        set { retryValue = newValue }
    }

    init(defaults: UserDefaults = .standard, answersVault: PushAnswersVault? = nil, registrationOwner: String? = nil) {
        self.defaults = defaults
        self.registrationOwner = registrationOwner
        if let registrationOwner {
            self.answersVault = answersVault ?? .app
            self.answers = PushAnswers()
            self.ledger = Self.ownerLedgers(defaults)[registrationOwner] ?? PushLedger.decode(defaults.data(forKey: "hermes.push.ledger." + registrationOwner))
            self.routes = defaults.dictionary(forKey: "hermes.push.routes") as? [String: String] ?? [:]
            return
        }
        let resolvedVault: PushAnswersVault
        if let answersVault {
            resolvedVault = answersVault
        } else if defaults === UserDefaults.standard {
            resolvedVault = .app
        } else {
            // Isolated test suite UserDefaults: scope a non-secret Keychain account id to this suite so
            // `removePersistentDomain` starts clean across repeated test runs while still persisting via Keychain.
            let idKey = "hermes.push.answers.vaultId"
            let suiteId = defaults.string(forKey: idKey) ?? {
                let id = UUID().uuidString
                defaults.set(id, forKey: idKey)
                return id
            }()
            resolvedVault = PushAnswersVault(service: PushAnswersVault.app.service, account: "suite-\(suiteId)")
        }
        self.answersVault = resolvedVault
        ledger = PushLedger.decode(defaults.data(forKey: "hermes.push.ledger"), legacy: defaults.bool(forKey: "hermes.push.registered"))
        if let stored = resolvedVault.load() {
            answers = stored.redacted()
            defaults.removeObject(forKey: PushAnswers.legacyDefaultsKey)
        } else if let legacyData = defaults.data(forKey: PushAnswers.legacyDefaultsKey) {
            let migrated = PushAnswers.decode(legacyData).redacted()
            answers = migrated
            if resolvedVault.save(migrated) {
                defaults.removeObject(forKey: PushAnswers.legacyDefaultsKey)
            }
        } else {
            answers = PushAnswers()
            defaults.removeObject(forKey: PushAnswers.legacyDefaultsKey)
        }
        // Review-only notifications cannot recover any queued decision, including a dated Deny.
        for answer in answers.pending { answers.settle(answer.request, owner: answer.owner) }
        defaults.removeObject(forKey: PushAnswers.legacyDefaultsKey)
        resolvedVault.save(answers)
        routes = defaults.dictionary(forKey: "hermes.push.routes") as? [String: String] ?? [:]
    }

    // MARK: Identity

    /// Push can reach this build at all: the original App Store identity (the relay and the plugin take only its topic).
    /// DEBUG: `-HQDebugPushAnyTopic YES` lets a fixture plugin register the native identity too.
    static var available: Bool {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "HQDebugPushAnyTopic") { return true }
        #endif
        return AppIdentity.current.canPush
    }

    func setOwner(_ owner: String?) {
        guard owner != self.owner else { return }
        self.owner = owner
        epoch = UUID(); absentUntil = .distantPast; legacyStatus = false; lastPluginState = .unknown; lastPluginVersion = nil
        if let owner { ledger.switchTo(owner); save() }
    }

    @discardableResult private func save() -> Bool {
        if let registrationOwner {
            var all = Self.ownerLedgers(defaults)
            all[registrationOwner] = ledger
            defaults.set(try? JSONEncoder().encode(all), forKey: Self.ownerLedgersKey)
            defaults.removeObject(forKey: ledgerKey)
            return true
        }
        defaults.set(try? JSONEncoder().encode(ledger), forKey: ledgerKey)
        guard answersVault.save(answers) else {
            AppLog.note("push", "answer persistence failed; answer transport fenced")
            return false
        }
        defaults.removeObject(forKey: PushAnswers.legacyDefaultsKey)
        defaults.removeObject(forKey: "hermes.push.registered")
        return true
    }

    /// Registered with this account's gateway for at least one kind: local copies of those kinds would duplicate pushes.
    var active: Bool {
        if let owner, let worker = registrations[owner] { return worker.active && !retiringOwners.contains(owner) }
        return authenticatedDelivery && !socketOnly && !retiring && owner != nil && ledger.owner == owner && !ledger.kinds.isEmpty && !retryValue
    }
    func delivers(_ kind: String) -> Bool {
        if let owner, let worker = registrations[owner] { return worker.delivers(kind) }
        return active && PushPolicy.delivers(kind, kinds: ledger.kinds)
    }
    /// The account an alert's answer may go to (nil: none here).
    func sender(_ tag: String?) -> String? { ledger.sender(tag) }

    private func remember(_ route: String, for account: String) {
        guard routes[account] != route else { return }
        routes[account] = route
        if routes.count > 32 { routes = [account: route] }
        defaults.set(routes, forKey: "hermes.push.routes")
    }

    private func probe(_ call: Call, account: String) async -> (status: Int, body: [String: Any]?) {
        var result = await call(PushPolicy.route + "/status", "GET", nil)
        var legacy = false
        if result.status == 404 {
            let old = await call(PushPolicy.legacyRoute + "/status", "GET", nil)
            if old.status != 404 { result = old; legacy = old.status == 200 }
        }
        if result.status == 200 { remember(legacy ? PushPolicy.legacyRoute : PushPolicy.route, for: account) }
        legacyStatus = legacy
        // [drafts] An add-on with draft_message gives it to bots only once an app that draws the card says so.
        if result.status == 200, !legacy, DraftCards.cardsUntold(result.body) {
            let told = await call(PushPolicy.route + DraftCards.cardsPath, "PUT", nil)
            AppLog.note("drafts", "told the add-on this app draws draft cards (\(told.status))")
        }
        // [shopping] The same for show_products and order_card: offered to bots once an app that draws the cards says so.
        if result.status == 200, !legacy, ShoppingCards.cardsUntold(result.body) {
            let told = await call(PushPolicy.route + ShoppingCards.cardsPath, "PUT", nil)
            AppLog.note("shopping", "told the add-on this app draws shopping cards (\(told.status))")
        }
        // [travel] The same for show_flights and show_hotels: offered to bots once an app that draws the cards says so.
        if result.status == 200, !legacy, TravelCards.cardsUntold(result.body) {
            let told = await call(PushPolicy.route + TravelCards.cardsPath, "PUT", nil)
            AppLog.note("travel", "told the add-on this app draws travel cards (\(told.status))")
        }
        // [asks] The same for ask_to_act: offered to bots once an app that draws the card says so.
        if result.status == 200, !legacy, AskCards.cardsUntold(result.body) {
            let told = await call(PushPolicy.route + AskCards.cardsPath, "PUT", nil)
            AppLog.note("asks", "told the add-on this app draws ask cards (\(told.status))")
        }
        // [alerts] The same for notify_message: offered to bots once an app that draws rich notification cards says so.
        if result.status == 200, !legacy, MessageAlertCards.cardsUntold(result.body) {
            let told = await call(PushPolicy.route + MessageAlertCards.cardsPath, "PUT", nil)
            AppLog.note("alerts", "told the add-on this app draws alert cards (\(told.status))")
        }
        return result
    }

    private func send(_ call: Call, account: String, _ path: String, _ method: String, _ body: [String: Any]?) async -> (status: Int, body: [String: Any]?) {
        var result: (status: Int, body: [String: Any]?) = (0, nil)
        for route in PushPolicy.routes(preferring: routes[account]) {
            result = await call(route + path, method, body)
            if result.status != 404 {
                if result.status != 0 { remember(route, for: account) }
                return result
            }
        }
        return result
    }

    /// [viewing] An add-on without the route isn't asked again before this.
    private var viewingAbsentUntilValue = Date.distantPast
    var viewingAbsentUntil: Date {
        get { owner.flatMap { registrations[$0]?.viewingAbsentUntil } ?? viewingAbsentUntilValue }
        set {
            if let owner, let worker = registrations[owner] { worker.viewingAbsentUntil = newValue }
            else { viewingAbsentUntilValue = newValue }
        }
    }
    func sendViewing(_ call: Call, account: String, _ method: String, _ body: [String: Any]?) async -> Int {
        if let worker = registrations[account] { return await worker.sendViewing(call, account: account, method, body) }
        return await send(call, account: account, "/viewing/" + Self.deviceID, method, body).status
    }

    static var deviceID: String { UIDevice.current.identifierForVendor?.uuidString ?? "unknown-device" }
    private var environment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    // MARK: APNs token

    func received(token data: Data) {
        token = data.map { String(format: "%02x", $0) }.joined()
        AppLog.note("push", "apns token")
        finishTokenWait()
        for worker in registrations.values { worker.received(token: data) }
        if !registrations.isEmpty { sync() }
    }

    func failed() {
        AppLog.note("push", "apns registration failed")
        retry = true
        for worker in registrations.values { worker.failed() }
        finishTokenWait()
    }

    private func finishTokenWait() {
        let waiters = tokenWaiters
        tokenWaiters.removeAll()
        waiters.forEach { $0.resume(returning: token) }
    }

    private func deviceToken() async -> String? {
        if let token { return token }
        #if DEBUG && targetEnvironment(simulator)
        // A simulator build without the push entitlement gets no APNs token; fixtures never send to Apple.
        if let fixture = ProcessInfo.processInfo.environment["HQN_APNS_TOKEN"], !fixture.isEmpty { return fixture }
        #endif
        UIApplication.shared.registerForRemoteNotifications()
        return await withCheckedContinuation { continuation in
            tokenWaiters.append(continuation)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard let self, !self.tokenWaiters.isEmpty else { return }
                self.finishTokenWait()
            }
        }
    }

    // MARK: Register / unregister

    /// After sign-in, and whenever permission or preferences change. Saved answers go first.
    func sync() {
        if !registrations.isEmpty {
            for worker in registrations.values where worker.call != nil { worker.sync() }
            Task { await flush() }
            return
        }
        Task { @MainActor in
            await flush()
            guard !syncing else { syncAgain = true; return }
            syncing = true
            repeat { syncAgain = false; await register() } while syncAgain
            syncing = false
        }
    }

    /// Sign-out (after `unregister`): the ledger keeps what is still owed.
    /// Audit 14-1: the account is gone from this phone, so its seal key and faces go too (as `forget`): an alert its
    /// gateway still pushes, because the removal didn't get through, shows only "New notification", with no words and
    /// no Approve, instead of a signed-out phone reading its alerts.
    func clear() {
        if let owner, let worker = registrations.removeValue(forKey: owner) { worker.clear() }
        if let owner {
            PushSealKeys.remove(owner)
            PushFaces.remove(account: owner)
        }
        if registrations.isEmpty { answers = PushAnswers() }
        else if let owner { answers.drop(owner: owner) }
        owner = nil; epoch = UUID(); ledger.clear(); save(); retry = !ledger.owed.isEmpty
        lastPluginState = .unknown; lastPluginVersion = nil
    }

    /// What iOS allows (tests supply their own).
    var isAuthorized: @MainActor () async -> Bool = {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        return status == .authorized || status == .provisional
    }
    /// Filter › Show › Outside Chats for the signed-in account: with Settings › Notifications › Outside Chats (on unless
    /// turned off) the plugin (0.9+) alerts replies and approvals from chats in Telegram, Discord and the other apps too.
    /// An older plugin drops the kind.
    var outsideChats: @MainActor () -> Bool = { false }
    /// Tests: push available whatever the build's identity.
    var availableOverride: Bool?
    private var canPush: Bool { availableOverride ?? Self.available }

    /// One registration pass (`sync` runs it after saved answers; tests call it directly).
    func register() async {
        if !registrations.isEmpty {
            await withTaskGroup(of: Void.self) { group in
                for worker in registrations.values where worker.call != nil {
                    group.addTask { await worker.register() }
                }
            }
            return
        }
        guard !removing else { registerAfterRemoval = true; return }
        guard !socketOnly, !retiring, canPush, let call, let owner, !retiringOwners.contains(owner) else { return }
        let admitted = epoch
        let authorized = await isAuthorized()
        guard epoch == admitted else { return }
        guard authorized, NotificationPrefs.load(defaults).enabled else { return await unregister() }
        guard Date() >= absentUntil else { retry = ledger.needsRemoval(owner); return }
        let status = await probe(call, account: owner)
        guard epoch == admitted else { return }
        lastPluginState = PushPolicy.pluginState(status: status.status, body: status.body, legacy: legacyStatus)
        lastPluginVersion = status.status == 200 ? (status.body?["pluginVersion"] as? String) : nil
        liveStepsOffered = status.status == 200 && PushPolicy.liveSteps(status.body)
        onStateChange?()
        guard status.status == 200 else {
            if [401, 403].contains(status.status) { authenticationRejected?(); return }
            // Transient offline / 5xx / 429 must not trigger the 10-minute absence lockout: retry on next foreground/sync.
            if status.status == 0 || status.status >= 500 || status.status == 429 {
                retry = true
                AppLog.note("push", "plugin status transient (\(status.status))")
                return
            }
            absentUntil = Date().addingTimeInterval(600); ledger.unavailable(); save(); retry = ledger.needsRemoval(owner)
            AppLog.note("push", "plugin absent (\(status.status))")
            return
        }
        ledger.advertised(PushPolicy.kinds(status.body)); save()
        guard let token = await deviceToken() else { retry = ledger.needsRemoval(owner); return }
        guard epoch == admitted else { return }
        let prefs = NotificationPrefs.load(defaults)
        let sealKey = PushPolicy.seals(status.body) ? PushSealKeys.key(for: owner) : nil
        if sealKey == nil { authenticatedDelivery = false }
        let kinds = sealKey == nil ? Set<String>() : PushPolicy.enabledKinds(status.body, preferences: prefs.kinds)
        var asked = Dictionary(uniqueKeysWithValues: ["turnDone", "approval"].map { ($0, kinds.contains($0)) })
        asked["outside"] = outsideChats() && prefs.kinds["outside"] != false
        if PushPolicy.kinds(status.body).contains("input") { asked["input"] = kinds.contains("input") }   // [prompt-alerts]
        var body: [String: Any] = ["token": token, "environment": environment, "topic": Bundle.main.bundleIdentifier ?? "",
                                   "account": owner, "profile": "*", "kinds": asked,
                                   "previews": prefs.previews]
        body["loginGeneration"] = loginGeneration(owner)
        body["gatewayAccountId"] = NotificationHub.shared.accountIdForOwner?(owner)
        if let sealKey { body["seal"] = sealKey.base64EncodedString() }
        await hostOperation.acquire()
        defer { hostOperation.release() }
        let authorizedNow = await isAuthorized()
        guard authorizedNow, canPush, epoch == admitted, !socketOnly, !retiring, self.call != nil,
              NotificationPrefs.load(defaults).enabled else { return }
        ledger.attempt(owner); save()
        puttingCount += 1
        let result = await send(call, account: owner, "/devices/" + Self.deviceID, "PUT", body)
        puttingCount -= 1
        if puttingCount == 0 {
            let waiters = putWaiters; putWaiters.removeAll(); waiters.forEach { $0.resume() }
        }
        guard epoch == admitted else { return }
        if result.status == 200 {
            authenticatedDelivery = sealKey != nil
            ledger.registered(owner, kinds: kinds); save()
        }
        retry = result.status != 200
        AppLog.note("push", result.status == 200 ? "registered" : "registration failed (\(result.status))")
        onStateChange?()
        NotificationCenter.default.post(name: Self.didRegister, object: nil)
    }

    /// Is the signed-in gateway's plugin one this build can use? Asked whatever the settings are (the setup offer and
    /// Settings ask before alerts are on). "ready" registers at once: a plugin a bot just installed is used without a relaunch.
    func pluginState() async -> (state: PushPolicy.PluginState, themes: Bool, restartGuard: Bool) {
        if let owner, let worker = registrations[owner] { return await worker.pluginState() }
        guard let call, let owner else { return (.unknown, false, false) }
        let admitted = epoch
        let status = await probe(call, account: owner)
        guard owner == self.owner, epoch == admitted, !retiring else { return (.unknown, false, false) }
        let state = PushPolicy.pluginState(status: status.status, body: status.body, legacy: legacyStatus)
        lastPluginState = state
        lastPluginVersion = status.status == 200 ? (status.body?["pluginVersion"] as? String) : nil
        liveStepsOffered = status.status == 200 && PushPolicy.liveSteps(status.body)
        taskIdeasServed = status.status == 200 && PushPolicy.taskIdeas(status.body)
        if state != .unknown { absentUntil = .distantPast }
        if state == .ready, !active { sync() }
        onStateChange?()
        return (state, PushPolicy.desktopThemes(status.body), PushPolicy.restartGuard(status.body))
    }

    /// Sign-out, a gateway switch or notifications turned off: stop this gateway pushing to the device.
    func unregister() async {
        if let owner, let worker = registrations[owner] {
            await worker.unregister()
            return
        }
        epoch = UUID(); absentUntil = .distantPast
        guard let owner, ledger.needsRemoval(owner) else { retry = false; return }
        let admitted = epoch
        // This gateway's call, taken now: a switch made while an older PUT finishes sets the next gateway's.
        let call = self.call
        removingCount += 1
        defer {
            removingCount -= 1
            if removingCount == 0 { registerAfterRemovalIfAsked() }
        }
        ledger.removal(owner, status: 0); save(); retry = true
        // An older PUT must finish before DELETE, or it could register this device again.
        while putting { await withCheckedContinuation { putWaiters.append($0) } }
        guard let call else { return }
        await hostOperation.acquire()
        defer { hostOperation.release() }
        let result = await send(call, account: owner, "/devices/" + Self.deviceID, "DELETE", nil)
        // Audit 14-1: the answer is kept even when it came after the sign-out or switch that asked for it (their 4 s
        // budget ends first on a slow connection): a removal that went through is no longer owed. No registration ran
        // meanwhile (`removing` holds it), so nothing newer is undone.
        ledger.removal(owner, status: result.status); save()
        AppLog.note("push", "unregistered (\(result.status))")
        guard epoch == admitted else { return }
        retry = ledger.needsRemoval(owner)
        onStateChange?()
    }

    private func registerAfterRemovalIfAsked() {
        guard registerAfterRemoval else { return }
        registerAfterRemoval = false
        Task { @MainActor in
            // After `removing` is false (this runs once the removal's `defer` has).
            self.sync()
        }
    }

    /// Accounts that still owe a removal, other than the one in use.
    var owedRemovals: [String] {
        Array(Set(ledger.owed + Self.ownerLedgers(defaults).compactMap { $0.value.needsRemoval($0.key) ? $0.key : nil })).sorted()
    }
    func owesRemoval(_ account: String) -> Bool {
        registrations[account]?.ledger.needsRemoval(account) ?? Self.ownerLedgers(defaults)[account]?.needsRemoval(account) ?? ledger.needsRemoval(account)
    }

    /// A saved account removed from this phone (not the one in use): its answers, seal key and faces go; an owed removal
    /// is settled through `call`, a request made with that account's own session.
    func forget(_ account: String, call: Call?, incarnation: String? = nil) async {
        guard retire(account, incarnation: incarnation) else { return }
        if !forgettingOwners.insert(account).inserted {
            while forgettingOwners.contains(account) { try? await Task.sleep(for: .milliseconds(50)) }
            return
        }
        defer { forgettingOwners.remove(account) }
        retire(account)
        defer {
            finishedRetirements.insert(account)
            if reactivationRequested.remove(account) != nil {
                activate(account, incarnation: authenticatedIncarnations[account])
            }
            reconcileOwners(desiredOwnerCalls, hosts: desiredOwnerHosts)
            sync()
        }
        await NotificationHub.shared.clear(owner: account)
        let socketOnly = registrations[account].map { !$0.ledger.needsRemoval(account) } ?? false
        if let worker = registrations[account] {
            worker.call = call ?? worker.call
            if !socketOnly { await worker.unregister() }
            worker.clear()
            registrations.removeValue(forKey: account)
        }
        answers.drop(owner: account); save()
        PushSealKeys.remove(account)
        PushFaces.remove(account: account)
        guard !socketOnly, let call else { return }
        await removeDevice(from: account, call: call)
    }

    /// A gateway this phone left without its client (Add Gateway signed in elsewhere first): its owed removal is sent
    /// now through `call`, a request with that account's own session. Returns the DELETE's status (0: none needed or no
    /// answer: still owed, retried when that account is signed in again).
    @discardableResult
    func removeDevice(from account: String, call: @escaping Call) async -> Int {
        if registrationOwner == nil {
            let worker = registrations[account] ?? PushRegistrar(defaults: defaults, registrationOwner: account)
            if worker.ledger.needsRemoval(account) {
                worker.setOwner(account)
                worker.call = call
                await worker.unregister()
                return worker.retry ? 0 : 200
            }
        }
        guard account != owner, ledger.needsRemoval(account) else { return 0 }
        let result = await send(call, account: account, "/devices/" + Self.deviceID, "DELETE", nil)
        ledger.removal(account, status: result.status); save()
        AppLog.note("push", "left a gateway (\(result.status))")
        return result.status
    }

    // MARK: Approve / Deny from an alert

    func withdraw(_ request: String, owner: String? = nil) { answers.settle(request, owner: owner); save() }

    /// Remains false until the plugin supplies an exact-owner, incarnation/digest/expiry
    /// bound one-use token. A dispatch token alone must never authorize an answer.
    nonisolated static let notificationApprovalAnswerCapabilityEnabled = false

    func flush() async {
        guard Self.notificationApprovalAnswerCapabilityEnabled else { return }
        guard !flushing else { flushAgain = true; return }
        flushing = true; flushAgain = false
        defer {
            flushing = false
            if flushAgain { Task { @MainActor in await self.flush() } }
        }
        for answer in answers.pending {
            guard answers.pending.contains(answer) else { continue }
            if let generation = answer.loginGeneration, loginGeneration(answer.owner) != generation {
                answers.settle(answer.request, owner: answer.owner); save()
                continue
            }
            guard !retiringOwners.contains(answer.owner) else { continue }
            let activeCall: Call?
            if let call, owner == answer.owner {
                activeCall = call
            } else if let ownerCall {
                activeCall = ownerCall(answer.owner)
            } else if owner == nil, call == nil {
                activeCall = headlessCall?(answer.owner)
            } else {
                activeCall = nil
            }
            let effectiveOwner = activeCall != nil ? answer.owner : owner
            let decision = answers.decision(answer, owner: effectiveOwner, ready: activeCall != nil, now: Date())
            if decision == .waiting { continue }
            if decision == .expired || decision == .stale {
                save()
                await failure(answer.request, session: answer.session, outcome: decision, about: About(answer)); continue
            }
            guard let activeCall else { continue }
            if answer.choice != "deny" {
                // Persist consumption BEFORE sending: a lost response or process death
                // must never turn an ambiguous allow into a second execution.
                answers.settle(answer.request, owner: answer.owner)
                guard save() else { return }
            }
            let result = await send(activeCall, account: answer.owner, "/approvals/" + answer.request, "POST",
                                    ["session_key": answer.sessionKey, "choice": answer.choice, "token": answer.token])
            guard answer.choice != "deny" || answers.pending.contains(answer) else { continue }
            let resolved = (result.body?["resolved"] as? NSNumber)?.intValue
            let outcome = answers.result(answer, status: result.status, resolved: resolved)
            save()
            AppLog.note("push", "approval answer \(outcome.rawValue)")
            if outcome == .answered {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.notice(answer.request, owner: answer.owner)])
                // UX study #258: answered from the banner while the app is in front, the brief HUD a local alert's answer
                // gets says it went. In the background nothing more: the alert going away is the system's confirmation.
                if UIApplication.shared.applicationState == .active, let window = MainTabController.current?.view.window {
                    MenusHUD.show(LocalApprovalWords.sent(approve: answer.choice != "deny"), in: window)
                }
            } else if outcome == .failed || outcome == .unconfirmed {
                await failure(answer.request, session: answer.session, outcome: outcome, resolved: result.status == 200 && resolved == 0,
                              about: About(answer))
            }
        }
    }

    /// One alert per request about its answer: a later outcome replaces "not sent yet", a sent answer removes it.
    static func notice(_ request: String, owner: String? = nil) -> String {
        "answer-failed-" + (owner.map { PushAnswers.key(owner: $0, request: request) } ?? request)
    }

    /// `command`: what the alert showed, quoted so the person knows which request this is (UX study #260); "" for none.
    nonisolated static func failureWords(_ outcome: PushAnswers.Outcome, resolved: Bool, command: String = "",
                             app: String = AppIdentity.current.displayName) -> String {
        let quoted = command.isEmpty ? nil : "“\(command)”"
        switch outcome {
        case .unconfirmed: return "Not confirmed. Open the chat to review. This approval will not be sent again."
        case .waiting: return quoted.map { "Your answer to \($0) hasn’t been sent yet. Open \(app) to send it." }
            ?? "Your answer hasn’t been sent yet. Open \(app) to send it."
        case .expired: return quoted.map { "Couldn’t answer \($0) in time. Open \(app) to review it." }
            ?? "Couldn’t answer that request in time. Open \(app) to review it."
        case .stale: return Self.otherGatewayWords
        default:
            if resolved {
                return quoted.map { "The request to run \($0) was already answered or had expired. Open \(app) to review it." }
                    ?? "That request was already answered or had expired. Open \(app) to review it."
            }
            return quoted.map { "Your answer to \($0) wasn’t sent. Open \(app) to review it." }
                ?? "Couldn’t answer that request. Open \(app) to review it."
        }
    }

    /// An answer to an alert from a gateway this phone has switched away from (UX study #262): it belongs there. Two or
    /// more gateways are saved then, so the page is "Gateways".
    nonisolated static let otherGatewayWords = "That alert came from a gateway you’ve switched away from, so it can’t be answered here. Switch back to it in Settings › Gateways."
    /// A tapped alert from a gateway no saved gateway here matches (removed since): its chat can't open.
    nonisolated static let otherGatewayChatWords = "That alert came from a gateway you’re no longer using, so its chat can’t open here."

    /// Who and what a follow-up alert names (UX study #260): the bot, the command its alert showed, the bot's profile
    /// (the tap opens that bot's chat, and the alert groups under its thread).
    struct About: Sendable {
        var who = "", command = "", profile = ""
        var owner: String?
        init(who: String = "", command: String = "", profile: String = "", owner: String? = nil) {
            self.who = who; self.command = command; self.profile = profile; self.owner = owner
        }
        init(_ answer: PushAnswers.Answer) {
            self.init(who: answer.who ?? "", command: answer.command ?? "", profile: answer.profile ?? "", owner: answer.owner)
        }
    }

    private func failure(_ request: String, session: String, outcome: PushAnswers.Outcome = .failed, resolved: Bool = false,
                         about: About = About()) async {
        await notify(request, session: session, about: about,
                     body: Self.failureWords(outcome, resolved: resolved, command: about.command))
    }

    /// An Approve on an alert that showed no command is never sent; this says so instead.
    func unseenApproval(_ request: String, session: String, about: About = About()) async {
        await notify(request, session: session, about: about,
                     body: "Not approved: that alert couldn’t show the command. Open \(AppIdentity.current.displayName) to review it.")
    }

    /// The follow-up alert: titled with the bot when known (else the app), in the chat's thread.
    private func notify(_ request: String, session: String, about: About, body: String) async {
        let content = UNMutableNotificationContent()
        content.title = about.who.isEmpty ? AppIdentity.current.displayName : about.who
        content.body = body
        var info: [String: Any] = ["session": session, "request": request]
        if !about.profile.isEmpty { info["profile"] = about.profile }
        if let owner = about.owner {
            info["account"] = owner
            info["gatewayAccountId"] = NotificationHub.shared.accountIdForOwner?(owner)
            if NotificationRules.valid(session) {
                content.threadIdentifier = PushSeal.thread(owner: owner, profile: about.profile, stored: session)
            }
        }
        content.userInfo = info
        let id = PushPolicy.validRequest(request) ? Self.notice(request, owner: about.owner) : UUID().uuidString
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    static func reviewFeedbackInfo(_ info: [AnyHashable: Any]) -> [AnyHashable: Any] {
        guard let owner = NotificationRules.account(info),
              let accountId = NotificationHub.shared.accountIdForOwner?(owner),
              let target = NotificationRules.target(info), NotificationRules.valid(target.session) else { return [:] }
        var safe: [AnyHashable: Any] = ["account": owner, "gatewayAccountId": accountId,
            "session": target.session, "stored": target.session]
        if let profile = target.profile { safe["profile"] = profile }
        let source = info["dispatch"] as? [String: Any]
        if let request = (source?["request"] as? String) ?? (info["request"] as? String), PushPolicy.validRequest(request) {
            safe["request"] = request
        }
        return safe
    }

    /// Review feedback never copies dispatch credentials or outer local markers.
    func postLocalApprovalFeedback(request: String, title: String, body: String, info: [AnyHashable: Any] = [:]) async {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = Self.reviewFeedbackInfo(info)
        if let owner = NotificationRules.account(content.userInfo), let target = NotificationRules.target(content.userInfo) {
            content.threadIdentifier = PushSeal.thread(owner: owner, profile: target.profile ?? "", stored: target.session)
        }
        let id = PushPolicy.validRequest(request) ? Self.notice(request, owner: NotificationRules.account(info)) : UUID().uuidString
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    /// An Approve/Deny tapped on a pushed alert. The token binds the answer to that one request; it goes only to the
    /// account whose registration the alert came from. Returns within about 20 s (a background launch is short).
    func answer(_ remote: [String: Any], choice: String, about: About = About(), authenticated: Bool = false) async {
        guard Self.notificationApprovalAnswerCapabilityEnabled else {
            await notify(remote["request"] as? String ?? "", session: remote["session"] as? String ?? "",
                         about: about, body: "Not sent. Open the chat to review.")
            return
        }
        let request = remote["request"] as? String ?? "", session = remote["session"] as? String ?? ""
        guard let key = remote["sessionKey"] as? String, let token = remote["token"] as? String, PushPolicy.validRequest(request) else {
            await failure(request, session: session, about: about); return
        }
        let tag = remote["account"] as? String
        let scopedOwner = tag.flatMap { value in
            if let ownerCall { return ownerCall(value) != nil ? value : nil }
            if self.owner == value, self.call != nil { return value }
            return self.owner == nil && headlessCall?(value) != nil ? value : nil
        }
        guard authenticated, PushSeal.approvalFieldsComplete(remote),
              let owner = scopedOwner, !retiringOwners.contains(owner),
              let generation = remote["loginGeneration"] as? String, loginGeneration(owner) == generation else {
            await notify(request, session: session, about: about, body: "Not sent. Open the chat to review.")
            return
        }
        let redactedCommand = about.command.isEmpty ? "" : NotificationText.redact(about.command)
        let redactedAbout = About(who: about.who, command: redactedCommand, profile: about.profile, owner: owner)
        let outcome = answers.enqueue(.init(request: request, sessionKey: key, token: token, session: session, choice: choice,
                                            owner: owner, tappedAt: Date(), who: redactedAbout.who, command: redactedAbout.command,
                                            profile: redactedAbout.profile,
                                            loginGeneration: remote["loginGeneration"] as? String,
                                            expiresAt: (remote["expiresAt"] as? NSNumber)?.doubleValue ?? (remote["expiresAt"] as? String).flatMap(Double.init)))
        AppLog.trace("push", "approval answer enqueue: \(outcome.rawValue)")
        if outcome == .queued { save() }
        let canFlush = ownerCall?(owner) != nil || call != nil || (self.owner == nil && headlessCall?(owner) != nil)
        if canFlush {
            Task { @MainActor in await self.flush() }
            let deadline = ProcessInfo.processInfo.systemUptime + 20
            while answers.pending.contains(where: { $0.request == request && $0.owner == owner }), ProcessInfo.processInfo.systemUptime < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        if answers.pending.contains(where: { $0.request == request && $0.owner == owner }), UIApplication.shared.applicationState != .active {
            await failure(request, session: session, outcome: .waiting, about: redactedAbout)
        }
    }

    #if DEBUG
    var debugState: [String: String] {
        ["owner": owner == nil ? "none" : "set", "active": active ? "yes" : "no", "plugin": lastPluginState.rawValue,
         "pending": String(answers.pending.count)]
    }
    #endif
}

// MARK: - [live-steps] A reply's Lock Screen card, kept live by the add-on

extension PushRegistrar: LiveStepsRelay {
    /// The add-on gets the card's push token (and a new one when iOS changes it). Only when this device is registered
    /// with the signed-in gateway and its add-on says it can (`liveSteps`); the add-on refuses a device it doesn't know.
    /// Never logs the token or the steps.
    func handOverSteps(_ start: LiveStepsHandOver) async {
        guard canPush, let call, let owner, liveStepsOffered, NotificationPrefs.load(defaults).enabled else { return }
        let trail: [String: Any] = ["step": start.trail.step ?? NSNull(), "recent": start.trail.recent, "steps": start.trail.steps]
        let body: [String: Any] = ["token": start.token, "profile": start.profile, "session": start.session ?? "",
                                   "startedAt": start.startedAt.timeIntervalSinceReferenceDate, "trail": trail]
        let result = await send(call, account: owner, "/live/" + Self.deviceID + "/" + start.activity, "PUT", body)
        AppLog.note("live", "steps handed to the add-on (\(result.status))")
    }

    /// The card ended here: the add-on stops pushing to it (it also drops it when the turn ends, or after 8 h).
    func withdrawSteps(_ activity: String) async {
        guard canPush, let call, let owner, liveStepsOffered else { return }
        let result = await send(call, account: owner, "/live/" + Self.deviceID + "/" + activity, "DELETE", nil)
        AppLog.note("live", "steps withdrawn (\(result.status))")
    }
}
