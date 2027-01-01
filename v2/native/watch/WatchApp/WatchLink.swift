import Foundation
import WatchConnectivity
import WatchKit

/// The watch's end of WatchConnectivity: the iPhone's gateways (application context), the bots' faces (files) and the
/// relay that asks the iPhone to send a message. Only works on a watch paired with an iPhone that has HQ.
@MainActor final class WatchLink: NSObject {
    static let shared = WatchLink()

    /// A handoff arrived (already in the Keychain).
    var onHandoff: ((WatchHandoff) -> Void)?
    var onAsksAttention: (() -> Void)?
    private var asksInbox = WatchAsksHintInbox()

    func takeAsksHint(_ nonce: String?) {
        if asksInbox.take(nonce) {
            WatchTrace.event("asks.hint")
            #if DEBUG
            WatchPerfMonitor.mark("asks.hint")
            #endif
            onAsksAttention?()
        }
    }
    /// A bot's face arrived: the file it was stored in.
    var onFace: ((URL) -> Void)?
    let vault: WatchVault
    init(vault: WatchVault = WatchVault()) {
        self.vault = vault
        super.init()
    }
    /// Resource effects are injected by consumer tests; the production path prunes the real account-scoped stores.
    var pruneFiles: (WatchHandoff) -> Void = { handoff in
        if handoff.accounts.isEmpty { WatchFaces.removeAll() } else { WatchFaces.prune(keeping: Set(handoff.accounts.map(\.id))) }
        let signedIn = Set(handoff.accounts.filter(\.hasSession).map(\.id))
        Task { if signedIn.isEmpty { await WatchChatCache.shared.removeAll() } else { await WatchChatCache.shared.prune(keeping: signedIn) } }
    }
    private var started = false
    /// Disk equality does not prove that the running consumer has applied a handoff after launch.
    private var appliedHandoff: WatchHandoff?

    func start() {
        guard !started, WCSession.isSupported() else { return }
        started = true
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// The iPhone came into reach or went out of it.
    var onReachability: (() -> Void)?
    var phoneReachable: Bool {
        WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable
    }

    /// When the last handoff came and when the iPhone was last asked for one.
    private var refresh = WatchHandoffRefresh()

    /// The bots list is on screen or the app came to the front: if the last handoff is older than 30 s and the iPhone is
    /// reachable, ask for a fresh one (`WatchHandoffRequest`); at most once in 30 s. The answer is taken like a pushed one.
    func askForHandoff(now: Date = Date()) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, refresh.shouldAsk(now: now, reachable: session.isReachable) else { return }
        WatchLinkTransport.askForHandoff(session: session) { data in Task { @MainActor in WatchLink.shared.take(data) } }
    }

    /// Try Again on "Signed Out": asks whatever the 30 s rule says, and returns once the answer is taken (like a pushed
    /// one) or there is none. One already applied by this consumer is dropped by `take`; the caller can retry from the vault.
    func askForHandoffNow() async {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable,
              let data = try? await WatchLinkTransport.handoff(session: session) else { return }
        take(data)
    }

    func take(_ data: Data) {
        guard let handoff = WatchHandoff.decode(data) else { return }
        refresh.received(at: Date())   // also a handoff the watch already had: it is as fresh as the iPhone's state
        // The phone explicitly could not read its accounts. Keep the last known owner and every local store.
        if handoff.accountsUnread == true, handoff.accounts.isEmpty { return }
        WatchIconStore().take(handoff.icon)    // the complication's picture follows the iPhone's icon
        guard handoff != appliedHandoff else { return }
        if vault.save(handoff) { appliedHandoff = handoff }
        // Retire the consumer's old reader before pruning files it may otherwise save again on close.
        onHandoff?(handoff)
        pruneFiles(handoff)
        askForMissingFaces(handoff)
    }

    private var faceAsk = WatchFaceAsk()
    private var faceTask: Task<Void, Never>?

