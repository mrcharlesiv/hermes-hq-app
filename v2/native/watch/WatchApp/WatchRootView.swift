import SwiftUI
import WatchKit

enum WatchRoute: Hashable {
    case bots
    case settings
    case chat(bot: String, conversation: String, title: String)
    case thread(bot: String, conversation: String, title: String)

    init(bot: String, conversation: String, title: String, isThread: Bool = false) {
        self = isThread ? .thread(bot: bot, conversation: conversation, title: title) : .chat(bot: bot, conversation: conversation, title: title)
    }
    var bot: String {
        switch self { case .bots, .settings: ""; case .chat(let bot, _, _), .thread(let bot, _, _): bot }
    }
    var conversation: String {
        switch self { case .bots, .settings: ""; case .chat(_, let id, _), .thread(_, let id, _): id }
    }
    var title: String {
        switch self { case .bots, .settings: ""; case .chat(_, _, let title), .thread(_, _, let title): title }
    }
    var isThread: Bool { if case .thread = self { true } else { false } }
}

/// What the chat should do once it has come in: the bots list's keyboard and microphone start something.
enum WatchChatLaunch: Equatable {
    case dictate
    /// The id of the words already kept for this chat (`WatchStore.hold`).
    case send(String)
}

/// Which of the bar's three places.
enum WatchBarPart: Hashable { case keyboard, face, microphone }

extension WatchChatEntry {
    /// A transparent scroll view can still compete for the Crown. Bring it back for the return flight, not before.
    var mountsBots: Bool { !isPlaced }
}

extension WatchCarousel {
    /// A ScrollPosition alone starts at zero when watchOS makes a fresh scroll view. The margins put the
    /// first portrait and Settings at opposite ends of the scroll range, one pitch between successive targets.
    func initialAnchor(in ids: [String]) -> UnitPoint {
        guard let centered, !ids.isEmpty else { return .top }
        let index = centeredIsSettings ? ids.count : (ids.firstIndex(of: centered) ?? 0)
        return UnitPoint(x: 0.5, y: CGFloat(index) / CGFloat(ids.count))
    }

    /// Seed the scroll view and its tap tracker from the same row, even when the order changed behind the chat.
    @MainActor mutating func returning(to id: String, among ids: [String], tracker: CarouselTracker, pitch: Double) -> ScrollPosition {
        let rows = ids + [Self.settingsID]
        let index = rows.firstIndex(of: id) ?? 0
        tracker.setOrder(rows)
        tracker.pitch = pitch
        tracker.scrolled = Double(index) * pitch
        settle(on: rows[index])
        return ScrollPosition(id: rows[index], anchor: .center)
    }
}

