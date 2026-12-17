// The account's open server→client requests (spec 1x §3.2–§3.5): every approval, question and password prompt the
// gateway asked this phone, answered exactly once. One per account (AppModel); chats read their slice through a
// `PromptChatLink` (LiveChatSession+Prompts.swift). Main actor. Typed answers never leave memory (Q15): drafts are
// dropped on answer, cancel and sign-out, and nothing here is logged or cached.

import CryptoKit
import Foundation
import Synchronization

@MainActor final class ServerRequestCenter {
    struct Timing {
        var probeDebounce: Duration = .milliseconds(750)
        /// Entries no resume/activate/replay named within this long of a new socket's ready are dropped (rule 7).
        var staleDrop: Duration = .seconds(15)
        /// A running clarify tool with no question this long after its `tool.start` is probed (§3.5).
        var undeliveredAfter: Duration = .seconds(4)
        /// How soon after a tool starts to check `approval.pending` for queue-only approvals (#530).
        var approvalPollDelay: Duration = .seconds(1)
        var approvalPollInterval: Duration = .seconds(3)
        /// An answered approval card fades out this long before it goes (§4.2).
        var leaving: Duration = .milliseconds(200)
        var approvalRespondTimeout: Duration = .seconds(330)
        var approvalUnconfirmedAfter: TimeInterval = 30
        var lockTimeout: Duration = .seconds(30)
        var recentlyAnsweredTTL: TimeInterval = 600
        var timeoutCacheTTL: TimeInterval = 300
        /// A save-login answer is held at most this long for a `request.cancel` saying Hermes dropped it (late logins).
        var sentLoginHold: Duration = .seconds(30)
        /// A pruned save-login is remembered this long for a replayed `request.cancel` saying the bot stopped waiting.
        var prunedLoginTTL: TimeInterval = 3600
        static let standard = Timing()
    }

    enum EntryState: Equatable { case open, answering, unconfirmed, leaving }

    /// A displayed decision is a capability for one incarnation, not an id lookup on the focused gateway.
    /// A cold launch deliberately cannot revive this capability: open the card and review it again.
    nonisolated struct ApprovalTarget: Codable, Hashable, Sendable {
        let account: String
        let center: String
        let incarnation: String
        let runtime: String
        let id: String
        let requestId: String
        let generation: Int?
        let digest: String
        let expiresAt: Date?
        let epoch: Int
        let offeredChoices: [String]
        let socket: ApprovalSocket.Context
    }
    private let approvalAuthority = UUID().uuidString

    func approvalTarget(_ id: String) -> ApprovalTarget? {
        guard !shutDown, let entry = entries.first(where: { $0.id == id && $0.kind == .approval && $0.state == .open }),
              !entry.approvalStale, !approvalIsSpent(entry), let socket = entry.approvalContext,
              socket == client.approvalSocket?.context(entry.sessionId, profile: socket.profile),
              entry.srqOpen || socket.dialect != .rawOnly,
              socket.dialect != .openClaw,
              socket.dialect != .authority || (socket.subscription != nil && entry.params["execution_generation"]?.int != nil),
              !entry.srqOpen || (entry.epoch == socket.epoch && answerer != nil),
              !entry.inferredOwner || routes(entry.sessionId) == [Route(session: entry.sessionId, profile: socket.profile)],
              !Self.offeredApprovalChoices(entry.params).isEmpty,
              let requestId = entry.immutableRequestId, !requestId.isEmpty else { return nil }
        return ApprovalTarget(account: client.account.id, center: approvalAuthority, incarnation: entry.incarnation,
                              runtime: entry.sessionId, id: entry.id, requestId: requestId,
                              generation: entry.params["execution_generation"]?.int,
                              digest: Self.approvalDigest(of: entry.params), expiresAt: approvalDeadline(entry),
                              epoch: entry.epoch, offeredChoices: Self.offeredApprovalChoices(entry.params), socket: socket)
    }

    func answerApproval(_ target: ApprovalTarget, _ choice: ApprovalChoice, reason: String? = nil, source: ApprovalAnswerSource = .button) async throws -> AnswerOutcome {
        expireApprovals()
        guard target.account == client.account.id, target.center == approvalAuthority,
              approvalTarget(target.id) == target else { return .gone }
        return try await answerApproval(target.id, choice, reason: reason, expectedDigest: target.digest, source: source)
    }

    /// One open srq, or a queue-backed approval with no srq (`srqOpen == false`, id "queue:<request_id>").
    struct Entry {
        let id: String
        var incarnation = UUID().uuidString
        var kind: PromptKind
        var sessionId: String
        var params: JSONValue
        var srqOpen: Bool
        /// Immutable approval UUID from params.request_id, never derived from the runtime or srq transport id.
        var queueRequestId: String?
        var immutableRequestId: String? { queueRequestId }
        var deliveredSeq: Int
        var epoch: Int
        var firstSeen: Date
        var state: EntryState = .open
        var answering: ApprovalChoice?
        var approvalStale = false
        var inferredOwner = false
        var approvalContext: ApprovalSocket.Context?
        var approvalProfile: String? { approvalContext?.profile }
        var lastConfirmed: Date? = nil
        /// Stable while a queue projection upgrades to its live transport alias.
        var logicalId = UUID().uuidString
        /// The `gateway.ready` generation that still has to confirm it (rule 7); nil = confirmed.
        var unconfirmedSince: Int?
        /// A `vault.save_login` the bot stopped waiting for (timed out, or the gateway shut down): Hermes drops a late
        /// answer and has told the bot the user declined. Kept, with no srq, so the login can still be given: it goes
        /// to the bot's Passwords & Logins (`vault.add`) and the chat tells the bot, which starts it again.
        var late = false
        /// A gateway-hosted Hermes's shared question (`clarify.request` event, id = its `prompt_id`; `srqOpen` false):
        /// answered with `clarify.respond`, never `clarify.lock` or a response frame.
        var prompt: SharedPrompt?

        /// [v0.23.6] Non-nil when a clarify request belongs to a mid-turn plugin `slash.exec` (`owner`), not the active turn.
        var clarifyOwner: String? {
            guard kind == .clarify else { return nil }
            let raw = params["owner"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? nil : raw
        }
    }

    /// [authority] A session authority asks one question per `clarify.request` event, keyed by `prompt_id` and bound
    /// to the turn that asked it (HA:gateway/session_pending_controls.py `register_clarify`; Hermes Desktop delivers
    /// these as its question card too, HA:apps/desktop/src/api/client.ts `deliverCanonicalPrompt`).
    struct SharedPrompt: Equatable {
        let promptId: String
        let generation: Int
    }

    /// What a runtime id belongs to (fed by every chat's runtime bind).
    struct Runtime: Equatable {
        var profileParam: String?
        var profile: String
        var storedId: String?
    }

    static let windowOwned: Set<String> = ["terminal.read", "preview.read", "window.read", "preview.act", "tour"]
    /// `runtimes` keeps at most this many (least recently bound go first; a chat's own and any with an entry stay).
    static let runtimeCap = 256
    static let notShownCode = 4404
    static let notShownMessage = "This window is not showing the session."
    /// `request.cancel` reasons that mean the bot stopped waiting on its own, not a Stop: a login withdrawn for one of
    /// them stays as a late login.
    static let botStoppedWaiting: Set<String> = ["timeout", "shutdown"]

    let client: any GatewayClient
    /// Client identity, not profile/session strings, determines the gateway authority.
    func owns(_ candidate: any GatewayClient) -> Bool {
        !shutDown && client === candidate && client.account.id == candidate.account.id
    }
    private struct ApprovalIdentity: Hashable {
        let session: String
        let id: String
        var generation: Int? = nil
        var kind = "approval"
        var profile: String? = nil
    }
    // A center belongs to one owning client. All surfaces share this claim, independent of transport alias.
    // Do not release an ambiguous write on reconnect or redelivery: it may already have reached the server.
    private final class ApprovalClaims {
        weak var client: (any GatewayClient)?
        var identities: Set<ApprovalIdentity> = []
        init(_ client: any GatewayClient) { self.client = client }
    }
    private static var approvalClaims: [ApprovalClaims] = []
    /// Shared by chat, Favorites and hosted-room controllers for this exact owning client.
    static func claimApproval(client: any GatewayClient, runtime: String, request: String, generation: Int?, profile: String? = nil) -> Bool {
        approvalClaims.removeAll { $0.client == nil }
        let claims: ApprovalClaims
        if let existing = approvalClaims.first(where: { $0.client === client }) { claims = existing }
        else { claims = ApprovalClaims(client); approvalClaims.append(claims) }
        return claims.identities.insert(ApprovalIdentity(session: runtime, id: request, generation: generation, profile: profile)).inserted
    }
    static func releaseUnsentApproval(client: any GatewayClient, runtime: String, request: String, generation: Int?, profile: String?) {
        approvalClaims.first(where: { $0.client === client })?.identities.remove(
            ApprovalIdentity(session: runtime, id: request, generation: generation, profile: profile))
    }
    private func approvalIsSpent(_ entry: Entry) -> Bool {
        guard let request = entry.immutableRequestId else { return false }
        return Self.approvalClaims.first(where: { $0.client === client })?.identities.contains(
            ApprovalIdentity(session: entry.sessionId, id: request, generation: entry.params["execution_generation"]?.int, profile: entry.approvalProfile)) == true
    }

    private var settledApprovals: Set<ApprovalIdentity> = []
    private var settlementOrder: [ApprovalIdentity] = []
    private func rememberSettlementIdentity(_ identity: ApprovalIdentity) {
        guard settledApprovals.insert(identity).inserted else { return }
        settlementOrder.append(identity)
        while settlementOrder.count > 512 { settledApprovals.remove(settlementOrder.removeFirst()) }
    }
    private func isSettled(_ session: String, _ id: String, generation: Int? = nil, kind: String = "approval", profile: String?) -> Bool {
        settledApprovals.contains(ApprovalIdentity(session: session, id: id, generation: generation, kind: kind, profile: profile))
    }
    private func rememberSettlement(_ entry: Entry) {
        let generation = entry.params["execution_generation"]?.int
        rememberSettlementIdentity(ApprovalIdentity(session: entry.sessionId, id: entry.id, generation: generation, kind: "transport", profile: entry.approvalProfile))
        if let request = entry.queueRequestId {
            rememberSettlementIdentity(ApprovalIdentity(session: entry.sessionId, id: request, generation: generation, profile: entry.approvalProfile))
        }
    }
    var timing: Timing
    var now: () -> Date = Date.init
    /// False under the `HQNNoServerRequests` kill switch (R1): nothing is shown or answered (M1 behaviour).
    let enabled: Bool

    /// A session's needs-input changed (Bots row, spec 1x §3.6): its runtime id, profile, stored id, kind (nil =
    /// nothing waits). Told again for the same runtime when its stored id becomes known while it waits.
    var onNeedsInput: ((_ runtime: String, _ profile: String, _ storedId: String?, _ kind: NeedsInput?, _ detail: String?) -> Void)?
    /// Requests that went (answered, withdrawn, pruned, signed out), after the chats heard of it: the account's kept
    /// password sheets drop theirs and clear their text (App, `PromptSheetStore`; Q15, R6).
    var onRemoved: ((Set<String>) -> Void)?
    /// [notifications] A request reached the phone for the first time (its chat may be off screen: a local alert).
    var onArrived: ((Entry, Runtime?) -> Void)?

    private(set) var entries: [Entry] = []
    private typealias Route = ApprovalSocket.Route
    private var approvalOwners: [Route: Runtime] = [:]
    private var attaching: Set<Route> = []
    private var writing: [String: (ApprovalTarget, ApprovalDecision)] = [:]

    private func routes(_ session: String) -> Set<Route> {
        var known = Set(approvalOwners.keys.filter { $0.session == session })
        if let socket = client.approvalSocket {
            known.formUnion(socket.subscriptions.keys.filter { $0.session == session })
            known.formUnion(socket.bindings.value.filter { $0.session == session })
        }
        return known
    }

    private func owner(_ session: String, event: GatewayEvent) -> Route? {
        if let explicit = event.route { return explicit.session == session ? explicit : nil }
        let known = routes(session)
        guard known.count <= 1 else { return nil }
        return known.first ?? Route(session: session, profile: nil)
    }

    func runtime(for entry: Entry) -> Runtime? {
        guard entry.kind == .approval else { return runtimes[entry.sessionId] }
        return approvalOwners[Route(session: entry.sessionId, profile: entry.approvalProfile)]
    }