    /// Some time after a handoff (the iPhone's face files follow it), the faces the roster names and the disk lacks are
    /// asked for, again a minute later while some are still missing (at most five times per handoff).
    func askForMissingFaces(_ handoff: WatchHandoff, wait: Duration = .seconds(20), again: Duration = .seconds(60)) {
        faceTask?.cancel()
        faceTask = Task { [weak self] in
            for round in 0..<5 {
                try? await Task.sleep(for: round == 0 ? wait : again)
                guard !Task.isCancelled, let self else { return }
                let missing = WatchFaceRequest.missing(in: handoff, matches: { WatchFaces.matches(profile: $1, gateway: $0, faceKey: $2) })
                if missing.isEmpty { return }
                self.sendFaceRequest(missing)
            }
        }
    }

    func sendFaceRequest(_ missing: [WatchFaceRequest], now: Date = Date()) {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated, faceAsk.allows(now: now),
              let message = WatchFaceRequest.message(missing) else { return }
        if session.isReachable {
            WatchLinkTransport.sendFaceRequest(session: session, message: message) { WCSession.default.transferUserInfo($0) }
        } else {
            session.transferUserInfo(message)
        }
    }
}

extension WatchLink: WCSessionDelegate {
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in WatchLink.shared.onReachability?() }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in WatchLink.shared.onReachability?() }
        guard let data = session.receivedApplicationContext[WatchHandoff.contextKey] as? Data else { return }
        let nonce = WatchAsksHint.nonce(in: session.receivedApplicationContext)
        Task { @MainActor in
            WatchLink.shared.take(data)
            WatchLink.shared.takeAsksHint(nonce)
            // Same handoff as before (so not taken again), but the faces may still be missing.
            if let handoff = WatchHandoff.decode(data) { WatchLink.shared.askForMissingFaces(handoff) }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let data = applicationContext[WatchHandoff.contextKey] as? Data
        let nonce = WatchAsksHint.nonce(in: applicationContext)
        Task { @MainActor in
            if let data { WatchLink.shared.take(data) }
            WatchLink.shared.takeAsksHint(nonce)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                             replyHandler: @escaping ([String: Any]) -> Void) {
        let nonce = WatchAsksHint.nonce(in: message)
        replyHandler(["ok": true])
        Task { @MainActor in WatchLink.shared.takeAsksHint(nonce) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        let nonce = WatchAsksHint.nonce(in: userInfo)
        Task { @MainActor in WatchLink.shared.takeAsksHint(nonce) }
    }

    /// The file is removed when this returns, so it is copied here, off the main actor.
    nonisolated func session(_ session: WCSession, didReceive file: WCSessionFile) {
        // `face` for the iPhone's current gateway  , `gatewayFace` for the others', `gateway` says whose.
        guard let profile = (file.metadata?["face"] ?? file.metadata?["gatewayFace"]) as? String, !profile.isEmpty else { return }
        let gateway = file.metadata?["gateway"] as? String
        guard WatchFaces.store(file.fileURL, profile: profile, gateway: gateway, faceKey: file.metadata?["faceKey"] as? String) else { return }
        let stored = WatchFaces.url(profile: profile, gateway: gateway)
        Task { @MainActor in WatchLink.shared.onFace?(stored) }
    }
}

/// Answers a request once. WatchConnectivity calls `replyHandler` or `errorHandler` (not both, but a second call is not
/// something to bet a crash on: a `CheckedContinuation` resumed twice traps), and may call neither (the iPhone away, the
/// answer lost), which would leave the screen on "sending" forever. The first outcome wins: the iPhone's answer, a failure,
/// the time limit or the caller's cancellation. Safe to call from any queue. A request whose task is cancelled before it
/// starts is not sent at all (`arm` says so).
nonisolated final class WatchReplyOnce<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Error>?
    private var early: Result<Value, Error>?
    private var finished = false

    /// Hands the continuation over. False when an outcome came first (the task was already cancelled, the time ran out):
    /// the continuation is resumed with it and nothing may be started.
    fileprivate func arm(_ continuation: CheckedContinuation<Value, Error>) -> Bool {
        lock.lock()
        if let early { lock.unlock(); continuation.resume(with: early); return false }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    /// Takes the outcome if it is the first one; the others are dropped.
    func finish(_ result: Result<Value, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        guard let continuation else { early = result; lock.unlock(); return }
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }

    /// Runs `start` (which gives the handlers to WatchConnectivity) and waits for the first outcome; `onTimeout` after `limit`.
    /// `start` does not run when the task is cancelled already.
    static func request(limit: Duration, onTimeout: Error, start: (WatchReplyOnce<Value>) -> Void) async throws -> Value {
        let once = WatchReplyOnce<Value>()
        let timer = Task { try await Task.sleep(for: limit); once.finish(.failure(onTimeout)) }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, Error>) in
                guard once.arm(continuation) else { return }
                start(once)
            }
        } onCancel: { once.finish(.failure(CancellationError())) }
    }
}