struct WatchRootView: View {
    let store: WatchStore
    @State private var path: [WatchRoute] = []
    @Environment(\.scenePhase) private var scenePhase
    /// Bots list → chat. The chat is the stack's root content, not a pushed route, so the bot's portrait can fly
    /// into the bar (a system push cannot carry one view across two screens). Threads and Settings still push.
    @State private var entry: WatchChatEntry = .list
    @State private var openRoute: WatchRoute?
    /// The carousel row of the open chat (its id differs from the chat's own in All Gateways Together).
    @State private var openCarouselID: String?
    @State private var carousel = WatchCarousel()
    @State private var carouselPosition = ScrollPosition(idType: String.self)
    @State private var listPosition = ScrollPosition(idType: String.self)
    @State private var listOffset: CGFloat = 0
    /// The Digital Crown belongs to the carousel's scroll view; it has to be asked for again once a chat, Settings or
    /// the gateway list has been up (focus stays where it last was, on the chat's transcript).
    @FocusState private var carouselFocused: Bool
    /// The carousel's (or the list's) scroll view identity: a new one gets the crown back after a chat (`WatchCrownKeeper`).
    @State private var crownKeeper = WatchCrownKeeper()
    @State private var tracker = CarouselTracker()
    /// Where the centred portrait rests, on screen: where a flight starts and ends.
    @State private var restRect: CGRect = .zero
    @State private var barFrames: [WatchBarPart: CGRect] = [:]
    /// The bar's face as the chat last measured it: the carousel's buttons wait at the bar's places before any chat opened this run.
    @State private var lastFace: CGRect?
    @State private var launch: WatchChatLaunch?
    @State private var carouselInputPresented = false
    @State private var carouselInput = WatchCarouselInput.State()
    /// Set when the mounting chat has reported where the bar's face is (`place()` waits for it).
    @State private var faceMeasured = WatchSignal()
    /// The carousel keeps the order it first showed (opening a bot moves it to the top of `store.bots`, which would
    /// shift the rows under the flying portrait); bots that appear later are added at the end.
    @State private var carouselOrder: [String] = []
    @State private var epoch = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// A plain fade instead of the portrait's flight: Reduce Motion, and the list (its tiles scroll, so a flight has no fixed start).
    private var simpleTransition: Bool { reduceMotion || store.local.botsView == .list }
    private var navigationState: WatchRoute { path.last ?? openRoute ?? .bots }
    /// About 0.4 s, no overshoot worth seeing: the same curve for every piece, in and out.
    private static var motion: Animation {
        let spring = Animation.spring(duration: 0.42, bounce: 0.08)
        #if DEBUG
        // -WatchSlowMotion: four times slower, to look at the frames.
        if ProcessInfo.processInfo.arguments.contains("-WatchSlowMotion") { return spring.speed(0.25) }
        #endif
        return spring
    }
    private var side: CGFloat { WatchCornerIcon.side }
    private var portraitSize: CGFloat {
        CGFloat(WatchCarousel.portraitSize(screenWidth: Double(WatchScreen.bounds.width), button: Double(side)))
    }
    private var pitch: CGFloat { portraitSize + (store.isAllGateways ? 36 : 26) }
    /// Room under the portrait for the bot's name (and, in All Gateways Together, its gateway's).
    /// The name is a footnote line, so it grows with the text size (and the gateway's small line under it does not).
    @ScaledMetric(relativeTo: .footnote) private var nameLine: CGFloat = 18
    private var nameHeight: CGFloat { (nameLine + (store.isAllGateways ? 12 : 0)).rounded(.up) }
    /// Where the header ends on the screen, as the system laid it out on this very watch (a real one has a different
    /// bar from the simulator): the bottom of the gateway's line where the toolbar put it, less the raise the line is
    /// drawn with (an offset is not part of the frame that is measured).
    @State private var headerMaxY: CGFloat = 0
    /// The gateways' sheet is the header's, but the tap strip over the header opens it too (`WatchGatewayStrip`).
    @State private var gatewaysShown = false
    private var headerBottom: CGFloat { headerMaxY > 0 ? headerMaxY - WatchGatewayButton.headerRaise : 0 }
    /// The resting portrait: big, above the bar's button row, the same on every screen size.
    private var settledPortrait: (diameter: CGFloat, centerY: CGFloat) {
        let screen = WatchScreen.bounds
        let p = WatchCarousel.settledPortrait(screenWidth: Double(screen.width), screenHeight: Double(screen.height),
                                              headerBottom: Double(headerBottom), buttonRowTop: Double(barFrame(.face).midY - side / 2), nameHeight: Double(nameHeight))
        return (CGFloat(p.diameter), CGFloat(p.centerY))
    }
    /// The Settings element at rest: centred between the header and the screen's bottom (no button row under it).
    private var settledSettings: (diameter: CGFloat, centerY: CGFloat) {
        let screen = WatchScreen.bounds
        let p = WatchCarousel.settledSettings(screenWidth: Double(screen.width), screenHeight: Double(screen.height),
                                              headerBottom: Double(headerBottom), bottomInset: Double(WatchBarMetrics.bottomInset),
                                              nameHeight: Double(nameHeight),
                                              limit: Double(settledPortrait.diameter) * WatchCarousel.settingsShare)
        return (CGFloat(p.diameter), CGFloat(p.centerY))
    }
    private var settledRect: CGRect {
        let p = settledPortrait, screen = WatchScreen.bounds
        return CGRect(x: screen.midX - p.diameter / 2, y: p.centerY - p.diameter / 2, width: p.diameter, height: p.diameter)
    }
    private func centeredBot(in bots: [WatchBot]) -> WatchBot? { carousel.centered.flatMap { id in bots.first { $0.id == id } } }