    /// Recovery is read-only. Only the resulting scoped snapshot can mint a new capability.
    private func refreshApproval(_ route: Route) {
        guard client.approvalSocket?.dialect == .authority, !route.session.isEmpty,
              attaching.insert(route).inserted else { return }
        var params: [String: JSONValue] = ["session_id": .string(route.session), "omit_messages": true]
        params["profile"] = route.profile.map(JSONValue.string)
        Task { [weak self, client] in
            defer { self?.attaching.remove(route) }
            guard self?.shutDown == false else { return }
            _ = try? await client.call("session.resume", .object(params), timeout: .seconds(15))
        }
    }
    private(set) var runtimes: [String: Runtime] = [:]
    /// `runtimes`' keys, least recently bound first.
    private var runtimeOrder: [String] = []
    private var seq = 0
    /// Answered ids (§2.3). `epoch` is the socket the answer frame went out on; nil while it is in flight, or when an RPC
    /// result confirmed it reached Hermes (every re-delivery is then ignored).
    private struct Answered { let id: String; let at: Date; var epoch: Int? }
    private var recentlyAnswered: [Answered] = []
    /// Every entry id the last change fan-out saw (`onRemoved` reports the ones that went).
    private var knownIds: Set<String> = []
    private var drafts: [String: ClarifyDraft] = [:]
    private var approvalSeen: [(key: String, at: Date)] = []
    /// [v0.23.4] `(sessionId:requestId)` keys for which `approval.received` has been sent so its timeout clock starts.
    private var approvalReceivedSent: Set<String> = []
    private var stackSize: [String: Int] = [:]
    /// Bounded expired-receipt history by runtime, newest last.
    private var timedOut: [String: [String]] = [:]
    private var timeoutOrder: [String] = []
    private func noteTimeout(_ entry: Entry) {
        if timedOut[entry.sessionId] == nil { timeoutOrder.append(entry.sessionId) }
        var ids = timedOut[entry.sessionId] ?? []
        if !ids.contains(entry.logicalId) { ids.append(entry.logicalId) }
        timedOut[entry.sessionId] = Array(ids.suffix(16))
        while timeoutOrder.count > 128 { timedOut[timeoutOrder.removeFirst()] = nil }
    }
    /// [waiting-cards] A card in a chat's newest reply waits on you (a draft, an ask, an order): its words, by session.
    /// The card tools end the turn, so no request is open; this keeps the Bots row and Needs You honest.
    private var waitingCards: [String: String] = [:]
    private var sent: [String: SentClarify] = [:]
    private var undelivered: Set<String> = []
    private var liveTurns: Set<String> = []
    private var approvalsRevision: [Route: Int] = [:]
    /// What `onNeedsInput` was last told for each runtime id. Only what was told counts: a request re-delivered by a
    /// chat's `session.resume` reaches the centre before that chat binds its runtime id (`LocalEvent.openRequests`:
    /// "before its caller resumes"), and noting it as known then meant the rows were never told, so a bot whose
    /// approval was asked before this device attached had its card in the chat and no cue on its row (a tester,
    /// 2026-11-15: "a bot waiting for an action approval sometimes has no attention dot").
    private var toldNeeds: [Route: (kind: NeedsInput, storedId: String?, detail: String?)] = [:]
    private var links: [ObjectIdentifier: WeakLink] = [:]
    private var probeTasks: [String: Task<Void, Never>] = [:]
    private var probing: Set<String> = []
    private var clarifyWatch: [String: Task<Void, Never>] = [:]
    private var approvalWatch: [String: Task<Void, Never>] = [:]
    private var readyGeneration = 0
    private var staleTask: Task<Void, Never>?
    private var leavingTasks: [String: Task<Void, Never>] = [:]
    private var timeouts: [String: (value: TimeInterval, at: Date)] = [:]
    private var eventsTask: Task<Void, Never>?
    private var statesTask: Task<Void, Never>?
    /// Late logins: open save-logins a resume or a new socket pruned, kept (metadata only) for a replayed
    /// `request.cancel` showing the bot stopped waiting — the ring replays after the prune.
    private var prunedLogins: [(entry: Entry, at: Date)] = []
    /// Save-login answers that went out, held until their tool completes (seconds): a `request.cancel` for one means
    /// Hermes stopped waiting first and dropped it, and it is saved the late way without asking again.
    private var sentLogins: [String: (entry: Entry, value: String, at: Date)] = [:]
    private(set) var connection: ConnectionState = .connecting
    private var shutDown = false

    private struct WeakLink { weak var link: PromptChatLink? }

    init(client: any GatewayClient, timing: Timing = .standard, autoStart: Bool = true,
         enabled: Bool = ServerRequestsSwitch.enabled) {
        self.client = client
        self.timing = timing
        self.enabled = enabled
        connection = client.connectionState
        if autoStart { start() }
    }

    isolated deinit {
        eventsTask?.cancel()
        statesTask?.cancel()
    }

    nonisolated static func makeEventFilter() -> @Sendable (GatewayEvent) -> Bool {
        let allowedTypes: Set<String> = [
            LocalEvent.serverRequest, LocalEvent.openRequests, "gateway.ready",
            "request.cancel", "clarify.request", "clarify.settled", "approval.request", "approval.cancelled", "approval.settled",
            "message.start", "tool.start", "tool.complete", "message.complete", "error", "session.info",
        ]
        let seenLiveDelta = Mutex<Set<String>>(Set())
        return { event in
            let type = event.type
            if type == "message.delta" {
                return seenLiveDelta.withLock { seen in
                    if seen.count > 256 { seen.removeAll() }
                    return seen.insert(event.sessionId).inserted
                }
            }
            guard allowedTypes.contains(type) else { return false }
            if type == "gateway.ready" {
                seenLiveDelta.withLock { $0.removeAll() }
            } else if type == "message.complete" || type == "error"
                        || (type == "session.info" && event.payload["running"]?.bool == false) {
                seenLiveDelta.withLock { _ = $0.remove(event.sessionId) }
            }
            return true
        }
    }

