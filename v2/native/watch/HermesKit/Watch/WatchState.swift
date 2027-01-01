import Foundation

/// The watch's first screen. There is no sign-in on the watch: a gateway only ever arrives from the iPhone.
nonisolated enum WatchAppState: String, Sendable {
    /// The iPhone hasn't handed over a gateway yet.
    case noGateway
    /// The iPhone has gateways, but only ones it reaches through its own SSH connection, which the watch can't open.
    case sshOnly
    /// The gateway is behind Cloudflare Access, which the watch doesn't support yet.
    case accessOnly
    /// The chosen gateway didn't answer.
    case unreachable
    /// The chosen gateway didn't answer, and its address is on a tailnet: only the iPhone (with Tailscale) gets there.
    case unreachableTailscale
    /// Hermes refused the session the iPhone handed over (or its Nous token ran out): the iPhone has to renew it.
    case signInExpired
    /// The same, with the iPhone out of reach: nothing can renew it until the iPhone is back.
    case signInExpiredPhoneAway
    /// The iPhone has no saved bots for the chosen gateway yet: it has to be opened there once.
    case rosterMissing
    case bots

    var isUnreachable: Bool { self == .unreachable || self == .unreachableTailscale }
    var needsSignIn: Bool { self == .signInExpired || self == .signInExpiredPhoneAway }

    /// The full-screen notice shown instead of the bots list; `nil` while the list shows.
    var notice: WatchNotice? {
        switch self {
        case .noGateway: WatchNotice(symbol: "iphone", title: "Open HQ on your iPhone",
                                    message: "Your bots will show up here.")
        case .sshOnly: WatchNotice(symbol: "iphone", title: "Works only on your iPhone",
                                  message: "This gateway can't be used on Apple Watch.")
        case .accessOnly: WatchNotice(symbol: "iphone", title: "Not supported yet",
                                     message: "This gateway uses Cloudflare Access. Use it on your iPhone.")
        case .unreachableTailscale:
            WatchNotice(symbol: "iphone.radiowaves.left.and.right", title: "Can't reach this gateway",
                        message: "It's only reachable through your iPhone (Tailscale). Keep your iPhone nearby.", action: .tryAgain)
        case .unreachable:
            WatchNotice(symbol: "wifi.exclamationmark", title: "Can't reach this gateway",
                        message: "Check your connection and try again.", action: .tryAgain)
        case .signInExpired:
            WatchNotice(symbol: "iphone", title: "Signed Out",
                        message: "Open HQ on your iPhone, then try again.", action: .tryAgain)
        case .signInExpiredPhoneAway:
            WatchNotice(symbol: "iphone.slash", title: "Sign-in expired",
                        message: "Bring your iPhone nearby to renew it. Unsent messages are kept.", action: .tryAgain)
        case .rosterMissing:
            WatchNotice(symbol: "iphone", title: "No bots yet",
                        message: "Open HQ on your iPhone once.")
        case .bots: nil
        }
    }

    /// The first screen for the gateways the iPhone handed over. A usable one wins: the list shows its bots.
    static func launch(gateways: [WatchGatewayRoute]) -> WatchAppState {
        if gateways.isEmpty { return .noGateway }
        if gateways.contains(.direct) { return .bots }
        return gateways.contains(.sshOnPhone) ? .sshOnly : .accessOnly
    }

    /// The screen for a gateway at `host` that didn't answer: a tailnet address gets the "keep your iPhone nearby" words.
    static func noAnswer(from host: String?) -> WatchAppState {
        guard let host, WatchTailnet.isTailnetHost(host) else { return .unreachable }
        return .unreachableTailscale
    }
}

/// While Try Again is asking the gateway again, its button waits and can't be tapped twice.
nonisolated enum WatchRetryPhase: String, Sendable { case idle, trying }