    var body: some View {
        let _ = WatchPerf.count(.rootBody)
        Group {
            if let notice = store.appState.notice {
                WatchNoticeView(notice: notice, retryPhase: store.retryPhase, store: store) { store.tryAgain() }
            } else {
                // The store keeps the order still while the carousel moves or a chat is open (`WatchStore.bots`); it is
                // read once here and handed down (it sorts on every read).
                let bots = store.bots
                botsList(bots)
                    .overlay { flyingLayer(bots) }
                    .overlay(alignment: .topLeading) {
                        // Above the system bar: the whole left of the clock's row opens the gateways.
                        if entry == .list, path.isEmpty, store.showsGatewaySwitcher {
                            WatchGatewayStrip(presented: $gatewaysShown).ignoresSafeArea()
                        }
                    }
            }
        }
        .onOpenURL { url in
            guard url.scheme == "hermeshq-watch", url.host == "bots" else { return }
            if navigationState != .bots { abandonChat() }
        }
        // A stale handoff is asked for again when the app comes to the front or shows the bots (`WatchHandoffRefresh`).
        .task(id: WatchNotificationRouter.shared.delivery) {
            guard let delivery = WatchNotificationRouter.shared.delivery else { return }
            // Tear down the old chat (including its sheet, voice input and pending launch) before switching owners.
            abandonChat()
            let token = epoch
            try? await Task.sleep(for: .milliseconds(150))
            // A cold callback may precede the first WC handoff. Never wait for a later prompt or a different login.
            for _ in 0..<20 where store.handoff == nil && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            guard !Task.isCancelled, WatchNotificationRouter.shared.delivery == delivery else { return }
            defer { WatchNotificationRouter.shared.delivery = nil }
            guard token == epoch, entry == .list, path.isEmpty, let target = delivery.target,
                  let bot = store.notificationBot(target) else { return }
            openCarouselID = bot.id
            openRoute = WatchRoute(bot: bot.conversation, conversation: bot.conversation, title: bot.name)
            entry = .open
        }
        .onAppear { WatchLink.shared.askForHandoff() }
        // The open chat was another gateway's or person's: back to the bots, without a word.
        .onChange(of: store.abandonedChats) { abandonChat() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { WatchLink.shared.askForHandoff() } }
        .onChange(of: entry) { _, now in if now == .list { WatchLink.shared.askForHandoff() } }
        // The sign-in ran out, or the iPhone is back while it has: the iPhone is asked to renew it, without a tap.
        .onChange(of: store.appState) { _, now in if now == .signInExpired { WatchLink.shared.askForHandoff() } }
    }

    // MARK: flying pieces

    /// The bar face's place; before the bar has reported it, a guess at the bottom centre.
    private var landingFrame: CGRect { barFrame(.face) }

    private func barFrame(_ part: WatchBarPart) -> CGRect {
        // The corner buttons report their place with the slide-in offset still on them, so only the face (which has
        // none) is trusted; the buttons sit beside it.
        if let face = barFrames[.face] ?? lastFace {
            switch part {
            case .face: return face
            case .keyboard: return face.offsetBy(dx: -(side + WatchBarMetrics.gap), dy: 0)
            case .microphone: return face.offsetBy(dx: side + WatchBarMetrics.gap, dy: 0)
            }
        }
        let screen = WatchScreen.bounds
        let x: CGFloat = switch part {
        case .keyboard: screen.midX - side - WatchBarMetrics.gap - side / 2
        case .face: screen.midX - side / 2
        case .microphone: screen.midX + side / 2 + WatchBarMetrics.gap
        }
        return CGRect(x: x, y: screen.maxY - side - WatchBarMetrics.bottomInset, width: side, height: side)
    }