/// Every `WCSession.sendMessage` of the watch. WatchConnectivity calls the reply and error handlers on its own queue
/// (`NSOperationQueue`, voucher `wcd`) and its header does not mark them `Sendable`. A closure written in a `@MainActor`
/// context (the default isolation of this target) is `@MainActor`, and Swift 6 checks that when the closure runs: called
/// from that queue it traps (`dispatch_assert_queue`, EXC_BREAKPOINT), which killed the app on a real watch. So the
/// handlers are written here, in a `nonisolated` scope and marked `@Sendable`; they touch no main-actor state and hop with
/// `Task { @MainActor in }` where they need to. A new closure for WCSession (or another API that calls back on its own
/// queue) goes here too, with a test in `WatchLinkTransportTests`. Check a build with `swift_task_isCurrentExecutor` in the
/// disassembly of these functions (none may take a `([String: Any]) -> ()` or `(Error) -> ()` closure).
nonisolated enum WatchLinkTransport {
    /// How long the iPhone has to answer a message: more than its slowest send (`ShareSender`: `session.resume` 60 s, then
    /// `prompt.submit` 60 s, and the iPhone's own limit of 160 s, `WatchSync.relayLimit`). Shorter, the watch would say
    /// "Not confirmed" about a message that is still on its way. `sendMessage` has no limit a person would wait for.
    static let sendLimit: Duration = .seconds(175)
    /// The same for a model or level (`ShareSender.chatSettings`: 45 to 60 s per step).
    static let settingsLimit: Duration = .seconds(75)

    /// WatchConnectivity says the answer was lost, not that the message was: it may have arrived (WCError 7011, 7012).
    static func replyLost(_ error: Error) -> Bool {
        let error = error as NSError
        guard error.domain == WCErrorDomain, let code = WCError.Code(rawValue: error.code) else { return false }
        return code == .messageReplyFailed || code == .messageReplyTimedOut
    }

    /// Asks the iPhone for a fresh handoff (`WatchHandoffRequest`); the one in its answer goes to `take`, which hops to the
    /// main actor itself. A failure changes nothing: the next ask or push does the work.
    static func askForHandoff(session: WCSession, take: @escaping @Sendable (Data) -> Void) {
        session.sendMessage(WatchHandoffRequest.message, replyHandler: { @Sendable reply in
            guard let data = WatchHandoffRequest.handoff(in: reply) else { return }
            take(data)
        }, errorHandler: { @Sendable _ in })
    }

    /// The same ask for a person who is waiting: the handoff, or an error when there is none within `limit`.
    static func handoff(session: WCSession, limit: Duration = .seconds(10)) async throws -> Data {
        try await WatchReplyOnce<Data>.request(limit: limit, onTimeout: WatchRelayError.unconfirmed) { once in
            session.sendMessage(WatchHandoffRequest.message, replyHandler: { @Sendable reply in
                if let data = WatchHandoffRequest.handoff(in: reply) {
                    once.finish(.success(data))
                } else {
                    once.finish(.failure(WatchRelayError.unconfirmed))
                }
            }, errorHandler: { @Sendable _ in once.finish(.failure(WatchRelayError.phoneAway)) })
        }
    }

    /// Asks for the faces the disk lacks. A message without a reply handler reaches the iPhone's delegate only if it
    /// implements the variant without one, so there is a (empty) reply handler; when the send fails, `fallback` sends the
    /// same message as user info (queued by the system).
    static func sendFaceRequest(session: WCSession, message: [String: Any], fallback: @escaping @Sendable ([String: Any]) -> Void) {
        nonisolated(unsafe) let message = message   // a property list, only read
        session.sendMessage(message, replyHandler: { @Sendable _ in }, errorHandler: { @Sendable _ in fallback(message) })
    }

    /// The bot menu's request: the iPhone answers with the chat's model and level, or with its refusal.
    static func settings(session: WCSession, payload: [String: Any], limit: Duration = WatchLinkTransport.settingsLimit) async throws -> WatchRelaySettingsState {
        try await WatchReplyOnce<WatchRelaySettingsState>.request(limit: limit, onTimeout: WatchSettingsFailure.unconfirmed) { once in
            session.sendMessage(payload, replyHandler: { @Sendable reply in
                if let words = WatchRelayMessage.error(in: reply) {
                    once.finish(.failure(WatchRelaySettings.failure(words: words)))
                } else if let state = WatchRelaySettings.state(in: reply) {
                    once.finish(.success(state))
                } else {
                    // An iPhone build without the bot menu answers a plain "ok" (or nothing it knows).
                    once.finish(.failure(WatchSettingsFailure.oldPhone))
                }
            }, errorHandler: { @Sendable error in
                once.finish(.failure(replyLost(error) ? WatchSettingsFailure.unconfirmed : WatchSettingsFailure.phoneAway))
            })
        }
    }

    /// A message the iPhone sends for the watch (`WatchRelayMessage`).
    static func send(session: WCSession, payload: [String: Any], limit: Duration = WatchLinkTransport.sendLimit) async throws {
        try await WatchReplyOnce<Void>.request(limit: limit, onTimeout: WatchRelayError.unconfirmed) { once in
            session.sendMessage(payload, replyHandler: { @Sendable reply in
                if let words = WatchRelayMessage.error(in: reply) {
                    once.finish(.failure(WatchRelayError.refused(words)))
                } else {
                    once.finish(.success(()))
                }
            }, errorHandler: { @Sendable error in
                once.finish(.failure(replyLost(error) ? WatchRelayError.unconfirmed : WatchRelayError.phoneAway))
            })
        }
    }
}