/// How a gateway saved on the iPhone is reached, as far as the watch is concerned.
nonisolated enum WatchGatewayRoute: String, Sendable {
    /// An address the watch can call itself (HTTPS, or a tailnet address while the iPhone is near).
    case direct
    /// A port on the iPhone's own loopback, forwarded over an SSH connection the iPhone opens (spec 01 §3 [ssh]).
    case sshOnPhone
    /// Behind Cloudflare Access, whose keys never leave the iPhone.
    case cloudflareAccess
}

/// A full-screen notice in place of the bots list: no navigation title; at most one button.
nonisolated struct WatchNotice: Equatable, Sendable {
    let symbol: String
    let title: String
    let message: String
    var action: WatchNoticeAction? = nil
}

nonisolated enum WatchNoticeAction: String, Sendable {
    case tryAgain
    var title: String { switch self { case .tryAgain: "Try Again" } }
}

nonisolated enum WatchChatState: String, Sendable {
    /// `awaitingAnswer`: the bot asked a question (`WatchQuestion`) and waits for one of its answers.
    case idle, working, streaming, awaitingApproval, awaitingAnswer
    var isBusy: Bool { self == .working || self == .streaming }
}

/// How much of a chat's history is in memory, for the top of the chat.
nonisolated enum WatchHistoryStatus: String, Sendable {
    /// The newest page is on its way.
    case loading
    /// Older messages are on the gateway: scrolling to the top asks for them.
    case more
    case loadingOlder
    /// Everything is shown.
    case complete
    /// The cap is reached: older messages stay on the iPhone (`WatchHistory.cappedNote`).
    case capped
    /// The last read of an older page failed; nothing is asked again until the person taps Try Again.
    case olderFailed
    /// The newest page could not be read; it is asked again by itself, and Try Again asks at once.
    case unloaded
}

/// What the very top of a chat shows above its oldest message (`WatchHistoryTopView`), from the history status.
nonisolated enum WatchHistoryTop: String, Sendable {
    /// A chat that really has no messages: \"No messages yet\".
    case empty
    /// The chat could not be read: one sentence and Try Again.
    case unloaded
    /// The newest page, or an older one, is on its way: a small spinner (older: with \"Loading earlier messages\").
    case spinner, loadingEarlier
    /// There is more on the gateway but it has not been asked for: a small \"Load earlier\" button (reaching the top asks by itself).
    case loadEarlier
    /// The cap is reached: \"Older messages are on your iPhone\" with a Handoff button.
    case onPhone
    /// The chat's first message is on screen.
    case start
    /// \"Couldn't load earlier messages\" and Try Again.
    case failed

    static func of(_ status: WatchHistoryStatus, hasMessages: Bool) -> WatchHistoryTop {
        switch status {
        case .loading: .spinner
        case .loadingOlder: .loadingEarlier
        case .more: .loadEarlier
        case .capped: .onPhone
        case .complete: hasMessages ? .start : .empty
        case .olderFailed: .failed
        case .unloaded: .unloaded
        }
    }
}

/// The bots list → chat transition. The chat is mounted outside the screen, then the tapped portrait flies into the
/// bar's centre while the transcript comes in from above and the side buttons from their sides; Back plays it in
/// reverse. `mounting` and `leaving` have the pieces outside the screen (`isPlaced` false), `entering` and `open` at
/// their place. A deep link or DEBUG screen goes straight to `open`.
nonisolated enum WatchChatEntry: String, Sendable {
    case list, mounting, entering, open, leaving

    var showsChat: Bool { self != .list }
    /// The chat's pieces are at their place (and the bots list is out of sight).
    var isPlaced: Bool { self == .entering || self == .open }
    /// The portrait is in the air, so neither the list's nor the bar's own copy is drawn.
    var isFlying: Bool { self == .mounting || self == .entering || self == .leaving }

    /// A tap on a bot's portrait.
    func opening() -> WatchChatEntry { self == .list ? .mounting : self }
    /// The chat is laid out and the bar has said where its face is.
    func placed() -> WatchChatEntry { self == .mounting ? .entering : self }
    /// Back, also while still coming in.
    func closing() -> WatchChatEntry { self == .open || self == .entering ? .leaving : self }
    /// The motion ended.
    func settled() -> WatchChatEntry {
        switch self {
        case .entering: .open
        case .leaving: .list
        default: self
        }
    }
}