    /// The tapped portrait crosses screens in screen coordinates above navigation. Input controls stay in the chat.
    @ViewBuilder private func flyingLayer(_ bots: [WatchBot]) -> some View {
        GeometryReader { proxy in
            let origin = proxy.frame(in: .global).origin
            ZStack {
                if entry.isFlying, !reduceMotion, let route = openRoute {
                    let rect = entry.isPlaced ? landingFrame : restRect
                    WatchAvatarView(bot: store.bot(route.bot), name: route.title, size: rect.width)
                        // On Back the flying copy is new: insert it at the bar, not as a fade at full size.
                        .transition(entry == .leaving ? AnyTransition.scale(scale: landingFrame.width / max(1, rect.width))
                            .combined(with: .offset(x: landingFrame.midX - rect.midX, y: landingFrame.midY - rect.midY)) : .identity)
                        .position(x: rect.midX - origin.x, y: rect.midY - origin.y)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                // Only the portrait crosses screens. The carousel's static input row leaves the tree before
                // chat entry; WatchChatView owns its own controls, including during a return flight.
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea()
    }

    // MARK: opening and closing

    private func openChat(_ bot: WatchBot) {
        guard entry == .list else { return }
        WatchTrace.event("chat.open")
        #if DEBUG
        WatchPerfMonitor.begin("chat.open")
        #endif
        // All Gateways Together: a bot of another gateway makes that gateway the one read, before the chat opens.
        store.focus(bot)
        openCarouselID = bot.id
        restRect = settledRect
        carousel.settle(on: bot.id)
        _ = carousel.open()
        epoch += 1
        openRoute = WatchRoute(bot: bot.conversation, conversation: bot.conversation, title: bot.name)
        barFrames = [:]
        faceMeasured.reset()
        if simpleTransition {
            withAnimation(.easeInOut(duration: 0.25)) { entry = .open }
        } else {
            entry = entry.opening()
        }
    }

    /// Mounted outside the screen; once the bar has said where its face is, everything moves in together.
    private func place() async {
        guard entry == .mounting else { return }
        // Not a polling loop: the chat's landing report wakes this up (at most 0.3 s), then one turn of the
        // run loop lets the layout that measured the face commit before the flight starts.
        await faceMeasured.wait(timeout: .milliseconds(300))
        await Task.yield()
        guard entry == .mounting else { return }
        let mine = epoch
        withAnimation(Self.motion, completionCriteria: .logicallyComplete) {
            entry = entry.placed()
        } completion: {
            if mine == epoch { entry = entry.settled() }
        }
    }

    private func restoreBots() {
        guard let route = openRoute else { return }
        store.willReturnToList()
        let id = openCarouselID ?? route.bot
        carouselPosition = carousel.returning(to: id, among: store.bots.map(\.id), tracker: tracker, pitch: Double(pitch))
    }

    private func abandonChat() {
        epoch += 1
        restoreBots()
        path = []; gatewaysShown = false; launch = nil; openRoute = nil; openCarouselID = nil; entry = .list
    }

    private func closeChat() {
        guard entry == .open || entry == .entering else { return }
        WatchTrace.event("chat.back")
        #if DEBUG
        WatchPerfMonitor.begin("chat.back")
        #endif
        epoch += 1
        let mine = epoch
        launch = nil
        // A notification can open the chat without a flight in.
        restRect = settledRect
        restoreBots()
        if simpleTransition {
            withAnimation(.easeInOut(duration: 0.25)) { entry = .list; openRoute = nil }
        } else {
            withAnimation(Self.motion, completionCriteria: .logicallyComplete) {
                entry = entry.closing()
            } completion: {
                if mine == epoch { entry = entry.settled(); openRoute = nil }
            }
        }
    }

    #if DEBUG
    /// A DEBUG screen or a launcher URL: the chat stands there at once, no flight.
    private func present(_ route: WatchRoute) { openRoute = route; entry = .open }
    #endif

    // MARK: the carousel

    private func scrollPhaseChanged(_ phase: ScrollPhase) {
        #if DEBUG
        if phase != .idle { WatchPerfMonitor.beginIfNone("carousel") }
        #endif
        store.carouselMoving(phase != .idle)
        // Never promote a predicted destination to settled. A second finger or crown movement
        // can interrupt the snap, and the native scroll view then reports a different centre.
        if phase == .idle {
            carousel.finishScroll(nearest: tracker.centeredID())
        } else if carousel.phase == .settled {
            carousel.scrollingBegan()
        }
    }

    /// The content scrolled (once per frame, from the scroll view): the bot nearest the middle changed, one haptic
    /// click for each bot passed.
    private func scrolled(to offset: Double, pitch: Double) {
        tracker.scrolled = offset
        tracker.pitch = pitch
        rowMoved()
    }

    private func rowMoved() {
        if let id = tracker.centeredID(), carousel.center(on: id) { WKInterfaceDevice.current().play(.click) }
    }

    private var ownsCrown: Bool {
        WatchCarousel.ownsCrown(entry: entry, pathIsEmpty: path.isEmpty)
    }

    /// Gets the crown back for the carousel. The chat (or Settings) took it, and asking with `@FocusState` once it has
    /// gone does nothing on watchOS: the carousel's scroll view is made anew instead, and the new one gets the screen's
    /// default focus (`WatchCrownKeeper`). Right away when the carousel had the crown before (back from a chat: the
    /// chat leaves the tree in this same update), and once more a moment later in case something still held it.
    private func takeCrown() {
        guard !carouselInputPresented else { return }
        carouselFocused = true
        if crownKeeper.held { renewCarousel("now") }
        Task {
            try? await Task.sleep(for: .milliseconds(350))
            renewCarousel("later")
        }
    }

    private func renewCarousel(_ when: String) {
        #if DEBUG
        if WatchFocusLog.keeperOff { return }
        #endif
        guard !carouselInputPresented,
              crownKeeper.renewIfLost(owns: ownsCrown && WatchCrownSheets.shared.open == 0) else { return }
        #if DEBUG
        WatchFocusLog.note("carousel renewed (\(when)) → identity \(crownKeeper.identity)")
        #endif
    }

    // MARK: header

    /// The gateway's name (with its arrow when there are several), the one leading item, left aligned. With no trailing
    /// item the system keeps its clock at the top right (its default place). Settings is the carousel's last element and
    /// the list's last tile, not a button up here.
    private var headerContent: some View {
        WatchGatewayButton(store: store, style: .header, onDismiss: { takeCrown() }, presented: $gatewaysShown)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { headerMaxY = $0 }
    }

    @ToolbarContentBuilder private var listToolbar: some ToolbarContent {
        if entry == .list { ToolbarItem(placement: .topBarLeading) { headerContent } }
    }

    private static let settingsItem = WatchBot(id: WatchCarousel.settingsID, name: "Settings", unread: 0, activity: 0)

    private func rowTapped(_ id: String, open: () -> Void) {
        guard entry == .list, path.isEmpty, carousel.canTap(id), tracker.centeredID() == id else { return }
        open()
    }

    private func carouselList(_ bots: [WatchBot]) -> some View {
        let ids = bots.map(\.id)
        let pitch = self.pitch
        // The bot the carousel rests on (a pause of more than 0.6 s there is the cue to fetch its chat ahead).
        let resting: String? = entry == .list && carousel.phase == .settled ? carousel.centered : nil
        return GeometryReader { proxy in
            let mid = proxy.size.height / 2
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(bots) { bot in
                        WatchCarouselRow(
                            bot: bot, size: portraitSize, pitch: pitch, viewportMid: mid,
                            resting: carousel.phase == .settled,
                            isCentered: carousel.centered == bot.id,
                            reduceMotion: reduceMotion,
                            settledDiameter: settledPortrait.diameter,
                            settledOffset: settledPortrait.centerY - mid,
                            nameHeight: nameHeight,
                            portraitHidden: entry.showsChat && (openCarouselID ?? openRoute?.bot) == bot.id
                        )
                        .id(bot.id)
                        .onTapGesture {
                            rowTapped(bot.id) { openChat(bot) }
                        }
                        .accessibilityAction { if entry == .list, carousel.phase == .settled { openChat(bot) } }
                        .accessibilityIdentifier("watch.bot.\(bot.id)")
                    }
                    // The last element, after the last bot (once, whatever the gateway mode): Settings.
                    WatchCarouselRow(
                        bot: Self.settingsItem, size: portraitSize, pitch: pitch, viewportMid: mid,
                        resting: carousel.phase == .settled,
                        isCentered: carousel.centeredIsSettings,
                        reduceMotion: reduceMotion,
                        settledDiameter: settledSettings.diameter,
                        settledOffset: settledSettings.centerY - mid,
                        nameHeight: nameHeight,
                        portraitHidden: false
                    )
                    .id(WatchCarousel.settingsID)
                    .onTapGesture {
                        rowTapped(WatchCarousel.settingsID) { path.append(.settings) }
                    }
                    .accessibilityAction { if entry == .list, carousel.phase == .settled { path.append(.settings) } }
                    .accessibilityIdentifier("watch.carousel.settings")
                }
                .scrollTargetLayout()
            }
            .defaultScrollAnchor(carousel.initialAnchor(in: ids), for: .initialOffset)
            .scrollPosition($carouselPosition)
            .id(crownKeeper.identity)
            .focused($carouselFocused)
            // The big portrait reaches under the clock's row: no fade where the list meets it.
            .scrollEdgeEffectHidden(true, for: .top)
            .onChange(of: ownsCrown) { _, owns in if owns { takeCrown() } }
            .scrollTargetBehavior(.viewAligned(anchor: .center))
            .contentMargins(.vertical, max(0, (proxy.size.height - pitch) / 2), for: .scrollContent)
            .onScrollPhaseChange { _, phase in
                #if DEBUG
                WatchPerfMonitor.scroll("carousel.\(phase) offset=\(tracker.scrolled) pitch=\(pitch)")
                #endif
                scrollPhaseChanged(phase)
            }
            // The one place the carousel looks at its rows: how far the content has scrolled (0: the first row is in
            // the middle). The rows are `pitch` apart, so the row in the middle and each row's distance from it follow.
            .onScrollGeometryChange(for: Double.self) { Double($0.contentOffset.y + $0.contentInsets.top) } action: { _, offset in
                scrolled(to: offset, pitch: Double(pitch))
            }
            .onChange(of: ids, initial: true) { _, ids in
                tracker.setOrder(ids + [WatchCarousel.settingsID])
                tracker.pitch = Double(pitch)
                rowMoved()
            }
            .task(id: resting) {
                // The carousel has stood on this bot for 0.6 s: its chat is likely next.
                guard let id = resting, let bot = bots.first(where: { $0.id == id }) else { return }
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
                store.prefetch(bot)
            }
            #if DEBUG
            .onChange(of: carousel.phase) { _, phase in WatchPerfMonitor.mark("carousel.phase \(phase.rawValue)") }
            .onChange(of: entry, initial: true) { _, state in
                WatchFocusLog.note("carousel mounted: \(state.rawValue) reduced=\(reduceMotion)")
            }
            .onDisappear { WatchFocusLog.note("carousel disappeared") }
            #endif
            .onAppear {
                WatchTrace.event("carousel.appear")
                #if DEBUG
                WatchPerfMonitor.firstFrame("launch")
                #endif
                if carouselOrder.isEmpty { carouselOrder = ids }
                if ownsCrown { takeCrown() }
                if carousel.centered == nil { carousel.settle(on: bots.first?.id ?? WatchCarousel.settingsID) }
                #if DEBUG
                // -WatchCarouselAt settings: the carousel rests on its last element.
                if ProcessInfo.processInfo.arguments.contains("-WatchCarouselAt"), ProcessInfo.processInfo.arguments.contains("settings") {
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        carouselPosition.scrollTo(id: WatchCarousel.settingsID, anchor: .center)
                        try? await Task.sleep(for: .milliseconds(600))
                        carousel.settle(on: WatchCarousel.settingsID)
                    }
                }
                #endif
            }
            .onChange(of: ids) { old, ids in
                // The first bots came in while the carousel rested on Settings alone.
                if old.isEmpty, carousel.centeredIsSettings, let first = ids.first {
                    carousel.settle(on: first); carouselPosition.scrollTo(id: first, anchor: .center); return
                }
                // The mode was switched or another gateway's bots came in: a centred bot that is gone gives way to the first.
                guard entry == .list, let centered = carousel.centered else { return }
                // Re-ordered while standing: the bot in the middle stays in the middle.
                if ids.contains(centered) || carousel.centeredIsSettings { carouselPosition.scrollTo(id: centered, anchor: .center); return }
                carouselOrder = ids
                carousel.settle(on: ids.first)
                if let first = ids.first { carouselPosition.scrollTo(id: first, anchor: .center) }
            }
            .coordinateSpace(name: "carousel")
        }
        .ignoresSafeArea()
        .transition(.opacity)
        .allowsHitTesting(entry == .list)
        .accessibilityHidden(entry != .list)
    }