    func start() {
        guard eventsTask == nil, !shutDown else { return }
        let events = client.events(where: Self.makeEventFilter())
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.receive(event)
            }
        }
        let states = client.connectionStates()
        statesTask = Task { [weak self] in
            for await state in states { self?.connection = state }
        }
    }

    /// Sign-out / account switch (rule 9): everything goes, drafts and kept sheets included.
    func shutdown() {
        shutDown = true
        eventsTask?.cancel(); eventsTask = nil
        expiryTask?.cancel(); expiryTask = nil
        statesTask?.cancel(); statesTask = nil
        staleTask?.cancel(); staleTask = nil
        (Array(probeTasks.values) + Array(clarifyWatch.values) + Array(approvalWatch.values) + Array(leavingTasks.values)).forEach { $0.cancel() }
        probeTasks = [:]; clarifyWatch = [:]; approvalWatch = [:]; leavingTasks = [:]
        let sessions = Set(entries.map(\.sessionId)).union(sent.keys).union(undelivered).union(waitingCards.keys)
        entries = []
        drafts = [:]
        sent = [:]
        timedOut = [:]
        waitingCards = [:]
        undelivered = []
        recentlyAnswered = []
        approvalReceivedSent = []
        prunedLogins = []
        sentLogins = [:]
        for session in sessions { changed(session) }
        if !knownIds.isEmpty {
            let gone = knownIds
            knownIds = []
            onRemoved?(gone)
        }
        links = [:]
        runtimes = [:]
        runtimeOrder = []
    }

    private var answerer: ServerRequestAnswering? { client as? ServerRequestAnswering }

    /// [preview-tab] Answers `preview.read` for a session (its runtime id) with the open Browser tab's page as JSON, or
    /// nil when no tab of that chat is open in this app. Set by the app (App/Browser/PreviewTab.swift).
    var previewReader: ((_ session: String, _ params: JSONValue) async -> String?)?
    /// [preview-tab] Answers `preview.act` (`drive_preview` / `annotate_preview`) for a session with the action result
    /// JSON, or nil when no tab of that chat is open here. Set by the app (App/Browser/PreviewTab.swift).
    var previewActor: ((_ session: String, _ params: JSONValue) async -> String?)?

    // MARK: Chats

    func register(_ link: PromptChatLink) {
        links[ObjectIdentifier(link)] = WeakLink(link: link)
        links = links.filter { $0.value.link != nil }
    }

    func unregister(_ link: PromptChatLink) { links[ObjectIdentifier(link)] = nil }

    private func links(for session: String) -> [PromptChatLink] {
        links.values.compactMap(\.link).filter { $0.covers(session) }
    }

    /// A chat bound a runtime id (rule 8: entries under its previous runtime for the same stored id go).
    func bound(runtime: String, previous: String?, profile: String, profileParam: String?, storedId: String?) {
        let binding = Runtime(profileParam: profileParam, profile: profile, storedId: storedId)
        let route = Route(session: runtime, profile: profileParam)
        approvalOwners[route] = binding
        client.approvalSocket?.bindings.mutate { $0.insert(route) }
        // Pre-bind srqs have no authority. Adopt once, before projecting or claiming;
        // never retarget an already scoped incarnation to a different owner.
        if routes(runtime) == [route], let socket = client.approvalSocket {
            for i in entries.indices where entries[i].kind == .approval && entries[i].srqOpen
                && entries[i].sessionId == runtime && entries[i].epoch == socket.epoch && entries[i].approvalContext == nil {
                entries[i].approvalContext = socket.context(runtime, profile: profileParam)
                entries[i].incarnation = UUID().uuidString
            }
        }
        runtimes[runtime] = binding
        runtimeOrder.removeAll { $0 == runtime }
        runtimeOrder.append(runtime)
        evictRuntimes()
        if let previous, previous != runtime {
            // A late login belongs to the chat, not to a runtime: it moves to the new one.
            for i in entries.indices where entries[i].sessionId == previous && entries[i].late { entries[i].sessionId = runtime }
            for i in prunedLogins.indices where prunedLogins[i].entry.sessionId == previous { prunedLogins[i].entry.sessionId = runtime }
            let old = entries.filter { $0.sessionId == previous && $0.kind != .approval }
            if !old.isEmpty {
                entries.removeAll { $0.sessionId == previous && $0.kind != .approval }
                old.forEach { drafts[$0.id] = nil }
                bumpApprovals(previous)
                changed(previous)
            }
            if sent[previous] != nil || undelivered.contains(previous) {
                sent[previous] = nil
                undelivered.remove(previous)
                changed(previous)
            }
            // [waiting-cards] The chat's waiting card goes with it to the new runtime.
            if let card = waitingCards.removeValue(forKey: previous) {
                waitingCards[runtime] = card
                changed(previous)
            }
            timedOut[previous] = nil
        }
        changed(runtime)
    }

    /// Over the cap, the least recently bound go, never one a chat covers now or one with an open entry (their
    /// `profile` routing and the Bots row's mapping must survive).
    private func evictRuntimes() {
        guard runtimes.count > Self.runtimeCap else { return }
        let live = Set(links.values.compactMap(\.link).flatMap(\.sessionIds)).union(entries.map(\.sessionId))
        var i = 0
        while runtimes.count > Self.runtimeCap, i < runtimeOrder.count {
            let id = runtimeOrder[i]
            if live.contains(id) { i += 1; continue }
            runtimes[id] = nil
            approvalOwners = approvalOwners.filter { $0.key.session != id }
            runtimeOrder.remove(at: i)
        }
    }

    // MARK: Reads

    /// One chat's view: the requests of its runtime ids (oldest first).
    func prompts(for sessions: [String], profiles: [String: String]? = nil) -> ChatPrompts {
        var out = ChatPrompts()
        let set = Set(sessions)
        for entry in entries where set.contains(entry.sessionId) {
            switch entry.kind {
            case .approval:
                if let profiles, profiles[entry.sessionId] != (entry.approvalProfile ?? "") { continue }
                out.approvals.append(approvalPrompt(entry))
            case .clarify:
                let questions = ClarifyText.normalize(entry.params["questions"])
                let prompt = ClarifyPrompt(id: entry.id, questions: questions,
                                           lockedAnswers: ClarifyText.lockedAnswers(entry.params["answers"]),
                                           sending: entry.state == .answering,
                                           owner: entry.clarifyOwner)
                out.clarifies.append(prompt)
                // [v0.23.6] Keep turn clarifies and mid-turn plugin clarifies separate: show an active plugin
                // clarify in front so it can be answered without clobbering the active turn's clarify underneath.
                if prompt.isPluginOwned {
                    out.clarify = prompt
                } else if out.clarify == nil {
                    out.clarify = prompt
                }
            default:
                // An answer on its way keeps its sheet (with its text) until it is sent; a failure reopens it (§2.3).
                out.values.append(ValuePrompt(id: entry.id, kind: entry.kind, params: entry.params,
                                              sending: entry.state != .open, late: entry.late))
            }
        }
        for session in sessions {
            out.approvalStackTotal = max(out.approvalStackTotal, stackSize[session] ?? 0)
            out.timedOut.formUnion(timedOut[session] ?? [])
            if out.sentClarify == nil { out.sentClarify = sent[session] }
            if undelivered.contains(session) && out.clarify == nil { out.clarifyUndelivered = true }
        }
        out.approvals.sort {
            if $0.unconfirmed != $1.unconfirmed { return !$0.unconfirmed }
            return $0.unconfirmed ? $0.firstSeen > $1.firstSeen : $0.firstSeen < $1.firstSeen
        }
        out.approvalStackTotal = max(out.approvalStackTotal, out.approvals.count)
        return out
    }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    /// [quick-actions] Snapshot of every open approval or clarify question across all sessions for Favorites live cards.
    struct OpenPromptSummary: Identifiable {
        let id: String
        let sessionId: String
        let profile: String?
        let storedSessionId: String?
        let approval: ApprovalPrompt?
        let clarify: ClarifyPrompt?
    }

    func allOpenPrompts() -> [OpenPromptSummary] {
        entries.sorted {
            if $0.approvalStale != $1.approvalStale { return !$0.approvalStale }
            return $0.approvalStale ? $0.firstSeen > $1.firstSeen : $0.firstSeen < $1.firstSeen
        }.compactMap { entry in
            guard entry.state != .leaving else { return nil }
            let rt = runtime(for: entry)
            switch entry.kind {
            case .approval:
                return OpenPromptSummary(
                    id: entry.id,
                    sessionId: entry.sessionId,
                    profile: rt?.profile ?? entry.approvalProfile,
                    storedSessionId: rt?.storedId,
                    approval: approvalPrompt(entry),
                    clarify: nil
                )
            case .clarify:
                let questions = ClarifyText.normalize(entry.params["questions"])
                let prompt = ClarifyPrompt(id: entry.id, questions: questions,
                                           lockedAnswers: ClarifyText.lockedAnswers(entry.params["answers"]),
                                           sending: entry.state == .answering,
                                           owner: entry.clarifyOwner)
                return OpenPromptSummary(
                    id: entry.id,
                    sessionId: entry.sessionId,
                    profile: rt?.profile,
                    storedSessionId: rt?.storedId,
                    approval: nil,
                    clarify: prompt
                )
            default:
                return nil
            }
        }
    }

    func draft(_ requestId: String) -> ClarifyDraft? { drafts[requestId] }

    func saveDraft(_ requestId: String, _ draft: ClarifyDraft) {
        guard entries.contains(where: { $0.id == requestId }) else { return }
        drafts[requestId] = draft
    }

    nonisolated private static func approvalKind(of params: JSONValue) -> ApprovalKind {
        guard let raw = params["kind"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              let kind = ApprovalKind(rawValue: raw) else { return .command }
        return kind
    }

    nonisolated private static func approvalChoices(of params: JSONValue) -> [String]? {
        params["choices"]?.array?.compactMap(\.string) ?? (params["smart_denied"]?.bool == true ? ["once", "deny"] : nil)
    }

    nonisolated private static func approvalScopeFlags(of params: JSONValue, kind: ApprovalKind, choices: [String]?) -> (allowSession: Bool, allowAlways: Bool) {
        // [v0.23.4] Sandbox folder/website approvals never offer "Allow for This Chat" (`session`), even if `choices` lists it.
        // Fail closed when `choices` is absent: require explicit `== true` rather than `!= false`.
        let allowSession = kind == .command ? (choices?.contains("session") ?? (params["allow_session"]?.bool == true)) : false
        let allowAlways = choices?.contains("always") ?? (params["allow_permanent"]?.bool == true)
        return (allowSession, allowAlways)
    }

    /// Canonical SHA-256 digest of security-relevant approval fields (`kind`, `command`, `path`, `access`, `host`,
    /// `choices`, `allowSession`, `allowAlways`) to detect TOCTOU parameter mutations on re-delivery or upgrade.
    nonisolated static func approvalDigest(of params: JSONValue) -> String {
        let kind: ApprovalKind = {
            guard let raw = params["kind"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let parsed = ApprovalKind(rawValue: raw) else { return .command }
            return parsed
        }()
        let choices = params["choices"]?.array?.compactMap(\.string) ?? (params["smart_denied"]?.bool == true ? ["once", "deny"] : nil)
        let allowSession = kind == .command ? (choices?.contains("session") ?? (params["allow_session"]?.bool == true)) : false
        let allowAlways = choices?.contains("always") ?? (params["allow_permanent"]?.bool == true)
        let command = params["command"]?.string ?? ""
        let path = params["path"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let access = params["access"]?.string.flatMap(ApprovalAccessLevel.init(rawValue:))?.rawValue ?? ""
        let host = params["host"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var canonical = ""
        func appendField(_ label: String, _ value: String) {
            canonical += "\(label)=\(value.utf8.count):\(value)\n"
        }
        if let edit = params["edit"] {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            appendField("edit", (try? encoder.encode(edit))?.base64EncodedString() ?? "invalid")
        }
        appendField("kind", kind.rawValue)
        appendField("command", command)
        appendField("path", path)
        appendField("access", access)
        appendField("host", host)
        // These fields are displayed or define the permanent rule; changing any requires a fresh review.
        for field in ["description", "pattern", "label", "risk", "_hq_approval_kind", "_hq_approval_incarnation"] {
            appendField(field, params[field]?.string ?? "")
        }
        // Match the wire contract, not the legacy display-only `pattern` spelling.
        appendField("pattern_key_present", params["pattern_key"] == nil ? "0" : "1")
        appendField("pattern_key", params["pattern_key"]?.string ?? "")
        appendField("pattern_keys_present", params["pattern_keys"] == nil ? "0" : "1")
        if let patterns = params["pattern_keys"]?.array {
            appendField("pattern_keys_count", "\(patterns.count)")
            for pattern in patterns {
                appendField("pattern_key_element_present", pattern.string == nil ? "0" : "1")
                appendField("pattern_key_element", pattern.string ?? "")
            }
        }
        if let choices {
            appendField("choices_present", "1")
            appendField("choices_count", "\(choices.count)")
            for choice in choices { appendField("choice", choice) }
        } else {
            appendField("choices_present", "0")
        }
        appendField("allowSession", allowSession ? "1" : "0")
        appendField("allowAlways", allowAlways ? "1" : "0")
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func offeredApprovalChoices(_ params: JSONValue) -> [String] {
        if let choices = approvalChoices(of: params) {
            return choices.filter { $0 != "session" || approvalKind(of: params) == .command }
        }
        let flags = approvalScopeFlags(of: params, kind: approvalKind(of: params), choices: nil)
        return ["once", "deny"] + (flags.0 ? ["session"] : []) + (flags.1 ? ["always"] : [])
    }

    private func approvalPrompt(_ entry: Entry) -> ApprovalPrompt {
        let p = entry.params
        let kind = Self.approvalKind(of: p)
        let choices = Self.approvalChoices(of: p)
        let (allowSession, allowAlways) = Self.approvalScopeFlags(of: p, kind: kind, choices: choices)
        let path = p["path"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let access = p["access"]?.string.flatMap(ApprovalAccessLevel.init(rawValue:))
        let host = p["host"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = p["label"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let risk = p["risk"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        return ApprovalPrompt(id: entry.id, command: p["command"]?.string ?? "", description: p["description"]?.string ?? "",
                              allowSession: allowSession, allowAlways: allowAlways, clockKey: clockKey(entry),
                              firstSeen: entry.firstSeen, answering: entry.answering, leaving: entry.state == .leaving,
                              kind: kind, path: path?.isEmpty == false ? path : nil, access: access,
                              host: host?.isEmpty == false ? host : nil, label: label?.isEmpty == false ? label : nil,
                              risk: risk?.isEmpty == false ? risk : nil, digest: Self.approvalDigest(of: p), expiresAt: approvalDeadline(entry),
                              unconfirmed: entry.approvalStale || entry.state == .unconfirmed || (entry.state == .open && approvalIsSpent(entry)),
                              target: approvalTarget(entry.id), logicalId: entry.logicalId,
                              offeredChoices: Self.offeredApprovalChoices(p))
    }

    private func clockKey(_ entry: Entry) -> String {
        if let request = entry.queueRequestId, !request.isEmpty { return request }
        return "rpc:\(entry.id)"
    }

    /// When an approval first reached the phone (a replay keeps the first time). Capped at 64 keys.
    private func seenAt(_ key: String) -> Date {
        if let known = approvalSeen.first(where: { $0.key == key }) { return known.at }
        let at = now()
        approvalSeen.append((key, at))
        if approvalSeen.count > 64 { approvalSeen.removeFirst() }
        return at
    }

    // MARK: Events

    func receive(_ event: GatewayEvent) {
        guard !shutDown else { return }
        seq += 1
        let session = event.sessionId
        if let epoch = event.socketEpoch, epoch != client.approvalSocket?.epoch { return }
        switch event.type {
        case LocalEvent.serverRequest: if enabled { delivered(event) }
        case LocalEvent.openRequests: if enabled { authoritative(event) }
        case "gateway.ready": socketReady()
        case "request.cancel": withdrawn(event)
        case "clarify.request": if enabled { promptAsked(event) }
        case "clarify.settled": promptSettled(event)
        case "approval.request":
            guard enabled, let socket = client.approvalSocket else { return }
            guard let route = owner(session, event: event) else {
                for candidate in routes(session) { refreshApproval(candidate) }
                return
            }
            if socket.dialect == .authority {
                // Replay restores history, not subscription or a still-live waiter.
                guard !event.replayed, socket.context(session, profile: route.profile).subscription != nil else {
                    refreshApproval(route)
                    return
                }
                guard var row = event.payload.object, let id = row["prompt_id"]?.string, !id.isEmpty,
                      let generation = row["execution_generation"]?.int ?? event.generation,
                      event.generation.map({ $0 == generation }) ?? true,
                      row["choices"]?.array != nil else { return }
                row["request_id"] = .string(id)
                row["execution_generation"] = .number(Double(generation))
                reconcileApprovals(route, [.object(row)], canonical: true)
            }
            replayApprovals(route)
        case "approval.cancelled": approvalsCancelled(event)
        case "approval.settled": approvalSettled(event)
        case "message.start":
            liveTurns.insert(session)
            agentMovedOn(session)
        case "message.delta":
            liveTurns.insert(session)
        case "tool.start":
            liveTurns.insert(session)
            if event.payload["name"]?.string == "clarify" {
                watchClarify(session, toolId: event.payload["tool_id"]?.string)
            } else if enabled {
                watchApproval(session)
            }
        case "tool.complete":
            approvalWatch.removeValue(forKey: session)?.cancel()
            if event.payload["name"]?.string == "clarify" { clarifySettled(session) }
            // The vault tool returned after our login answer: Hermes took it (a dropped one is cancelled first).
            if event.payload["name"]?.string?.hasPrefix("browser_vault") == true { forgetSentLogins(session) }
            if let route = owner(session, event: event), entries.contains(where: {
                $0.sessionId == session && $0.approvalProfile == route.profile && $0.kind == .approval && !$0.srqOpen
            }) { refreshApproval(route) }
            agentMovedOn(session)
        case "message.complete", "error":
            guard !session.isEmpty else { return }
            approvalWatch.removeValue(forKey: session)?.cancel()
            if event.type == "message.complete" { forgetSentLogins(session); dropSharedPrompts(session) }
            turnEnded(session)
            clarifySettled(session)
            agentMovedOn(session)
        case "session.info":
            if event.payload["running"]?.bool == true { liveTurns.insert(session) }
            else if event.payload["running"]?.bool == false, liveTurns.contains(session) { turnEnded(session) }
            // Rule 3: the queue is replayed for a chat on screen (a queue-only approval has no srq to announce it).
            if entries.contains(where: { $0.sessionId == session && $0.kind == .approval })
                || links(for: session).contains(where: { $0.isObserving }) { replayApprovals(session) }
        default: break
        }
    }

    // Rule 1: a request (live, or re-delivered from `open_requests`).
    private func delivered(_ event: GatewayEvent) {
        let p = event.payload
        guard let id = p["id"]?.string, let method = p["method"]?.string else { return }
        let params = p["params"] ?? .object([:])
        let session = event.sessionId.isEmpty ? (params["session_id"]?.string ?? "") : event.sessionId
        let explicit = event.route ?? params["profile"]?.string.map { Route(session: session, profile: $0) }
        let route = explicit ?? owner(session, event: event)
        let known = routes(session)
        let context = explicit == nil && known.isEmpty ? nil : client.approvalSocket?.context(session, profile: route?.profile)
        if method == PromptKind.approval.rawValue, route == nil || route?.session != session
            || params["profile"]?.string.map({ $0.isEmpty || $0 != route?.profile }) == true
            || params["session_id"]?.string.map({ $0 != session }) == true {
            entries.removeAll { $0.id == id && $0.kind == .approval }
            changed(session)
            return
        }
        let epoch = p["epoch"]?.int ?? 0
        let replayed = p["replayed"]?.bool == true
        // Revoke incoming transport rebinding before *any* replay/dedup/settlement shortcut.
        if let i = entries.firstIndex(where: { $0.id == id }), entries[i].kind == .approval,
           (method != PromptKind.approval.rawValue || entries[i].sessionId != session
            || entries[i].approvalProfile != route?.profile
            || entries[i].immutableRequestId != params["request_id"]?.string
            || entries[i].params["execution_generation"]?.int != params["execution_generation"]?.int) {
            let old = entries.remove(at: i)
            leavingTasks.removeValue(forKey: old.id)?.cancel()
            changed(old.sessionId)
            return
        }
        guard !alreadyAnswered(id, deliveredOn: epoch) else { return }
        if method == "preview.read", let previewReader {
            // [preview-tab] The bot reads the Browser tab it opened in this chat (`desktop_preview` action=read): the
            // page's text as Hermes Desktop answers it (`{value: JSON}`). No tab here: declined as before.
            Task { [weak self] in
                let value = await previewReader(session, params)
                guard let self, !self.shutDown else { return }
                if let value {
                    self.sendResult(id, .object(["value": .string(value)]))
                } else if self.answerer?.declinesNotShown == true {
                    self.sendError(id, code: Self.notShownCode, message: Self.notShownMessage)
                }
            }
            return
        }
        if method == "preview.act", let previewActor {
            // [preview-tab] The bot drives or annotates the open in-app Browser tab (`drive_preview` /
            // `annotate_preview`). No tab here: declined as before so another open desktop window can answer.
            Task { [weak self] in
                let value = await previewActor(session, params)
                guard let self, !self.shutDown else { return }
                if let value {
                    self.sendResult(id, .object(["value": .string(value)]))
                } else if self.answerer?.declinesNotShown == true {
                    self.sendError(id, code: Self.notShownCode, message: Self.notShownMessage)
                }
            }
            return
        }
        if Self.windowOwned.contains(method) {
            // Q3: the phone shows no pane. A decline is one client's vote; with no decline support, stay silent.
            guard answerer?.declinesNotShown == true else { return }
            sendError(id, code: Self.notShownCode, message: Self.notShownMessage)
            return
        }
        guard let kind = PromptKind(rawValue: method) else {
            // Q4: setup_choose, display.install.sudo, anything new.
            AppLog.note("chat", "server request \(method) \(AppLog.tag(id)) for \(AppLog.tag(session)): no handler, refused")
            sendError(id, code: -32601, message: "no handler for server request: \(method)")
            return
        }
        let clarifyOwner: String? = kind == .clarify
            ? (params["owner"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            : nil
        if !entries.contains(where: { $0.id == id }), clarifyOwner == nil, links(for: session).contains(where: { $0.turnInterrupted }) {
            // The user already stopped this turn: refuse rather than park a card for a dead turn (§2.3).
            // [v0.23.6] Plugin clarifies (`owner != nil`) belong to their slash command, not the stopped turn.
            AppLog.trace("chat", "server request \(kind.rawValue) \(AppLog.tag(id)) for \(AppLog.tag(session)): turn was stopped, refused")
            if kind == .clarify { sendResult(id, .object([:])) } else { sendError(id, code: -32603, message: "session interrupted") }
            return
        }
        if kind == .clarify, ClarifyText.normalize(params["questions"]).isEmpty {
            sendResult(id, .object([:]))
            return
        }
        // [v0.23.4] Upstream contract: an `access` request without `path` or a `network` request without `host` is
        // refused with an error and shows no card.
        if kind == .approval {
            let approvalKind = Self.approvalKind(of: params)
            if approvalKind == .access, (params["path"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
                sendError(id, code: -32602, message: "access approval requires path")
                return
            }
            if approvalKind == .network, (params["host"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "").isEmpty {
                sendError(id, code: -32602, message: "network approval requires host")
                return
            }
        }
        let queueRequest = kind == .approval ? params["request_id"]?.string.flatMap { $0.isEmpty ? nil : $0 } : nil
        if kind == .approval, isSettled(session, id, generation: params["execution_generation"]?.int, kind: "transport", profile: route?.profile)
            || queueRequest.map({ isSettled(session, $0, generation: params["execution_generation"]?.int, profile: route?.profile) }) == true { return }
        if kind == .approval, replayed, let queueRequest {
            approvalReceivedSent.remove("\(route?.profile ?? ""):\(session):\(queueRequest):\(epoch)")
        }
        AppLog.trace("chat", "server request \(kind.rawValue) \(AppLog.tag(id)) for \(AppLog.tag(session)): \(entries.contains(where: { $0.id == id }) ? "again, params refreshed" : "shown"), replayed=\(replayed), epoch \(epoch)")
        if let queueRequest, let alias = entries.first(where: {
            $0.kind == .approval && $0.srqOpen && $0.id != id && $0.sessionId == session && $0.approvalProfile == route?.profile
                && $0.immutableRequestId == queueRequest
                && $0.params["execution_generation"]?.int == params["execution_generation"]?.int
        }) {
            // Identical aliases are redundant; conflicting aliases revoke the displayed authorization.
            if Self.approvalDigest(of: alias.params) != Self.approvalDigest(of: params) {
                entries.removeAll { $0.logicalId == alias.logicalId }
                leavingTasks.removeValue(forKey: alias.id)?.cancel()
                changed(session)
            }
            return
        }
        if let i = entries.firstIndex(where: { $0.id == id }) {
            guard entries[i].sessionId == session,
                  entries[i].params["execution_generation"]?.int == params["execution_generation"]?.int,
                  kind != .approval || entries[i].immutableRequestId == queueRequest else {
                // A reused transport alias revokes the old displayed decision. Do not retain A under B's socket id.
                let old = entries.remove(at: i)
                leavingTasks.removeValue(forKey: id)?.cancel()
                changed(old.sessionId)
                return
            }
            // Security: never allow a same-ID re-delivery to mutate an open approval's security-relevant parameters
            // (or change prompt kind) in place under the same confirmation state.
            if entries[i].kind != kind {
                AppLog.note("chat", "server request \(AppLog.tag(id)) changed kind; displayed authorization revoked")
                let old = entries.remove(at: i)
                leavingTasks.removeValue(forKey: old.id)?.cancel()
                changed(old.sessionId)
                return
            }
            if entries[i].kind == .approval {
                let oldDigest = Self.approvalDigest(of: entries[i].params)
                let newDigest = Self.approvalDigest(of: params)
                if oldDigest != newDigest {
                    AppLog.note("chat", "server request approval \(AppLog.tag(id)) changed security fields; displayed authorization revoked")
                    let old = entries.remove(at: i)
                    leavingTasks.removeValue(forKey: old.id)?.cancel()
                    changed(old.sessionId)
                    return
                }
            }
            // Redelivery confirms existence, not permission to spend an ambiguous write again.
            if kind == .approval, entries[i].state == .unconfirmed || (entries[i].state == .answering && entries[i].epoch != epoch) {
                entries[i].state = .unconfirmed
                entries[i].answering = nil
            }
            // Same request again: take the new params (a replay may add clarify `answers`).
            entries[i].params = Self.preservingDeadline(params, from: entries[i].params)
            if kind == .approval, entries[i].epoch != epoch {
                entries[i].incarnation = UUID().uuidString
            }
            entries[i].approvalStale = entries[i].state == .unconfirmed
            entries[i].lastConfirmed = now()
            entries[i].epoch = epoch
            if kind == .approval {
                entries[i].approvalContext = context
                entries[i].inferredOwner = explicit == nil
            }
            entries[i].srqOpen = true
            entries[i].late = false
            entries[i].unconfirmedSince = nil
            entries[i].deliveredSeq = seq
        } else if let queueRequest, let i = entries.firstIndex(where: { !$0.srqOpen && $0.sessionId == session && $0.approvalProfile == route?.profile
            && $0.params["execution_generation"]?.int == params["execution_generation"]?.int && $0.queueRequestId == queueRequest }) {
            // The live request replaces a restored queue-only copy (never the other way round).
            // Reject the upgrade if security-relevant approval fields mutated from what the user was already shown.
            let old = entries[i]
            if old.kind == .approval {
                let oldDigest = Self.approvalDigest(of: old.params)
                let newDigest = Self.approvalDigest(of: params)
                if oldDigest != newDigest {
                    AppLog.note("chat", "server request approval \(AppLog.tag(id)) queue upgrade changed security fields; displayed authorization revoked")
                    entries.remove(at: i)
                    leavingTasks.removeValue(forKey: old.id)?.cancel()
                    changed(old.sessionId)
                    return
                }
            }
            entries[i] = Entry(id: id, incarnation: old.incarnation, kind: kind, sessionId: session, params: Self.preservingDeadline(params, from: old.params), srqOpen: true, queueRequestId: queueRequest,
                               deliveredSeq: seq, epoch: epoch, firstSeen: old.firstSeen, state: old.state, answering: old.answering,
                               approvalStale: old.state == .unconfirmed, inferredOwner: explicit == nil, approvalContext: context, lastConfirmed: now(), logicalId: old.logicalId)
        } else {
            var entry = Entry(id: id, kind: kind, sessionId: session, params: params, srqOpen: true, queueRequestId: queueRequest,
                              deliveredSeq: seq, epoch: epoch, firstSeen: now())
            if kind == .approval {
                entry.inferredOwner = explicit == nil
                entry.approvalContext = context
                entry.firstSeen = seenAt(clockKey(entry))
                stackSize[session, default: 0] += 1
                bumpApprovals(session)
            }
            if kind == .clarify && clarifyOwner == nil {
                undelivered.remove(session)
                clarifyWatch.removeValue(forKey: session)?.cancel()
                sent[session] = nil
            }
            // The bot asks for a login again: the new sheet replaces a late one.
            if kind == .vaultSaveLogin { entries.removeAll { $0.sessionId == session && $0.late } }
            entries.append(entry)
            _ = replayed
            onArrived?(entry, runtime(for: entry))
        }
        changed(session)
    }

    // [authority] Rule 1 for a session authority's shared question: one `clarify.request` event per question (live, or
    // a resume's `prompts` through the connection's interception), shown in the same dock as a `clarify` server request.
    private func promptAsked(_ event: GatewayEvent) {
        let p = event.payload
        let session = event.sessionId
        guard let promptId = p["prompt_id"]?.string, !promptId.isEmpty, let generation = p["execution_generation"]?.int,
              !session.isEmpty, !alreadyAnswered(promptId, deliveredOn: 0) else { return }
        if let i = entries.firstIndex(where: { $0.id == promptId }) {
            entries[i].unconfirmedSince = nil
            return
        }
        let prompt = SharedPrompt(promptId: promptId, generation: generation)
        let question: JSONValue = ["qid": .string(promptId), "question": p["question"] ?? .null,
                                   "choices": p["choices"] ?? .array([]), "multi_select": p["multi_select"] ?? .bool(false)]
        let params: JSONValue = ["session_id": .string(session), "questions": .array([question])]
        if links(for: session).contains(where: { $0.turnInterrupted }) || ClarifyText.normalize(params["questions"]).isEmpty {
            // The user already stopped this turn, or there is nothing to ask: the empty answer the authority records as
            // skipped (§2.3).
            AppLog.trace("chat", "clarify \(AppLog.tag(promptId)) for \(AppLog.tag(session)): \(links(for: session).contains(where: { $0.turnInterrupted }) ? "turn was stopped" : "no question"), skipped")
            Task { try? await self.sharedRespond(promptId, session: session, prompt: prompt, answer: "") }
            return
        }
        AppLog.trace("chat", "clarify \(AppLog.tag(promptId)) for \(AppLog.tag(session)): shown (shared prompt, generation \(generation))")
        let entry = Entry(id: promptId, kind: .clarify, sessionId: session, params: params, srqOpen: false, queueRequestId: nil,
                          deliveredSeq: seq, epoch: 0, firstSeen: now(), prompt: prompt)
        undelivered.remove(session)
        clarifyWatch.removeValue(forKey: session)?.cancel()
        sent[session] = nil
        entries.append(entry)
        onArrived?(entry, runtime(for: entry))
        changed(session)
    }

    /// [authority] `clarify.settled`: answered here or elsewhere, timed out, or its turn moved on. An answer of ours on
    /// its way finishes the card itself.
    private func promptSettled(_ event: GatewayEvent) {
        guard let id = event.payload["prompt_id"]?.string,
              let i = entries.firstIndex(where: { $0.id == id && $0.prompt != nil }), entries[i].state == .open else { return }
        let entry = entries.remove(at: i)
        drafts[id] = nil
        AppLog.trace("chat", "clarify \(AppLog.tag(id)) settled by the gateway")
        changed(entry.sessionId)
    }

    /// [authority] The turn finished, so none of its shared questions waits any more (a missed `clarify.settled`).
    private func dropSharedPrompts(_ session: String) {
        let gone = entries.filter { $0.sessionId == session && $0.prompt != nil && $0.state == .open }
        guard !gone.isEmpty else { return }
        entries.removeAll { e in gone.contains { $0.id == e.id } }
        gone.forEach { drafts[$0.id] = nil }
        changed(session)
    }

    // Rule 2: the authoritative set for one session.
    private func authoritative(_ event: GatewayEvent) {
        let p = event.payload
        let session = p["session_id"]?.string ?? event.sessionId
        guard !session.isEmpty else { return }
        let ids = Set((p["ids"]?.array ?? []).compactMap(\.string))
        let route = owner(session, event: event)
        let approvalIds = p["approval_ids"]?.array.map { Set($0.compactMap(\.string)) }
        if let route, let pending = p["pending_approval"], pending.object != nil {
            reconcileApprovals(route, [pending])
        }
        // [authority] A snapshot's `prompts` (resume only; `session.events.since` has none) names the shared questions.
        let promptIds = p["prompt_ids"]?.array.map { Set($0.compactMap(\.string)) }
        var changedAny = false
        var kept: [Entry] = []
        for var entry in entries {
            guard entry.sessionId == session, !entry.late else { kept.append(entry); continue }
            // Omission from an attached canonical snapshot revokes the old capability;
            // it is not evidence that the user or another device made a decision.
            if entry.kind == .approval {
                if let route, route.profile == entry.approvalProfile, !entry.srqOpen,
                   entry.approvalContext?.dialect == .authority, let approvalIds,
                   !approvalIds.contains(entry.queueRequestId ?? ""), entry.state == .open || entry.state == .unconfirmed {
                    // A complete, scoped resume replaces the projection. Some authorities
                    // omit the settlement fanout to other devices. Close without claiming
                    // a choice or tombstoning a later, independently reviewed prompt.
                    if client.approvalSocket?.subscriptions[route] != nil,
                       event.socketEpoch == client.approvalSocket?.epoch, event.route == route {
                        bumpApprovals(session, on: route)
                        changedAny = true
                        continue
                    }
                    entry.approvalStale = true
                    entry.incarnation = UUID().uuidString
                    changedAny = true
                }
                kept.append(entry)
                continue
            }
            if entry.prompt != nil {
                if let promptIds {
                    guard promptIds.contains(entry.id) else {
                        drafts[entry.id] = nil
                        changedAny = true
                        continue
                    }
                    entry.unconfirmedSince = nil
                }
                kept.append(entry)
                continue
            }
            if entry.srqOpen {
                if ids.contains(entry.id) {
                    entry.unconfirmedSince = nil
                } else if entry.deliveredSeq < seq {
                    // Answered or withdrawn elsewhere (no event reaches us when another app answers first, §2.5).
                    drafts[entry.id] = nil
                    rememberPruned(entry)
                    if entry.kind == .approval { bumpApprovals(session) }
                    changedAny = true
                    continue
                }
            }
            kept.append(entry)
        }
        entries = kept
        if changedAny { changed(session) }
    }

    private func addQueueOnly(_ route: Route, _ approval: JSONValue, context: ApprovalSocket.Context) {
        let session = route.session
        guard let request = approval["request_id"]?.string, !request.isEmpty,
              !isSettled(session, request, generation: approval["execution_generation"]?.int, profile: route.profile) else { return }
        let alias = "queue:\(request)"
        let id = entries.contains(where: { $0.id == alias }) ? "queue:\(UUID().uuidString)" : alias
        var params = approval
        if case .object(var o) = params { o["session_id"] = .string(session); params = .object(o) }
        var entry = Entry(id: id, kind: .approval, sessionId: session, params: params, srqOpen: false, queueRequestId: request,
                          deliveredSeq: seq, epoch: context.epoch, firstSeen: now(), approvalContext: context)
        entry.firstSeen = seenAt(request)
        entries.append(entry)
        stackSize[session, default: 0] += 1
        bumpApprovals(session, on: route)
        onArrived?(entry, runtime(for: entry))
    }

    // Rule 7: a new socket. Older entries stay on screen until a resume/activate/replay confirms or prunes them; those
    // none names within 15 s go (they come back on that chat's next resume).
    private func socketReady() {
        client.approvalSocket?.bindings.mutate { $0.formUnion(approvalOwners.keys) }
        for entry in entries where entry.kind == .approval && !entry.srqOpen && entry.state == .open {
            refreshApproval(Route(session: entry.sessionId, profile: entry.approvalProfile))
        }
        readyGeneration += 1
        let generation = readyGeneration
        for i in entries.indices where entries[i].unconfirmedSince == nil && !entries[i].late { entries[i].unconfirmedSince = generation }
        for i in entries.indices where entries[i].kind == .approval {
            entries[i].incarnation = UUID().uuidString
            entries[i].approvalStale = true
            // Interrupted writes are reviewable, never an immortal spinner.
            if entries[i].state == .answering {
                entries[i].state = .unconfirmed
                entries[i].answering = nil
            }
        }
        for session in Set(entries.filter { $0.kind == .approval }.map(\.sessionId)) { changed(session) }
        staleTask?.cancel()
        let wait = timing.staleDrop
        staleTask = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            self?.dropUnconfirmed(generation)
        }
        // Approvals of the chat on screen are replayed from the queue (rule 3) by that chat, once its reconnect's
        // `session.activate` / `session.resume` confirms the runtime: asking here, before it, asked for runtimes the
        // gateway had already reaped (168 rejected `approval.pending` in its errors.log, 2026-10-23/24).
    }

    private func dropUnconfirmed(_ generation: Int) {
        let stale = entries.filter { $0.kind != .approval && ($0.unconfirmedSince ?? .max) <= generation }
        guard !stale.isEmpty else { return }
        entries.removeAll { $0.kind != .approval && ($0.unconfirmedSince ?? .max) <= generation }
        stale.forEach { drafts[$0.id] = nil; rememberPruned($0) }
        for session in Set(stale.map(\.sessionId)) {
            bumpApprovals(session)
            changed(session)
        }
    }

    // Rule 4. A login the bot stopped waiting for (timeout, gateway shutdown) stays as a late login (`Entry.late`): a
    // pruned one comes back as one, and one whose answer had already gone out (Hermes dropped it) is saved that way.
    private func withdrawn(_ event: GatewayEvent) {
        guard let id = event.payload["id"]?.string else { return }
        let session = event.payload["session_id"]?.string ?? event.sessionId
        if let current = entries.first(where: { $0.id == id && $0.kind == .approval }) {
            guard session.isEmpty || current.sessionId == session,
                  event.payload["execution_generation"]?.int.map({ $0 == current.params["execution_generation"]?.int }) ?? true else { return }
        }
        if !session.isEmpty {
            let generation = event.payload["execution_generation"]?.int ?? entries.first(where: { $0.id == id && $0.sessionId == session })?.params["execution_generation"]?.int
            rememberSettlementIdentity(ApprovalIdentity(session: session, id: id, generation: generation, kind: "transport", profile: entries.first(where: { $0.id == id })?.approvalProfile))
        }
        let reason = event.payload["reason"]?.string ?? "-"
        let botStopped = Self.botStoppedWaiting.contains(reason)
        if let sentLogin = sentLogins.removeValue(forKey: id), botStopped {
            AppLog.note("chat", "vault.save_login \(AppLog.tag(id)) answered after the bot stopped waiting (\(reason)): saving it late")
            saveSentLoginLate(sentLogin.entry, value: sentLogin.value)
            return
        }
        guard let i = entries.firstIndex(where: { $0.id == id }) else {
            let cutoff = now().addingTimeInterval(-timing.prunedLoginTTL)
            guard botStopped, let k = prunedLogins.firstIndex(where: { $0.entry.id == id && $0.at >= cutoff }) else { return }
            var entry = prunedLogins.remove(at: k).entry
            makeLate(&entry)
            entry.deliveredSeq = seq
            entries.append(entry)
            AppLog.trace("chat", "server request vault.save_login \(AppLog.tag(id)) withdrawn by the gateway (\(reason)) after a prune: back as a late login")
            changed(entry.sessionId)
            return
        }
        if entries[i].kind == .vaultSaveLogin, botStopped {
            makeLate(&entries[i])
            AppLog.trace("chat", "server request vault.save_login \(AppLog.tag(id)) withdrawn by the gateway (\(reason)): kept as a late login")
            changed(entries[i].sessionId)
            return
        }
        let entry = entries.remove(at: i)
        AppLog.trace("chat", "server request \(entry.kind.rawValue) \(AppLog.tag(id)) withdrawn by the gateway (\(reason))")
        drafts[id] = nil
        if entry.kind == .approval {
            rememberSettlement(entry)
            bumpApprovals(entry.sessionId)
            if event.payload["reason"]?.string == "timeout" {
                // The expired transcript receipt is the record; never call this Answered Elsewhere.
                noteTimeout(entry)
                for link in links(for: entry.sessionId) { link.approvalTimedOut() }
            }
        }
        changed(entry.sessionId)
    }

    /// An exact canonical settlement is scoped to this client's gateway and its session.
    /// Tombstones survive reconnects so late pending snapshots cannot resurrect a closed request.
    // A broadcast can overtake our RPC receipt. Revoke a not-yet-written frame now,
    // but let an in-flight reply establish whose answer it was before folding the card.
    private func settledWhileWriting(_ target: ApprovalTarget) -> Bool {
        isSettled(target.runtime, target.requestId, generation: target.generation, profile: target.socket.profile)
    }

    private func retireSettled(_ gone: [Entry]) {
        for entry in gone {
            if entry.state == .answering, let (_, decision) = writing[entry.logicalId] {
                decision.valid.set(false)
            } else if entry.state != .leaving {
                entries.removeAll { $0.logicalId == entry.logicalId }
            }
        }
    }

    private func approvalSettled(_ event: GatewayEvent) {
        let session = event.payload["session_id"]?.string ?? event.sessionId
        let ids = Set([event.payload["prompt_id"]?.string, event.payload["request_id"]?.string,
                       event.payload["id"]?.string].compactMap { $0 }.filter { !$0.isEmpty })
        guard !session.isEmpty, !ids.isEmpty, let route = owner(session, event: event) else { return }
        let generation = event.payload["execution_generation"]?.int ?? event.generation
        for key in ["prompt_id", "request_id", "id"] {
            if let id = event.payload[key]?.string, !id.isEmpty {
                rememberSettlementIdentity(ApprovalIdentity(session: session, id: id,
                    generation: generation, kind: key == "id" ? "transport" : "approval", profile: route.profile))
            }
        }
        let gone = entries.filter {
            $0.kind == .approval && $0.sessionId == session
                && $0.approvalProfile == route.profile && $0.params["execution_generation"]?.int == generation
                && (event.payload["id"]?.string == $0.id || $0.queueRequestId.map(ids.contains) == true)
        }
        for entry in gone {
            rememberSettlement(entry)
            if ["timeout", "expired"].contains(event.payload["reason"]?.string ?? "") {
                noteTimeout(entry)
            }
        }
        retireSettled(gone)
        bumpApprovals(session, on: route)
        changed(session)
    }

    // Rule 5.
    private func approvalsCancelled(_ event: GatewayEvent) {
        let requests = Set((event.payload["request_ids"]?.array ?? []).compactMap(\.string))
        guard !requests.isEmpty else { return }
        let session = event.payload["session_id"]?.string ?? event.sessionId
        guard !session.isEmpty, let route = owner(session, event: event) else { return }
        let generation = event.payload["execution_generation"]?.int ?? event.generation
        let gone = entries.filter { $0.kind == .approval && $0.sessionId == session && $0.approvalProfile == route.profile
            && $0.params["execution_generation"]?.int == generation && $0.queueRequestId.map(requests.contains) == true }
        for entry in gone { rememberSettlement(entry) }
        if !session.isEmpty {
            for id in requests { rememberSettlementIdentity(ApprovalIdentity(session: session, id: id, generation: generation, profile: route.profile)) }
            bumpApprovals(session)
        }
        guard !gone.isEmpty else { return }
        AppLog.trace("chat", "approvals cancelled by the gateway: \(gone.count)")
        retireSettled(gone)
        for session in Set(gone.map(\.sessionId)) {
            bumpApprovals(session)
            changed(session)
        }
    }

    // Rule 6: the turn ended. A queue-only approval goes now (and the queue is read again). A request with an open srq
    // stays until a probe's authoritative `open_requests` (rule 2) confirms or prunes it, the clarify as before
    // (#83319) and now approvals and value prompts too: a reconnect replays the missed ring *after* the re-delivered
    // requests (`replayOne`: the interception runs in `settle`), so an older turn's `message.complete` would drop a
    // newer turn's open request; and Hermes sends `error` frames that end nothing (another client's refused submit, a
    // model switch). A finished turn has no open srq unless its `request.cancel` was missed: one round trip.
    private func turnEnded(_ session: String) {
        liveTurns.remove(session)
        // A terminal turn frame is not an approval settlement. Request the complete
        // current prompt list, never infer closure from a sparse pending list.
        for route in routes(session) where entries.contains(where: {
            $0.sessionId == session && $0.approvalProfile == route.profile && $0.kind == .approval && !$0.srqOpen
        }) { refreshApproval(route) }
        if entries.contains(where: { $0.sessionId == session && $0.kind == .approval && !$0.srqOpen }) {
            replayApprovals(session)
        }
        if entries.contains(where: { $0.sessionId == session && $0.srqOpen }) { probeSoon(session) }
    }

    /// The tool, the reply or the turn moved on after a request was delivered: maybe it was answered elsewhere (§3.5).
    private func agentMovedOn(_ session: String) {
        guard entries.contains(where: { $0.sessionId == session && $0.srqOpen && $0.deliveredSeq < seq }) else { return }
        probeSoon(session)
        if entries.contains(where: { $0.sessionId == session && $0.kind == .approval }) { replayApprovals(session) }
    }

    private func clarifySettled(_ session: String) {
        clarifyWatch.removeValue(forKey: session)?.cancel()
        var any = false
        if sent.removeValue(forKey: session) != nil { any = true }
        if undelivered.remove(session) != nil { any = true }
        if any { changed(session) }
    }

    // MARK: Probe (§2.4, §3.5)

    /// `session.events.since` with the highest `last_seen`: no events, the authoritative `open_requests` (pruned by rule
    /// 2 through the connection's interception). Debounced, one in flight per session.
    func probeSoon(_ session: String) {
        guard !session.isEmpty, probeTasks[session] == nil else { return }
        let wait = timing.probeDebounce
        probeTasks[session] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, !Task.isCancelled else { return }
            self.probeTasks[session] = nil
            await self.probe(session)
        }
    }

    func probe(_ session: String) async {
        guard !probing.contains(session) else { return }
        probing.insert(session)
        defer { probing.remove(session) }
        var params: [String: JSONValue] = ["session_id": .string(session), "last_seen": 2_147_483_647]
        let owners = routes(session)
        guard owners.count <= 1 else { return }
        if let profile = owners.first?.profile { params["profile"] = .string(profile) }
        _ = try? await client.call("session.events.since", .object(params), timeout: .seconds(10))
    }

    /// A clarify tool started: if no question reaches us within 4 s, probe; still none → "didn't reach the app".
    private func watchClarify(_ session: String, toolId: String?) {
        guard !entries.contains(where: { $0.sessionId == session && $0.kind == .clarify && $0.clarifyOwner == nil }) else { return }
        clarifyWatch[session]?.cancel()
        let wait = timing.undeliveredAfter
        clarifyWatch[session] = Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, !Task.isCancelled else { return }
            guard !self.entries.contains(where: { $0.sessionId == session && $0.kind == .clarify && $0.clarifyOwner == nil }) else { return }
            await self.probe(session)
            guard !Task.isCancelled, self.clarifyWatch[session] != nil,
                  !self.entries.contains(where: { $0.sessionId == session && $0.kind == .clarify && $0.clarifyOwner == nil }) else { return }
            self.clarifyWatch[session] = nil
            self.undelivered.insert(session)
            self.changed(session)
        }
    }

    // MARK: approval.pending (rule 3)

    /// Polls `approval.pending` while a tool call stays open so queue-only dangerous-command approvals appear live
    /// without leaving and re-entering the chat (#530).
    private func watchApproval(_ session: String) {
        guard !session.isEmpty else { return }
        approvalWatch[session]?.cancel()
        let firstWait = timing.approvalPollDelay
        let interval = timing.approvalPollInterval
        approvalWatch[session] = Task { [weak self] in
            try? await Task.sleep(for: firstWait)
            for _ in 0..<8 {
                guard let self, !Task.isCancelled, !self.shutDown else { return }
                self.replayApprovals(session)
                try? await Task.sleep(for: interval)
            }
            self?.approvalWatch[session] = nil
        }
    }

    func replayApprovals(_ session: String) {
        let known = routes(session)
        if known.isEmpty { replayApprovals(Route(session: session, profile: nil)) }
        else { for route in known { replayApprovals(route) } }
    }

    private func replayApprovals(_ route: Route) {
        let session = route.session
        guard !session.isEmpty, let socket = client.approvalSocket else { return }
        let context = socket.context(session, profile: route.profile)
        let revision = approvalsRevision[route, default: 0]
        var params: [String: JSONValue] = ["session_id": .string(session)]
        params["profile"] = route.profile.map(JSONValue.string)
        Task { [weak self, client] in
            guard let result = try? await client.call("approval.pending", .object(params), timeout: .seconds(30)),
                  let self, !self.shutDown, self.approvalsRevision[route, default: 0] == revision,
                  context == client.approvalSocket?.context(session, profile: route.profile) else { return }
            self.reconcileApprovals(route, result["approvals"]?.array ?? [])
        }
    }

    private func reconcileApprovals(_ route: Route, _ listed: [JSONValue], canonical: Bool = false) {
        let session = route.session
        guard let context = client.approvalSocket?.context(session, profile: route.profile) else { return }
        let sparse = context.dialect == .authority && !canonical
        if !canonical, listed.isEmpty, entries.contains(where: {
            $0.sessionId == session && $0.approvalProfile == route.profile && $0.kind == .approval && $0.srqOpen
        }) { probeSoon(session) }
        var any = false
        for row in listed {
            guard let request = row["request_id"]?.string, !request.isEmpty else { continue }
            let matches = entries.indices.filter {
                entries[$0].sessionId == session && entries[$0].approvalProfile == route.profile
                    && entries[$0].queueRequestId == request && entries[$0].kind == .approval
            }
            guard matches.count <= 1 else { continue }
            guard let i = matches.first else {
                if sparse { refreshApproval(route); continue }
                addQueueOnly(route, row, context: context)
                any = true
                continue
            }
            let old = entries[i]
            if sparse {
                // The ancillary view is deliberately lossy (even edit choices can
                // differ). Only a deadline can enrich a live, same-socket prompt.
                guard old.approvalContext == context, !old.approvalStale else { continue }
                if Self.deadline(row) != nil, var fields = old.params.object {
                    fields["expires_at"] = row["expires_at"]
                    entries[i].params = .object(fields)
                    any = true
                }
                entries[i].lastConfirmed = now()
                continue
            }
            let merged = canonical ? Self.preservingDeadline(row, from: old.params) : Self.mergingProjection(row, into: old.params)
            if Self.approvalDigest(of: merged) != Self.approvalDigest(of: old.params)
                || merged["execution_generation"]?.int != old.params["execution_generation"]?.int {
                entries.remove(at: i)
                leavingTasks.removeValue(forKey: old.id)?.cancel()
                if canonical || context.dialect == .openClaw { addQueueOnly(route, row, context: context) }
                any = true
                continue
            }
            if !old.srqOpen {
                if old.approvalContext != context || old.approvalStale { entries[i].incarnation = UUID().uuidString }
                entries[i].approvalContext = context
                entries[i].epoch = context.epoch
                entries[i].unconfirmedSince = nil
            }
            entries[i].approvalStale = entries[i].unconfirmedSince != nil || entries[i].state == .unconfirmed
            entries[i].lastConfirmed = now()
            entries[i].params = merged
            any = true
        }
        if any { bumpApprovals(session, on: route); changed(session) }
    }

    private func bumpApprovals(_ session: String, on owner: Route? = nil) {
        let known = routes(session)
        let affected = owner.map { Set([$0]) } ?? (known.isEmpty ? [Route(session: session, profile: nil)] : known)
        for route in affected { approvalsRevision[route, default: 0] += 1 }
        if !entries.contains(where: { $0.sessionId == session && $0.kind == .approval }) { stackSize[session] = 0 }
    }

    // MARK: Answers (§3.4)

    private func noteAnswered(_ id: String, epoch: Int? = nil) {
        pruneRecentlyAnswered()
        recentlyAnswered.removeAll { $0.id == id }
        recentlyAnswered.append(Answered(id: id, at: now(), epoch: epoch))
        if recentlyAnswered.count > 128 { recentlyAnswered.removeFirst(recentlyAnswered.count - 128) }
    }

    /// The answer frame went out on socket `epoch`.
    private func answeredOn(_ id: String, epoch: Int) {
        guard let i = recentlyAnswered.firstIndex(where: { $0.id == id }) else { return }
        recentlyAnswered[i].epoch = epoch
    }

    private func forgetAnswered(_ id: String) { recentlyAnswered.removeAll { $0.id == id } }

    /// A re-delivery of an id this phone answered. On the socket the answer went out on (or while it is in flight) it
    /// is a stale list built before Hermes read our frame — Hermes handles a socket's frames in order — so it is
    /// ignored. On a later socket Hermes never saw the answer (the frame left the phone, then the socket died: a
    /// lock, a Wi-Fi to cellular switch): the id is forgotten and the request counts as new (shown, or the automatic
    /// answer sent again).
    private func alreadyAnswered(_ id: String, deliveredOn epoch: Int) -> Bool {
        pruneRecentlyAnswered()
        guard let answered = recentlyAnswered.first(where: { $0.id == id }) else { return false }
        if let sentOn = answered.epoch, epoch > sentOn {
            forgetAnswered(id)
            return false
        }
        return true
    }

    private func pruneRecentlyAnswered() {
        let cutoff = now().addingTimeInterval(-timing.recentlyAnsweredTTL)
        recentlyAnswered.removeAll { $0.at < cutoff }
    }

    /// An automatic answer (a refusal, an empty clarify, a decline), fire and forget. A failed send forgets the id so
    /// its re-delivery is answered again.
    private func sendResult(_ id: String, _ result: JSONValue) {
        guard let answerer else { return }
        noteAnswered(id)
        Task { [weak self] in
            do {
                let epoch = try await answerer.respond(serverRequest: id, result: result)
                self?.answeredOn(id, epoch: epoch)
            } catch {
                self?.forgetAnswered(id)
            }
        }
    }

    private func sendError(_ id: String, code: Int, message: String) {
        guard let answerer else { return }
        noteAnswered(id)
        Task { [weak self] in
            do {
                let epoch = try await answerer.fail(serverRequest: id, code: code, message: message)
                self?.answeredOn(id, epoch: epoch)
            } catch {
                self?.forgetAnswered(id)
            }
        }
    }

    /// Hands one answer to the socket, exactly once: the id is marked answered first (a re-delivery or a second tap
    /// can't send again) and taken back if the send failed.
    private func respondOnce(_ id: String, _ result: JSONValue, offline: String, failed: String) async throws {
        guard let answerer else { throw PromptAnswerError(message: offline, offline: true) }
        let displayed = entries.first(where: { $0.id == id })
        noteAnswered(id, epoch: displayed?.epoch)
        do {
            let epoch: Int
            if let displayed, displayed.kind == .clarify {
                epoch = try await answerer.respond(serverRequest: id, result: result, expectedEpoch: displayed.epoch)
            } else {
                epoch = try await answerer.respond(serverRequest: id, result: result)
            }
            if entries.first(where: { $0.id == id })?.incarnation == displayed?.incarnation {
                answeredOn(id, epoch: epoch)
            }
        } catch {
            if entries.first(where: { $0.id == id })?.incarnation == displayed?.incarnation { forgetAnswered(id) }
            if let rpc = error as? RPCError, rpc.isNotConnected { throw PromptAnswerError(message: offline, offline: true, notSent: true) }
            throw PromptAnswerError(message: failed, offline: false)
        }
    }

    /// [authority] A shared question's answer: `clarify.respond` names the prompt and its turn; "" is the skip the
    /// authority records (HA:gateway/session_controls.py `respond_clarify`). Marked answered first, as `respondOnce`.
    private func sharedRespond(_ id: String, session: String, prompt: SharedPrompt, answer: String) async throws {
        var params: [String: JSONValue] = ["session_id": .string(session), "prompt_id": .string(prompt.promptId),
                                           "execution_generation": .number(Double(prompt.generation)), "answer": .string(answer)]
        if let profile = runtimes[session]?.profileParam { params["profile"] = .string(profile) }
        noteAnswered(id)
        do {
            let receipt = try await client.call("clarify.respond", .object(params), timeout: timing.lockTimeout)
            if receipt["status"] == "already_resolved" || receipt["status"] == "expired" {
                throw PromptAnswerError(message: "This question has already closed.", offline: false)
            }
        } catch {
            forgetAnswered(id)
            if let closed = error as? PromptAnswerError {
                entries.removeAll { $0.id == id && $0.prompt == prompt }
                changed(session)
                throw closed
            }
            if let rpc = error as? RPCError, rpc.isNotConnected { throw PromptAnswerError(message: Self.offline, offline: true) }
            throw PromptAnswerError(message: Self.clarifyFailed, offline: false)
        }
    }

    static let approvalOffline = "Hermes is offline right now. The command is still waiting for your answer (until the approval timeout). Reconnect, then send it again."
    static let approvalFailed = "Couldn’t send your answer."
    static let approvalChanged = "This approval changed before it was sent. Review it again."
    static let approvalUnavailable = "This gateway can’t confirm the exact approval. Reopen the chat to review it."
    static let offline = "Hermes is offline right now. Reconnect, then send it again."
    static let clarifyFailed = "Couldn’t send your answers."

    /// [v0.23.4] Tells the gateway the approval card is visible on screen (`approval.received`) so it confirms the request is still pending.
    func markApprovalDisplayed(_ id: String) {
        guard !shutDown, let entry = entries.first(where: { $0.id == id && $0.kind == .approval && $0.state == .open }) else { return }
        guard let requestId = entry.queueRequestId, !requestId.isEmpty, !entry.sessionId.isEmpty else { return }
        let key = "\(entry.approvalProfile ?? ""):\(entry.sessionId):\(requestId):\(entry.epoch)"
        guard approvalReceivedSent.insert(key).inserted else { return }
        if approvalReceivedSent.count > 256 { approvalReceivedSent.removeAll(); approvalReceivedSent.insert(key) }
        var params: [String: JSONValue] = [
            "session_id": .string(entry.sessionId),
            "request_id": .string(requestId),
        ]
        if let profile = entry.approvalProfile { params["profile"] = .string(profile) }
        let client = self.client
        Task { _ = try? await client.call("approval.received", .object(params), timeout: .seconds(10)) }
    }

    nonisolated enum AnswerOutcome: Equatable, Sendable { case accepted, gone, expired, unconfirmed, failed }

    @discardableResult
    func answerApproval(_ id: String, _ choice: ApprovalChoice, reason: String? = nil, expectedDigest: String? = nil, source: ApprovalAnswerSource = .button) async throws -> AnswerOutcome {
        guard !shutDown else { throw PromptAnswerError(message: Self.approvalOffline, offline: true) }
        let wasExpired = entries.first(where: { $0.id == id }).flatMap(approvalDeadline).map { $0 <= now() } == true
        expireApprovals()
        let matches = entries.indices.filter { entries[$0].id == id && entries[$0].kind == .approval }
        guard matches.count == 1, let i = matches.first, entries[i].state == .open else { return wasExpired ? .expired : .gone }
        if let expectedDigest, !expectedDigest.isEmpty {
            let currentDigest = Self.approvalDigest(of: entries[i].params)
            guard currentDigest == expectedDigest else {
                AppLog.note("chat", "approval \(AppLog.tag(id)) answer refused: prompt digest mismatch")
                throw PromptAnswerError(message: Self.approvalChanged, offline: false)
            }
        }
        guard Self.offeredApprovalChoices(entries[i].params).contains(choice.rawValue),
              entries[i].unconfirmedSince == nil else { return .gone }
        (client as? ClientActivityReporting)?.noteActivityInput()
        let entry = entries[i]
        // Deterministic non-sends must not spend the one-use claim. Once we await a write,
        // however, its completion is ambiguous and the claim is retained.
        guard connection == .ready, client.connectionState == .ready else {
            throw PromptAnswerError(message: Self.approvalOffline, offline: true, notSent: true)
        }
        guard let sourceTarget = approvalTarget(id) else {
            if approvalIsSpent(entry) || entry.approvalStale { return .gone }
            throw PromptAnswerError(message: Self.approvalUnavailable, offline: false, notSent: true)
        }
        let isSandbox = Self.approvalKind(of: entry.params) != .command
        let trimmedReason = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        let denyReason: String? = (choice == .deny && isSandbox && trimmedReason?.isEmpty == false)
            ? trimmedReason.map { String($0.prefix(500)) } : nil
        let decision = try makeDecision(sourceTarget, entry, choice, denyReason)
        guard decision.permits(client.approvalSocket) else {
            throw PromptAnswerError(message: Self.approvalUnavailable, offline: false, notSent: true)
        }
        guard Self.claimApproval(client: client, runtime: entry.sessionId, request: sourceTarget.requestId,
                                generation: sourceTarget.generation, profile: entry.approvalProfile) else { return .gone }
        writing[entry.logicalId] = (sourceTarget, decision)
        defer { writing[entry.logicalId] = nil }
        do {
            let source = source.rawValue
            let surface = ["favorites", "group", "alert"].contains(source) ? source : "chat"
            let interaction = ["favorites", "group"].contains(source) ? "button" : source
            AppLog.note("chat", "approval answer surface=\(surface) interaction=\(interaction) immutable=\(AppLog.tag(sourceTarget.requestId)) incarnation=\(AppLog.tag(sourceTarget.incarnation)) choice=\(choice.rawValue)")
        }
        entries[i].state = .answering
        entries[i].answering = choice
        changed(entry.sessionId)
        let outcome: AnswerOutcome
        do {
            let receipt = try await client.writeApproval(decision, timeout: timing.approvalRespondTimeout)
            let result = decision.outcome(receipt)
            outcome = result == .unconfirmed && settledWhileWriting(sourceTarget) ? .gone : result
        } catch {
            if settledWhileWriting(sourceTarget) {
                entries.removeAll { $0.logicalId == entry.logicalId }
                changed(entry.sessionId)
                return .gone
            }
            let rpc = error as? RPCError
            let notSent = rpc?.isNotConnected == true
            if notSent {
                Self.releaseUnsentApproval(client: client, runtime: entry.sessionId, request: sourceTarget.requestId,
                                           generation: sourceTarget.generation, profile: entry.approvalProfile)
            } else if let rpc, rpc.code == 404 || rpc.message.lowercased().contains("not found") {
                rememberSettlement(entry)
                if let current = entries.first(where: { $0.logicalId == entry.logicalId && $0.incarnation == entry.incarnation }) {
                    if let j = entries.firstIndex(where: { $0.logicalId == current.logicalId }) { entries[j].answering = nil }
                    leave(current.id, session: entry.sessionId)
                }
                return .gone
            }
            AppLog.note("chat", "approval \(AppLog.tag(id)) \(choice.rawValue) \(notSent ? "not sent; card open" : "not confirmed; card unconfirmed")")
            if let j = entries.firstIndex(where: { $0.logicalId == entry.logicalId && $0.incarnation == entry.incarnation }) {
                entries[j].state = notSent ? .open : .unconfirmed
                entries[j].approvalStale = !notSent
                entries[j].answering = nil
                changed(entry.sessionId)
            }
            let offline = client.connectionState != .ready || (notSent && decision.socket == client.approvalSocket?.context(entry.sessionId, profile: entry.approvalProfile))
            throw PromptAnswerError(message: offline ? Self.approvalOffline : (notSent ? Self.approvalUnavailable : Self.approvalFailed),
                                    offline: offline, notSent: notSent)
        }
        AppLog.trace("chat", "approval \(AppLog.tag(id)) answered \(choice.rawValue) via \(entry.srqOpen ? "server request" : "approval.respond")")
        // A socket write is provisional; only an acknowledgement or exact settle event is definitive.
        if outcome == .accepted || outcome == .gone || outcome == .expired {
            rememberSettlement(entry)
        }
        if let current = entries.first(where: { $0.logicalId == entry.logicalId && $0.incarnation == entry.incarnation }) {
            if outcome != .accepted, let j = entries.firstIndex(where: { $0.logicalId == entry.logicalId && $0.incarnation == entry.incarnation }) { entries[j].answering = nil }
            if outcome == .unconfirmed || outcome == .failed {
                if let j = entries.firstIndex(where: { $0.logicalId == entry.logicalId && $0.incarnation == entry.incarnation }) {
                    entries[j].state = .unconfirmed
                    entries[j].approvalStale = true
                    changed(entry.sessionId)
                }
            } else {
                leave(current.id, session: entry.sessionId)
            }
        }
        replayApprovals(entry.sessionId)
        return outcome
    }

    /// What Approve / Deny on a local alert came to: sent, or the request is gone (answered elsewhere, expired, or it
    /// never reached the phone).
    enum AlertAnswer: Equatable { case sent, gone }

    /// Alert actions authorize only the immutable request that was displayed. No polling, transport-id fallback,
    /// session-derived id, focused-owner fallback, or next-item selection is permitted. Legacy unscoped alerts close.
    func answerApprovalFromAlert(requestId: String, choice: ApprovalChoice, expectedDigest: String,
                                 expiresAt: Date?, owner: String, runtime: String, generation: Int?) async throws -> AnswerOutcome {
        guard !shutDown, !requestId.isEmpty, !expectedDigest.isEmpty, owner == client.account.id,
              !runtime.isEmpty, expiresAt.map({ $0 > now() }) ?? true else { return .gone }
        expireApprovals()
        let matches = entries.filter {
            $0.kind == .approval && $0.state == .open && $0.immutableRequestId == requestId
                && $0.sessionId == runtime && $0.params["execution_generation"]?.int == generation
        }
        guard matches.count == 1, let entry = matches.first,
              Self.approvalDigest(of: entry.params) == expectedDigest,
              approvalDeadline(entry).map({ $0 > now() }) ?? true else { return .gone }
        return try await answerApproval(entry.id, choice, expectedDigest: expectedDigest, source: .alert)
    }

    /// Compatibility for previously posted unscoped alerts. They must be reopened and reviewed, never answered.
    func answerApprovalFromAlert(_ id: String, _ choice: ApprovalChoice, within: Duration = .seconds(6), expectedDigest: String? = nil) async throws -> AlertAnswer {
        return .gone
    }

    private func makeDecision(_ target: ApprovalTarget, _ entry: Entry, _ choice: ApprovalChoice,
                              _ reason: String?) throws -> ApprovalDecision {
        let unavailable = PromptAnswerError(message: Self.approvalUnavailable, offline: false, notSent: true)
        let path: ApprovalDecision.Path
        if entry.srqOpen {
            guard answerer != nil, entry.epoch == target.socket.epoch,
                  target.socket.dialect != .authority || target.generation != nil else { throw unavailable }
            path = .raw(id: entry.id, reason: reason)
        } else {
            switch target.socket.dialect {
            case .authority:
                guard let generation = target.generation, entry.params["prompt_id"]?.string == target.requestId else { throw unavailable }
                path = .authority(generation: generation)
            case .exactSidecar: path = .exactSidecar(reason: reason)
            case .rawOnly: throw unavailable
            case .openClaw: throw unavailable
            }
        }
        return ApprovalDecision(account: target.account, socket: target.socket, session: target.runtime,
                                request: target.requestId, choice: choice, path: path,
                                rawGeneration: target.generation, deadline: target.expiresAt, digest: target.digest)
    }

    func dismissExpiredApproval(_ id: String) {
        guard entries.contains(where: { $0.id == id && $0.kind == .approval }) else { return }
        expireApprovals()
    }

    /// The card fades out, then goes (§4.2).
    private func leave(_ id: String, session: String) {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[i].state = .leaving
        let logicalId = entries[i].logicalId
        changed(session)
        let wait = timing.leaving
        leavingTasks[id] = Task { [weak self] in
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard let self, !Task.isCancelled else { return }
            self.leavingTasks[id] = nil
            guard let j = self.entries.firstIndex(where: { $0.logicalId == logicalId && $0.state == .leaving }) else { return }
            self.entries.remove(at: j)
            self.bumpApprovals(session)
            self.changed(session)
        }
    }

    /// Dock Send: one `clarify.lock` per question, in order, the nulls too — the last lock resolves the wait.
    func sendClarify(_ requestId: String, answers: [(qid: String, answer: String?)]) async throws {
        guard let i = entries.firstIndex(where: { $0.id == requestId }), entries[i].kind == .clarify, entries[i].state == .open else { return }
        let entry = entries[i]
        guard connection == .ready else { throw PromptAnswerError(message: Self.offline, offline: true) }
        entries[i].state = .answering
        changed(entry.sessionId)
        let profile = runtimes[entry.sessionId]?.profileParam
        do {
            if let prompt = entry.prompt {
                // One question per shared prompt; a blank answer is a skip.
                let answer = answers.first(where: { $0.qid == prompt.promptId })?.answer ?? nil
                try await sharedRespond(requestId, session: entry.sessionId, prompt: prompt, answer: answer ?? "")
            } else {
                for (qid, answer) in answers {
                    var params: [String: JSONValue] = ["request_id": .string(requestId), "question_id": .string(qid),
                                                       "answer": answer.map(JSONValue.string) ?? .null]
                    if let profile { params["profile"] = .string(profile) }
                    let result = try await client.call("clarify.lock", .object(params), timeout: timing.lockTimeout)
                    if result["status"]?.string == "expired" {
                        entries.removeAll { $0.incarnation == entry.incarnation }
                        drafts[requestId] = nil
                        changed(entry.sessionId)
                        throw PromptAnswerError(message: "This question expired.", offline: false)
                    }
                }
            }
        } catch {
            AppLog.note("chat", "clarify \(AppLog.tag(requestId)) answers not sent: \(LiveChatSession.logError(error))")
            if let j = entries.firstIndex(where: { $0.id == requestId }) {
                entries[j].state = .open
                changed(entry.sessionId)
            }
            if let answerError = error as? PromptAnswerError { throw answerError }
            if let rpc = error as? RPCError, rpc.isNotConnected { throw PromptAnswerError(message: Self.offline, offline: true) }
            throw PromptAnswerError(message: Self.clarifyFailed, offline: false)
        }
        let questions = ClarifyText.normalize(entry.params["questions"])
        AppLog.trace("chat", "clarify \(AppLog.tag(requestId)) answered (\(answers.count) questions, \(answers.filter { $0.answer == nil }.count) left blank)")
        finishClarify(entry, rows: ClarifyStaging.sentRows(questions, drafts[requestId]?.stages ?? [:]))
    }

    /// Dock Skip: a response without answers is the gateway's cancel-all.
    func skipClarify(_ requestId: String) async throws {
        guard let i = entries.firstIndex(where: { $0.id == requestId }), entries[i].kind == .clarify, entries[i].state == .open else { return }
        let entry = entries[i]
        entries[i].state = .answering
        changed(entry.sessionId)
        do {
            if let prompt = entry.prompt {
                try await sharedRespond(requestId, session: entry.sessionId, prompt: prompt, answer: "")
            } else {
                try await respondOnce(requestId, .object([:]), offline: Self.offline, failed: Self.clarifyFailed)
            }
            AppLog.trace("chat", "clarify \(AppLog.tag(requestId)) skipped")
        } catch {
            AppLog.note("chat", "clarify \(AppLog.tag(requestId)) skip not sent")
            if let j = entries.firstIndex(where: { $0.id == requestId }) {
                entries[j].state = .open
                changed(entry.sessionId)
            }
            throw error
        }
        let questions = ClarifyText.normalize(entry.params["questions"])
        finishClarify(entry, rows: ClarifyStaging.sentRows(questions, [:], skipped: true))
    }

    private func finishClarify(_ entry: Entry, rows: [SentClarifyRow]) {
        // Skip's frame already noted its socket; the locks' RPC results confirm Send.
        if !recentlyAnswered.contains(where: { $0.id == entry.id }) { noteAnswered(entry.id) }
        entries.removeAll { $0.id == entry.id }
        drafts[entry.id] = nil
        // [v0.23.6] Plugin command clarifies (`owner != nil`) must not clobber the active turn's clarify sent-note.
        if entry.clarifyOwner == nil {
            sent[entry.sessionId] = SentClarify(requestId: entry.id, rows: rows)
        }
        changed(entry.sessionId)
    }

    static func valueFailed(_ kind: PromptKind) -> String {
        switch kind {
        case .sudo: "Couldn’t send the sudo password."
        case .secret: "Couldn’t send the secret."
        case .vaultUnlock: "Couldn’t send the master password."
        case .vaultSaveLogin: "Couldn’t save the login."
        case .vaultCode: "Couldn’t send the code."
        default: approvalFailed
        }
    }

    /// Sheet primary or the red decline (""). A late login is saved to the bot's Passwords & Logins instead, and its
    /// chat tells the bot.
    func answerValue(_ requestId: String, _ value: String) async throws {
        guard let i = entries.firstIndex(where: { $0.id == requestId }), entries[i].kind.isValuePrompt, entries[i].state == .open else { return }
        let entry = entries[i]
        if entry.late {
            try await answerLateLogin(requestId, value)
            return
        }
        entries[i].state = .answering
        changed(entry.sessionId)
        do {
            try await respondOnce(requestId, ["value": .string(value)], offline: Self.offline, failed: Self.valueFailed(entry.kind))
            AppLog.trace("chat", "\(entry.kind.rawValue) \(AppLog.tag(requestId)) answered (\(value.isEmpty ? "declined" : "value sent"))")
        } catch {
            let isOffline = (error as? PromptAnswerError)?.offline == true
            // [v0.23.6] Non-empty sudo/secret/vault answers stay open with an offline error when send fails over a dropped socket;
            // Cancel/Decline (`value.isEmpty`) still dismisses locally while offline so the user isn't trapped behind a dead card.
            if value.isEmpty && isOffline {
                AppLog.note("chat", "\(entry.kind.rawValue) \(AppLog.tag(requestId)) declined offline: dismissed locally")
                entries.removeAll { $0.id == requestId }
                changed(entry.sessionId)
                return
            }
            AppLog.note("chat", "\(entry.kind.rawValue) \(AppLog.tag(requestId)) answer not sent (\(isOffline ? "offline" : "failed"))")
            if let j = entries.firstIndex(where: { $0.id == requestId }) {
                entries[j].state = .open
                changed(entry.sessionId)
            }
            throw error
        }
        if let j = entries.firstIndex(where: { $0.id == requestId }), entries[j].late {
            // The bot stopped waiting while the answer was on its way, so Hermes dropped it: saved the late way.
            entries[j].state = .open
            try await answerLateLogin(requestId, value)
            return
        }
        if entry.kind == .vaultSaveLogin, !value.isEmpty { holdSentLogin(entry, value) }
        entries.removeAll { $0.id == requestId }
        changed(entry.sessionId)
    }

    // MARK: Late logins (`Entry.late`)

    private func makeLate(_ entry: inout Entry) {
        entry.late = true
        entry.srqOpen = false
        entry.unconfirmedSince = nil
    }

    /// An open save-login a prune dropped: a replayed `request.cancel` may yet show the bot stopped waiting.
    private func rememberPruned(_ entry: Entry) {
        guard entry.kind == .vaultSaveLogin, entry.state == .open, !entry.late else { return }
        let cutoff = now().addingTimeInterval(-timing.prunedLoginTTL)
        prunedLogins.removeAll { $0.at < cutoff || $0.entry.id == entry.id }
        prunedLogins.append((entry, now()))
        if prunedLogins.count > 16 { prunedLogins.removeFirst(prunedLogins.count - 16) }
    }

    private func holdSentLogin(_ entry: Entry, _ value: String) {
        let at = now()
        sentLogins[entry.id] = (entry, value, at)
        let wait = timing.sentLoginHold
        Task { [weak self] in
            try? await Task.sleep(for: wait)
            guard let self, self.sentLogins[entry.id]?.at == at else { return }
            self.sentLogins[entry.id] = nil
        }
    }

    private func forgetSentLogins(_ session: String) {
        guard sentLogins.values.contains(where: { $0.entry.sessionId == session }) else { return }
        sentLogins = sentLogins.filter { $0.value.entry.sessionId != session }
    }

    /// The late sheet's Save ("" = Don't Save: nothing waits for it, so nothing goes on the wire).
    private func answerLateLogin(_ id: String, _ value: String) async throws {
        guard let i = entries.firstIndex(where: { $0.id == id }) else { return }
        let entry = entries[i]
        guard !value.isEmpty else {
            AppLog.trace("chat", "late login \(AppLog.tag(id)) not saved")
            entries.remove(at: i)
            changed(entry.sessionId)
            return
        }
        entries[i].state = .answering
        changed(entry.sessionId)
        do {
            let site = try await storeLogin(entry, value)
            entries.removeAll { $0.id == id }
            changed(entry.sessionId)
            tellBot(entry.sessionId, site: site)
        } catch {
            AppLog.note("chat", "late login \(AppLog.tag(id)) not saved: \(LiveChatSession.logError(error))")
            if let j = entries.firstIndex(where: { $0.id == id }) {
                entries[j].state = .open
                changed(entry.sessionId)
            }
            if let rpc = error as? RPCError, rpc.isNotConnected { throw PromptAnswerError(message: Self.offline, offline: true) }
            throw PromptAnswerError(message: Self.valueFailed(.vaultSaveLogin), offline: false)
        }
    }

    /// An answer Hermes dropped: saved the late way with what was already typed. A failure brings the sheet back as a
    /// late login, to be typed again.
    private func saveSentLoginLate(_ entry: Entry, value: String) {
        Task { [weak self] in
            guard let self else { return }
            do {
                let site = try await self.storeLogin(entry, value)
                self.tellBot(entry.sessionId, site: site)
            } catch {
                AppLog.note("chat", "late login \(AppLog.tag(entry.id)) not saved: \(LiveChatSession.logError(error)); sheet back")
                guard !self.shutDown, !self.entries.contains(where: { $0.id == entry.id }) else { return }
                var late = entry
                self.makeLate(&late)
                late.state = .open
                late.deliveredSeq = self.seq
                self.entries.append(late)
                self.changed(late.sessionId)
            }
        }
    }

    /// `vault.add` into the bot's own Passwords & Logins (a bot's vault is its profile's). Returns the site's name.
    private func storeLogin(_ entry: Entry, _ value: String) async throws -> String {
        guard let origin = entry.params["origin"]?.string, !origin.isEmpty, let secret = LateLogin.secret(value) else {
            throw PromptAnswerError(message: Self.valueFailed(.vaultSaveLogin), offline: false)
        }
        let site = LateLogin.site(entry.params)
        var params: [String: JSONValue] = ["kind": "login", "label": .string(site), "origin": .string(origin), "secret": .object(secret)]
        if let profile = runtimes[entry.sessionId]?.profileParam { params["profile"] = .string(profile) }
        _ = try await client.call("vault.add", .object(params), timeout: .seconds(30))
        AppLog.trace("chat", "late login \(AppLog.tag(entry.id)) saved to the bot's Passwords & Logins")
        return site
    }

    /// The chat of `session` sends the bot `LateLogin.message`: the bot reads its vault only while a turn runs.
    private func tellBot(_ session: String, site: String) {
        guard let link = links(for: session).first(where: { $0.onLoginSavedLate != nil }) else {
            AppLog.note("chat", "late login saved, but no chat of \(AppLog.tag(session)) is open to tell the bot")
            return
        }
        link.loginSavedLate(site)
    }

    // MARK: Approval timeout (§4.2 expiry)

    /// `approvals.timeout` of `profile` from `GET /api/config`, cached 5 min per profile; 300 when unset. A failed read
    /// keeps the cached value (or 300).
    func approvalTimeout(profile: String?, fresh: Bool) async -> TimeInterval {
        let key = profile ?? ""
        if !fresh, let cached = timeouts[key], now().timeIntervalSince(cached.at) < timing.timeoutCacheTTL { return cached.value }
        let query = profile.map { [URLQueryItem(name: "profile", value: $0)] } ?? []
        guard let data = try? await client.configData(query, maxAge: fresh ? 0 : SharedConfigReads.defaultMaxAge),   // [load-cache]
              let config = try? JSONValue.parseFast(data) else {
            return timeouts[key]?.value ?? ApprovalExpiry.defaultTimeout
        }
        let value = ApprovalExpiry.timeout(fromConfig: config)
        timeouts[key] = (value, now())
        return value
    }

    /// Rebuild account-scoped waiting/arrival projections when a pooled authority changes presentation owner.
    /// Existing cards and their decision capabilities stay on the same center.
    func promptsForOwner(_ profile: String) -> ChatPrompts {
        let routes = approvalOwners.filter { $0.value.profile == profile }.keys
        let profiles = Dictionary(routes.map { ($0.session, $0.profile ?? "") }, uniquingKeysWith: { first, _ in first })
        return prompts(for: Array(profiles.keys), profiles: profiles)
    }

    func republishProjection() {
        guard !shutDown else { return }
        toldNeeds.removeAll()
        for (route, metadata) in approvalOwners {
            let runtime = route.session
            if prompts(for: [runtime], profiles: [runtime: route.profile ?? ""]).needsInput == nil && waitingCards[runtime] == nil {
                onNeedsInput?(runtime, metadata.profile, metadata.storedId, nil, nil)
            }
            changed(runtime)
        }
        for entry in entries where entry.state == .open { onArrived?(entry, runtime(for: entry)) }
    }

    // MARK: Change fan-out

    /// [waiting-cards] A chat's newest reply holds a card that waits on you (`WaitingCards.detail`), or no longer does.
    func noteWaitingCard(session: String, detail: String?) {
        guard waitingCards[session] != detail else { return }
        waitingCards[session] = detail
        changed(session)
    }

    private var expiryTask: Task<Void, Never>?

    nonisolated private static func mergingProjection(_ incoming: JSONValue, into original: JSONValue) -> JSONValue {
        guard var fields = original.object, let updates = incoming.object else { return original }
        fields.merge(updates) { _, new in new }
        return preservingDeadline(.object(fields), from: original)
    }

    nonisolated private static func preservingDeadline(_ incoming: JSONValue, from original: JSONValue) -> JSONValue {
        guard case .object(var fields) = incoming else { return incoming }
        if deadline(incoming) == nil, deadline(original) != nil { fields["expires_at"] = original["expires_at"] }
        return .object(fields)
    }

    nonisolated static func deadline(_ params: JSONValue) -> Date? {
        if let seconds = params["expires_at"]?.double, seconds.isFinite, seconds > 0 { return Date(timeIntervalSince1970: seconds) }
        return params["expires_at"]?.string.flatMap { ISO8601DateFormatter().date(from: $0) }
    }

    private func approvalDeadline(_ entry: Entry) -> Date? { Self.deadline(entry.params) }

    /// Expire only against a deadline supplied by this gateway, never a local replay-age estimate.
    func expireApprovals() {
        let expired = entries.filter { $0.kind == .approval && $0.state != .leaving && approvalDeadline($0).map { $0 <= now() } == true }
        for entry in expired {
            rememberSettlement(entry)
            noteTimeout(entry)
        }
        entries.removeAll { e in expired.contains { $0.id == e.id } }
        for session in Set(expired.map(\.sessionId)) { bumpApprovals(session); changed(session) }
    }

    private func scheduleExpiry() {
        expiryTask?.cancel()
        guard !shutDown, let deadline = entries.filter({ $0.kind == .approval && $0.state != .leaving })
            .compactMap({ entry -> Date? in
                approvalDeadline(entry) ?? (entry.approvalStale || entry.state != .open ? nil : (entry.lastConfirmed ?? entry.firstSeen).addingTimeInterval(timing.approvalUnconfirmedAfter))
            }).min() else { return }
        let delay = max(0, deadline.timeIntervalSince(now()))
        expiryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.expireApprovals()
            var staleSessions: Set<String> = []
            for i in self.entries.indices where self.entries[i].kind == .approval && self.entries[i].state == .open
                && !self.entries[i].approvalStale && self.approvalDeadline(self.entries[i]) == nil
                && self.now().timeIntervalSince(self.entries[i].lastConfirmed ?? self.entries[i].firstSeen) >= self.timing.approvalUnconfirmedAfter {
                self.entries[i].approvalStale = true
                self.refreshApproval(Route(session: self.entries[i].sessionId, profile: self.entries[i].approvalProfile))
                staleSessions.insert(self.entries[i].sessionId)
            }
            for session in staleSessions {
                // Probe exact open request IDs, but omission alone never closes or tombstones this card.
                self.probeSoon(session)
                self.replayApprovals(session)
                self.changed(session)
            }
        }
    }

    private func changed(_ session: String) {
        for (logicalId, (target, decision)) in writing where target.runtime == session {
            guard !shutDown, let current = entries.first(where: { $0.logicalId == logicalId }),
                  current.incarnation == target.incarnation, current.state == .answering,
                  current.approvalContext == target.socket, current.immutableRequestId == target.requestId,
                  current.params["execution_generation"]?.int == target.generation,
                  !current.inferredOwner || routes(session) == [Route(session: session, profile: current.approvalProfile)],
                  approvalDeadline(current) == target.expiresAt, Self.approvalDigest(of: current.params) == target.digest else {
                decision.valid.set(false)
                continue
            }
        }
        scheduleExpiry()
        for link in links(for: session) { link.promptsChanged() }
        for (route, runtime) in approvalOwners where route.session == session {
            let state = prompts(for: [session], profiles: [session: route.profile ?? ""])
            let waiting = waitingCards[session]
            let needs = state.needsInput ?? (waiting != nil ? .reply : nil)
            let told = toldNeeds[route]
            let detail = needs == nil ? nil : (state.needsInput != nil ? CodingSessionSubtitle.prompt(state) : nil) ?? waiting
            if told?.kind != needs || told?.detail != detail || (needs != nil && told?.storedId != runtime.storedId) {
                toldNeeds[route] = needs.map { ($0, runtime.storedId, detail) }
                onNeedsInput?(session, runtime.profile, runtime.storedId, needs, detail)
            }
        }
        let ids = Set(entries.lazy.map(\.id))
        guard ids != knownIds else { return }
        let gone = knownIds.subtracting(ids)
        knownIds = ids
        if !gone.isEmpty { onRemoved?(gone) }
    }

    #if DEBUG
    var debugRecentlyAnswered: [String] { recentlyAnswered.map(\.id) }
    var debugUndelivered: Set<String> { undelivered }
    #endif
}

/// A chat's tie to the centre: which runtime ids are its own (the current one, plus the retired one while a resume is
/// in flight), whether its turn was stopped, and its change callback. Owned by the chat (`LiveChatSession.promptLink`).
@MainActor final class PromptChatLink {
    weak var center: ServerRequestCenter?
    /// The chat's runtime ids, newest first.
    private(set) var sessionIds: [String] = []
    private var profiles: [String: String] = [:]
    var isObserving = false
    var turnInterrupted: Bool { interruptedProbe?() ?? false }
    var interruptedProbe: (() -> Bool)?
    var onChange: (() -> Void)?
    var onTimedOut: (() -> Void)?
    /// [waiting-cards] What the chat last told the centre (`LiveChatSession.refreshWaitingCard`): the words, and the
    /// transcript state they were read from (nothing is read again until it changes).
    var waitingCard: String?
    var waitingCardKey: String?
    /// A login the bot had stopped waiting for went to its Passwords & Logins: the chat tells the bot (the site's name).
    var onLoginSavedLate: ((String) -> Void)?
    /// The chat screen's own listener (`ChatPrompting.onPromptsChange`).
    var screenOnChange: (() -> Void)?
    /// Per-chat token registered with `GatewayConnection`'s `client.activity` aggregator.
    let activityToken = UUID()
    var onDetachActivity: ((UUID) -> Void)?

    init(center: ServerRequestCenter) {
        self.center = center
        center.register(self)
    }

    isolated deinit {
        onDetachActivity?(activityToken)
        center?.unregister(self)
    }

    func covers(_ session: String) -> Bool { sessionIds.contains(session) }

    func bind(runtime: String, profile: String, profileParam: String?, storedId: String?) {
        let previous = sessionIds.first
        guard previous != runtime || profiles[runtime] != (profileParam ?? "") else { return }
        profiles[runtime] = profileParam ?? ""
        // Keep approvals on their original runtime authority until an exact settlement arrives.
        let pendingRuntimes = sessionIds.filter { center?.prompts(for: [$0]).approvals.isEmpty == false }
        sessionIds = [runtime] + pendingRuntimes.filter { $0 != runtime }
        profiles = profiles.filter { sessionIds.contains($0.key) }
        center?.bound(runtime: runtime, previous: previous, profile: profile, profileParam: profileParam, storedId: storedId)
    }

    /// The chat got its stored id after its runtime was bound (a new chat): the centre learns it, so a request that
    /// waits in it names the chat's Sessions row too.
    func storedIdResolved(_ storedId: String, profile: String, profileParam: String?) {
        guard let runtime = sessionIds.first else { return }
        center?.bound(runtime: runtime, previous: runtime, profile: profile, profileParam: profileParam, storedId: storedId)
    }

    var prompts: ChatPrompts { center?.prompts(for: sessionIds, profiles: profiles) ?? ChatPrompts() }

    func promptsChanged() { onChange?() }
    func approvalTimedOut() { onTimedOut?() }
    func loginSavedLate(_ site: String) { onLoginSavedLate?(site) }
}

/// A login the bot stopped waiting for (`ServerRequestCenter.Entry.late`): what is stored, and what the bot is told.
nonisolated enum LateLogin {
    /// The site's name as the sheet shows it: `site`, else the origin's host.
    static func site(_ params: JSONValue) -> String {
        if let site = params["site"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty { return site }
        let origin = params["origin"]?.string ?? ""
        return URL(string: origin)?.host() ?? (origin.isEmpty ? "the site" : origin)
    }

    /// The sheet's `{"identifier","password"}` as a vault login, with the vault tool's own identifier types.
    static func secret(_ value: String) -> [String: JSONValue]? {
        guard let answer = try? JSONValue.parseFast(Data(value.utf8)),
              let identifier = answer["identifier"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !identifier.isEmpty,
              let password = answer["password"]?.string, !password.isEmpty else { return nil }
        let digits = identifier.hasPrefix("+") ? identifier.dropFirst() : Substring(identifier)
        let type = identifier.contains("@") ? "email" : (!digits.isEmpty && digits.allSatisfy(\.isNumber) ? "phone" : "username")
        return ["identifier_type": .string(type), "identifier": .string(identifier), "password": .string(password)]
    }

    /// What the chat sends: it starts a turn, and the bot finds the login under Passwords & Logins.
    static func message(site: String) -> String {
        "I saved my \(site) login in Passwords. Sign in with it and carry on."
    }
}