nonisolated enum WatchChatPresentation: String, Sendable {
    case none, approvalSheet, approvalOptions, alwaysAllowConfirmation, phoneHint
    /// The bot's question full screen, with its answers (Settings › Inline Questions off).
    case questionSheet
    /// Inline Approvals: the "…" button's view with Allow for This Chat and Always Allow.
    case approvalMore

    /// The approval sheet stays on screen while its More… and Always Allow dialogs are up.
    var isApprovalSheet: Bool { self == .approvalSheet || self == .approvalOptions || self == .alwaysAllowConfirmation }
    /// Dialogs that sit on top of the approval sheet; leaving one without a choice returns to the sheet.
    var isApprovalDialog: Bool { self == .approvalOptions || self == .alwaysAllowConfirmation }

    /// The state after `presented` was dismissed. A late dismissal of something no longer shown changes nothing.
    func dismissing(_ presented: WatchChatPresentation) -> WatchChatPresentation {
        guard self == presented else { return self }
        return presented.isApprovalDialog ? .approvalSheet : .none
    }
}

/// A decision on a command approval. Titles match the iPhone's approval card.
nonisolated enum WatchApprovalChoice: String, CaseIterable, Sendable, Codable {
    case runOnce, allowForChat, alwaysAllow, reject

    /// The wording on the iPhone (`PromptLayout` / `ApprovalDockCard`) for the button that picks this choice.
    var buttonTitle: String {
        switch self {
        case .runOnce: "Run"
        case .allowForChat: "Allow for This Chat"
        case .alwaysAllow: "Always Allow"
        case .reject: "Reject"
        }
    }
    /// The name recorded in the chat's receipt line.
    var receiptName: String {
        switch self {
        case .runOnce: "Run Once"
        case .allowForChat: "Allowed for This Chat"
        case .alwaysAllow: "Always Allowed"
        case .reject: "Rejected"
        }
    }
}

/// Which way the person is scrolling, read from the scroll offset with hysteresis: a few points of drift in the other
/// direction (a finger's tremor, a rubber-band bounce at the end) never flips it, and a direction is reported once
/// per run, when the movement in it first adds up to `threshold`.
nonisolated struct WatchScrollDirectionDetector: Sendable {
    enum Direction: Sendable { case up, down }
    var threshold: Double = 8
    private var last: Double?
    private var run: Double = 0
    private var reported: Direction?

    init(threshold: Double = 8) { self.threshold = threshold }

    /// `offset` grows when the content moves up, that is when the person reads toward the newest message ("down").
    mutating func feed(_ offset: Double) -> Direction? {
        defer { last = offset }
        guard let last else { return nil }
        let delta = offset - last
        guard delta != 0 else { return nil }
        // A change of direction starts a new run.
        if (delta > 0) != (run > 0), run != 0 { run = 0; reported = nil }
        run += delta
        let direction: Direction = run > 0 ? .down : .up
        guard abs(run) >= threshold, reported != direction else { return nil }
        reported = direction
        return direction
    }

    /// Scrolling began or the offset moved by something other than the person: forget the run.
    mutating func reset() { last = nil; run = 0; reported = nil }
}