    private func botsList(_ bots: [WatchBot]) -> some View {
        // Bots with something unread: their chats are fetched ahead while the bots are on screen.
        let unread = entry == .list ? bots.filter { $0.unread > 0 } : []
        return NavigationStack(path: $path) {
            ZStack {
                if entry.mountsBots && store.local.botsView == .list {
                    WatchBotsListView(
                        bots: bots, groupBy: store.groupBy, hiddenID: entry.showsChat ? (openCarouselID ?? openRoute?.bot) : nil,
                        focus: $carouselFocused, identity: crownKeeper.identity, position: $listPosition, offset: $listOffset,
                        open: { bot in if entry == .list { openChat(bot) } },
                        settings: { if entry == .list { path.append(.settings) } },
                        moving: { store.carouselMoving($0) }
                    )
                    .transition(.opacity)
                    .allowsHitTesting(entry == .list)
                    .accessibilityHidden(entry != .list)
                    .onChange(of: ownsCrown) { _, owns in if owns { takeCrown() } }
                    .onAppear { takeCrown() }
                } else if entry.mountsBots {
                    carouselList(bots)
                        .overlay(alignment: .bottom) {
                            if let bot = WatchCarouselInput.target(
                                bots: bots, centered: carouselInput.botID, view: store.local.botsView,
                                entry: entry, pathIsEmpty: path.isEmpty, settled: true
                            ) {
                                WatchCarouselInputView(bot: bot, source: store.dictation,
                                    state: carouselInput, reduceMotion: reduceMotion,
                                    presenting: { carouselInputPresented = true },
                                    submit: { bot, action in
                                        carouselInputPresented = false
                                        openChat(bot)
                                        // Typed words are kept at once: leaving before the chat is in loses nothing.
                                        if case .send(let text) = action { launch = .send(store.hold(text, in: bot.conversation)) }
                                        else { launch = action }
                                    })
                                    .equatable()
                            }
                        }
                        // Observe only rest/start edges. Nearest-row changes while moving are not inputs.
                        .onChange(of: carousel.phase == .settled ? carousel.centered : nil, initial: true) { _, restingID in
                            carouselInput.update(restingID: restingID)
                        }
                }
                if let route = openRoute, entry.showsChat {
                    WatchChatView(store: store, route: route, open: { path.append($0) }, stage: WatchChatStage(
                        placed: entry.isPlaced,
                        covered: !path.isEmpty,
                        holdsFace: entry.isFlying,
                        landing: { barFrames[$0] = $1; if $0 == .face { lastFace = $1; faceMeasured.set() } },
                        back: closeChat,
                        launch: entry == .open ? launch : nil,
                        consumeLaunch: { launch = nil }
                    ))
                    .transition(.opacity)
                }
            }
            .task(id: entry) { await place() }
            .task(id: unread.map(\.id)) { for bot in unread { store.prefetch(bot) } }
            // The carousel's or the list's focus (one of them is shown): the keeper follows it.
            .onChange(of: carouselFocused) { _, focused in
                if focused { carouselInputPresented = false }
                crownKeeper.focusChanged(focused)
                #if DEBUG
                WatchFocusLog.set("carousel", focused)
                #endif
            }
            #if DEBUG
            .task {
                // -WatchBackDemo: open the centred bot's chat, go Back, and say who holds the crown a second later.
                guard ProcessInfo.processInfo.arguments.contains("-WatchBackDemo") else { return }
                try? await Task.sleep(for: .seconds(2))
                WatchFocusLog.note("demo: open \(centeredBot(in: store.bots)?.id ?? "-")")
                if let bot = centeredBot(in: store.bots) { openChat(bot) }
                try? await Task.sleep(for: .seconds(2))
                WatchFocusLog.note("demo: back")
                closeChat()
                try? await Task.sleep(for: .seconds(1))
                WatchFocusLog.note("demo: 1 s after back, carouselFocused=\(carouselFocused) entry=\(entry.rawValue)")
            }
            #endif
            .toolbar { listToolbar }
            .navigationDestination(for: WatchRoute.self) { route in
                if route == .settings {
                    WatchSettingsView(store: store)
                } else {
                    WatchChatView(store: store, route: route) { path.append($0) }
                }
            }
            #if DEBUG
            .onAppear {
                guard path.isEmpty, entry == .list, let screen = WatchDemoScreen(arguments: ProcessInfo.processInfo.arguments) else { return }
                switch screen {
                case .approval: present(.init(bot: "nova", conversation: "nova", title: "Nova"))
                case .question: present(.init(bot: "scout", conversation: "scout", title: "Scout"))
                case .liveQuestion, .liveQuestionSheet: present(.init(bot: "scout", conversation: "scout", title: "Scout"))
                case .liveApproval, .liveApprovalSheet: present(.init(bot: "nova", conversation: "nova", title: "Nova"))
                case .thread:
                    present(.init(bot: "atlas", conversation: "atlas", title: "Atlas"))
                    path = [.init(bot: "atlas", conversation: "weekend-thread", title: "Atlas", isThread: true)]
                case .working, .streaming:
                    present(.init(bot: "scout", conversation: "scout", title: "Scout"))
                    store.startReply(to: "A short plan", in: "scout")
                case .chat, .details, .history, .historyCap, .historyLoading, .historyStart, .historyError, .botMenu, .thinkingGauge, .rich, .richScrolled, .richTable, .richWide, .richCards,
                     .richUnsupported: present(.init(bot: "atlas", conversation: "atlas", title: "Atlas"))
                case .opensLoading, .opensFollowing, .opensEmpty, .opensFailure, .opensDraft:
                    present(.init(bot: "wren", conversation: "wren", title: "Wren"))
                case .settings: path = [.settings]
                case .opensOutbox, .bots, .empty, .emptySSH, .unreachable, .unreachableTailscale, .gateways, .gatewaySwitched, .allGateways, .heavy: break
                }
            }
            #endif
        }
    }
}