nonisolated enum WatchRelayError: Error, Equatable, Sendable {
    /// The iPhone can't be reached right now (out of range, off). Nothing was sent.
    case phoneAway
    /// The message went to the iPhone and no answer came in time (or the answer was lost): it may well have been sent.
    case unconfirmed
    /// The iPhone tried and the gateway (or the iPhone) said no: its words.
    case refused(String)

    var message: String {
        switch self {
        case .phoneAway: "Not sent. Keep your iPhone nearby and try again."
        case .unconfirmed: "Not confirmed. Check the chat."
        case .refused(let words): words
        }
    }
}

/// Sends a message through the paired iPhone (`WatchRelayMessage`).
@MainActor protocol WatchRelay {
    func send(_ message: WatchRelayMessage) async throws
    /// Asks the iPhone to read or change a chat's model and level; answers what the chat has.
    func settings(_ message: WatchRelaySettings) async throws -> WatchRelaySettingsState
}

extension WatchRelay {
    func settings(_ message: WatchRelaySettings) async throws -> WatchRelaySettingsState {
        throw WatchSettingsFailure.phoneAway
    }
}

@MainActor struct PhoneRelay: WatchRelay {
    func settings(_ message: WatchRelaySettings) async throws -> WatchRelaySettingsState {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated, session.isReachable else {
            throw WatchSettingsFailure.phoneAway
        }
        let payload = message.dictionary
        return try await WatchLinkTransport.settings(session: session, payload: payload)
    }

    func send(_ message: WatchRelayMessage) async throws {
        let session = WCSession.default
        guard WCSession.isSupported(), session.activationState == .activated, session.isReachable else {
            throw WatchRelayError.phoneAway
        }
        // The id is made once per message by whoever sends it (`WatchRelayIDs`), not here: a second try of the same message
        // must carry the same id for the iPhone to see it is the same one (`WatchRelayLedger`).
        var stamped = message
        if stamped.deviceName == nil { stamped.deviceName = WKInterfaceDevice.current().name }   // the origin note's name
        let payload = stamped.dictionary
        try await WatchLinkTransport.send(session: session, payload: payload)
    }
}