/// Scrolling toward older messages hides the bottom bar. Scrolling back shows the arrow;
/// it leaves before the bar returns at the end. Back is always available in the toolbar.
nonisolated struct WatchChromeVisibility: Equatable, Sendable {
    enum Phase: String, Sendable {
        /// Bar and top controls in place; no arrow. How a chat opens.
        case shown
        /// Sliding out (about 0.3 s); the arrow may not come yet.
        case hiding
        /// Out, no arrow.
        case hidden
        /// Out, the down-arrow at the bottom edge.
        case arrow
        /// The arrow is sliding away; the bar returns when this has finished.
        case arrowLeaving
    }
    private(set) var phase: Phase = .shown
    /// Dictation, the approval sheet or similar is on: the controls stay.
    private(set) var locked = false

    var barsVisible: Bool { phase == .shown }
    var arrowVisible: Bool { phase == .arrow }
    /// True while a slide is running and `settled(atBottom:)` is due after it.
    var needsSettling: Bool { phase == .hiding || phase == .arrowLeaving }

    /// Scrolling toward older messages (past the hysteresis).
    mutating func scrolledUp() {
        guard !locked else { return }
        switch phase {
        case .shown: phase = .hiding
        case .arrow: phase = .hidden
        default: break
        }
    }

    /// Scrolling toward newer messages (past the hysteresis) while not at the end.
    mutating func scrolledDown() {
        guard !locked else { return }
        if phase == .hidden { phase = .arrow }
    }

    /// The end of the chat was reached, by scrolling or by the arrow.
    mutating func reachedBottom() {
        switch phase {
        case .hidden: phase = .shown
        case .arrow: phase = .arrowLeaving
        default: break  // `hiding` settles into `shown` when it finds the end under it
        }
    }

    /// A slide finished.
    mutating func settled(atBottom: Bool) {
        switch phase {
        case .hiding: phase = atBottom ? .shown : .hidden
        case .arrowLeaving: phase = .shown
        default: break
        }
    }

    /// Where the bar's part rests in view, from its global frame while the bar is slid `lift` points down: the place
    /// the carousel's buttons, its portrait size and Back's flight are measured from.
    static func restingY(_ globalY: Double, lift: Double) -> Double { globalY - lift }

    /// Back: the controls are in place at once, the arrow gone, whatever the phase, so the
    /// portrait flies from the bar's face and the carousel's buttons come back where the bar's are (v8: Back from a
    /// chat read upward left the carousel without its buttons and with a portrait grown into their room).
    mutating func leaving() {
        phase = .shown
    }

    /// Dictation or a sheet began (true) or ended (false). Starting one brings the controls back.
    mutating func setLocked(_ value: Bool) {
        locked = value
        guard value else { return }
        switch phase {
        case .arrow: phase = .arrowLeaving
        case .hidden, .hiding: phase = .shown
        default: break
        }
    }
}

/// The native scroll view owns the pan and snap. Phase gates actions, not portrait size.
nonisolated struct WatchCarousel: Equatable, Sendable {
    enum Phase: String, Sendable { case scrolling, settled, opening }
    private(set) var phase: Phase = .settled
    /// The bot nearest the centre (the one a tap opens).
    private(set) var centered: String?

    /// The side buttons are on screen only while the list rests.
    var showsSideButtons: Bool { phase == .settled && centered != nil && !centeredIsSettings }

    /// The carousel's last element, after the last bot: the Settings item (a round gear in the portraits' place). It is
    /// not a bot: no keyboard or microphone, no badge, and a tap opens Settings. One id for every gateway mode.
    static let settingsID = "\u{1}settings"
    var centeredIsSettings: Bool { centered == Self.settingsID }

    mutating func scrollingBegan() {
        guard phase != .opening else { return }
        phase = .scrolling
    }

    /// Only the actual position at idle counts, never a prediction made before an interruption.
    mutating func finishScroll(nearest id: String?) {
        guard phase != .opening else { return }
        settle(on: id ?? centered)
    }

    /// The centred bot's chat is opening (a tap on the portrait or a side button). Only a rest can open: a chat
    /// is never opened while the list moves. The side buttons fly to the chat's bar, so they are not "away".
    /// Returns the bot to open.
    @discardableResult mutating func open() -> String? {
        guard phase == .settled, let id = centered else { return nil }
        phase = .opening
        return id
    }

    /// A touch that stops a moving list belongs to the scroll view, even on the last pixel of a snap.
    func canTap(_ id: String) -> Bool {
        phase == .settled && centered == id
    }

    /// The bot at the centre changed while the list moves. True when it really did (one haptic click each).
    @discardableResult mutating func center(on id: String?) -> Bool {
        guard phase != .opening, id != centered else { return false }
        centered = id
        return true
    }

    /// The list came to rest on `id`.
    mutating func settle(on id: String?) {
        centered = id
        phase = .settled
    }

    /// Whether the carousel's scroll view should hold the Digital Crown: the list is showing (no chat on it or flying
    /// back to it), nothing is pushed over it (Settings). A sheet (the gateways) asks again when it closes. The crown goes to the
    /// view with focus; after a chat, Settings or a sheet has been up, focus has to be asked for again.
    static func ownsCrown(entry: WatchChatEntry, pathIsEmpty: Bool) -> Bool {
        entry == .list && pathIsEmpty
    }

    /// The bot whose middle is nearest `viewportMid`; on a tie the earlier one in the list.
    static func centeredID(_ rows: [(id: String, midY: Double)], viewportMid: Double) -> String? {
        var best: (id: String, distance: Double)?
        for row in rows {
            let distance = abs(row.midY - viewportMid)
            if best == nil || distance < best!.distance { best = (row.id, distance) }
        }
        return best?.id
    }

    /// 0 at the centre, 1 one row (`pitch`) or more away: how far a row has fallen back from the centre.
    static func falloff(distance: Double, pitch: Double) -> Double {
        guard pitch > 0 else { return 0 }
        return min(1, abs(distance) / pitch)
    }

    /// The portrait's size while the list moves (and the neighbours': they are smaller still): as wide as the screen leaves
    /// room for a button on each side of it, at most `limit`.
    static func portraitSize(screenWidth: Double, button: Double, limit: Double = 104) -> Double {
        min(limit, screenWidth - 2 * (button + 8 + 2))
    }

    /// The minimum clear space between the resting portrait and the header above it or the name below it.
    static let settledGap: Double = 4

    /// The resting portrait, grown on purpose until no neighbour is left on screen: its diameter and where its centre
    /// sits (screen points from the top). It is the biggest circle that fits between the header's real bottom edge
    /// (`headerBottom`: the lowest of the gateway's name and the navigation bar's bottom, measured on the screen; 0
    /// while unmeasured, then 14 % of the height stands in) and the button row of the chat's bar (`buttonRowTop`),
    /// with the bot's name (`nameHeight`, as tall as its text size makes it) and `settledGap` above and below, and
    /// never wider than the screen less 16 pt. It never reaches under the header.
    static func settledPortrait(screenWidth: Double, screenHeight: Double, headerBottom: Double, buttonRowTop: Double,
                                nameHeight: Double) -> (diameter: Double, centerY: Double) {
        let top = (headerBottom > 0 ? headerBottom : screenHeight * 0.14).rounded(.up) + settledGap
        let room = buttonRowTop - settledGap - nameHeight - settledGap - top
        let diameter = max(0, min(screenWidth - 16, room)).rounded(.down)
        return (diameter, top + diameter / 2)
    }

    /// The Settings element at rest has no button row under it, so the icon and its caption are centred in all the room
    /// between the header (`headerBottom` plus `settledGap`) and the display's bottom edge (`bottomInset` kept free):
    /// no bigger than `limit` (a share of a resting bot's portrait, so the gear never fills the screen) nor the room or
    /// the screen less 16 pt, the block of icon, 4 pt and caption in the middle.
    static let settingsShare: Double = 0.8

    static func settledSettings(screenWidth: Double, screenHeight: Double, headerBottom: Double, bottomInset: Double,
                                nameHeight: Double, limit: Double = .infinity) -> (diameter: Double, centerY: Double) {
        let top = (headerBottom > 0 ? headerBottom : screenHeight * 0.14).rounded(.up) + settledGap
        let available = screenHeight - bottomInset - top
        let diameter = max(0, min(limit, screenWidth - 16, available - settledGap - nameHeight)).rounded(.down)
        let block = diameter + settledGap + nameHeight
        return (diameter, top + (available - block) / 2 + diameter / 2)
    }
}
