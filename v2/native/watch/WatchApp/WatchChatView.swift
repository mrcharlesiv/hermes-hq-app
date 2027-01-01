import SwiftUI
import WatchKit

/// The chat bar's place: a row at the bottom edge, buttons close to the face.
enum WatchBarMetrics {
    static let gap: CGFloat = 8
    static let bottomInset: CGFloat = 4
}

/// The screen, in points, for places that sit just outside it.
enum WatchScreen {
    static var bounds: CGRect { WKInterfaceDevice.current().screenBounds }
}

/// The pieces of the bots-list → chat transition that the chat view animates, and what it reports back.
struct WatchChatStage {
    /// The chat's pieces are at their place (false: waiting outside the screen, or on their way back out).
    var placed = true
    /// Something is pushed over the chat (a thread): it is not in front and leaves the crown alone.
    var covered = false
    /// The flying portrait stands in for the face in the bar's centre, so the bar's own face stays invisible.
    var holdsFace = false
    /// Where the bar's face is, in screen coordinates: the flying portrait's landing place.
    var landing: (WatchBarPart, CGRect) -> Void = { _, _ in }
    /// Back to the bots list. Nil in a thread: the system's Back pops it.
    var back: (() -> Void)?
    /// What the bots list's keyboard or microphone asked for, once the chat has come in.
    var launch: WatchChatLaunch?
    var consumeLaunch: () -> Void = {}
}

extension View {
    /// Tells the stage where this bar part sits (before any offset), so the flight can land on it. `lift`: how far
    /// the bar is slid out under it (the global frame includes it); the stage gets the bar's place in view, so the
    /// carousel's buttons and portrait size and Back's flight never take the place of a bar slid out (v8).
    func barPart(_ part: WatchBarPart, _ stage: WatchChatStage, lift: CGFloat = 0) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            let frame = proxy.frame(in: .global)
            return CGRect(x: frame.minX, y: WatchChromeVisibility.restingY(frame.minY, lift: lift), width: frame.width, height: frame.height)
        } action: { stage.landing(part, $0) }
    }
}

struct WatchChatView: View {
    let store: WatchStore
    let route: WatchRoute
    let open: (WatchRoute) -> Void
    /// How the chat comes in from the bots list (a thread, pushed by the system, keeps the defaults).
    var stage = WatchChatStage()
    @State private var presentation: WatchChatPresentation = .none
    @State private var requestSheet: WatchRequestPresentation?
    @State private var requestChanged = false
    @State private var invalidatedRequestSheet = false
    private var phoneHint: Bool {
        get { presentation == .phoneHint }
        nonmutating set { presentation = newValue ? .phoneHint : .none }
    }
    private func presenting(_ value: WatchChatPresentation) -> Binding<Bool> {
        Binding(get: { presentation == value }, set: { showing in
            if showing { presentation = value }
            else { presentation = presentation.dismissing(value) }
        })
    }
    @State private var dictation = WatchDictation()
    /// What the messages open over the chat, once for all of them (a bubble only reports the tap: `WatchRichHost`).
    @State private var richHost = WatchRichHost()
    @State private var richModels = WatchRichModels()
    @State private var richSheet: WatchRichSheet?
    @State private var phoneTarget: WatchOpenTarget?
    /// Whom the open text input was opened for; its words are never handed to anyone else by themselves.
    @State private var typingOwner: WatchStore.VoiceOwner?
    @State private var dictationOwner: WatchStore.VoiceOwner?
    @State private var webURL: URL?
    @State private var scrollRequest = 0
    /// A chat opens at its end, the newest message, as on the iPhone. Jumps go by edge, never to a marker.
    @State private var position = ScrollPosition(idType: String.self, edge: .bottom)
    /// The chat has been placed at its end once: reaching the top after that is the person's own scrolling.
    @State private var settled = false
    /// While an older page is on its way, what is on screen stays put (not observed: it changes every frame).
    @State private var olderPage = OlderPageHold()
    /// The bottom controls slide out while the person reads toward older messages (see `WatchChromeVisibility`).
    @State private var chrome = WatchChromeVisibility()
    @State private var chromeTask: Task<Void, Never>?
    /// Scroll direction bookkeeping: changes every frame, so not observed.
    @State private var tracker = ScrollTracker()
    /// Where the bar's parts rest, told to the root once their slides have stopped (`WatchLandingReports`).
    @State private var landing = WatchLandingReports()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The bot menu, opened by a tap on the bot's face in the bar (`WatchBotMenuView`).
    @State private var botMenu = false
    /// An unsent message written for a Bot Chat the bot has left: sending it to the current one is asked first.
    @State private var movedRetry: String?
    /// The transcript holds the Digital Crown; `crownKeeper` makes a new transcript when something else took it.
    /// Only the transcript as it was reads these two here (`WatchTranscriptFeatures.standard`).
    @FocusState private var transcriptFocused: Bool
    @State private var crownKeeper = WatchCrownKeeper()
    /// What this chat's transcript does about the crown; a chat keeps what it opened with.
    @State private var features: WatchTranscriptFeatures
    /// The crown's state, outside this body: a touch that takes the crown does not build the chat again.
    @State private var crownBox = WatchCrownBox()
    /// Settings › Chat scrolling as it was when this chat opened (the recorder's label); a chat keeps it.
    @State private var scrolling: WatchChatScrolling

    init(store: WatchStore, route: WatchRoute, open: @escaping (WatchRoute) -> Void, stage: WatchChatStage = WatchChatStage()) {
        self.store = store
        self.route = route
        self.open = open
        self.stage = stage
        var features = store.chatScrolling.features
        #if DEBUG
        features = WatchChatProbe.features() ?? features
        #endif
        _features = State(initialValue: features)
        _scrolling = State(initialValue: features == .standard ? .standard : .light)
    }
    #if DEBUG
    /// Insert a tiny Crown-stealing scroll view after two seconds (`-WatchFocusThief`) or during
    /// a drag (`-WatchFocusThiefDuringDrag`). Neither probe adds a recognizer to the transcript.
    @FocusState private var thiefFocused: Bool
    @State private var thiefShown = false
    private var thief: Bool { ProcessInfo.processInfo.arguments.contains("-WatchFocusThief") }
    #endif
    private var bot: WatchBot? { store.bot(route.bot) }
    #if DEBUG
    private var focusName: String { route.isThread ? "thread" : "chat" }
    private func focusSet(_ focused: Bool) {
        WatchFocusLog.set(focusName, focused)
        WatchPerfMonitor.scroll("focus \(focusName)=\(focused)")
    }
    private func focusNote(_ event: String) {
        let focused = features.focusApart ? crownBox.state.focused : transcriptFocused
        WatchFocusLog.note(focusName + " " + event + " (transcript " + String(focused) + ")")
    }
    #endif

    /// A question or approval that waits, or the hint that one does.
    nonisolated static func isWaiting(_ message: WatchMessage) -> Bool {
        message.askID != nil || message.id.hasPrefix("attention-")
    }

    /// The order the transcript draws its rows in: what waits comes last. A decided approval's card that stands below
    /// a request that still waits stays there (`WatchApprovalCards`): no card changes places when one is decided.
    nonisolated static func transcriptOrder(_ messages: [WatchMessage]) -> [WatchMessage] {
        var before: [WatchMessage] = [], last: [WatchMessage] = []
        for message in messages {
            if isWaiting(message) || (message.decided != nil && !last.isEmpty) { last.append(message) } else { before.append(message) }
        }
        return before + last
    }

    /// The bot's face in the bottom bar's centre, and the down arrow that takes its place: as small as the corner
    /// buttons beside them.
    private var face: CGFloat { WatchCornerIcon.side }
    /// The glass ring around the portrait in the bar.
    private static let facePadding: CGFloat = 3

    var body: some View {
        let _ = WatchPerf.count(.chatBody)
        let _ = WatchScrollRecorder.shared.bodyEvaluated()
        lifecycle(
            transcript
                // Comes in from above the screen with the portrait's flight (and goes back the same way).
                .offset(y: stage.placed ? 0 : -WatchScreen.bounds.height)
                // The system bottom bar: toolbar-sized buttons in the display's corners, kept inside its rounded edge,
                // and the transcript ends above it.
                .toolbar {
                    if stage.back != nil {
                        ToolbarItem(placement: .topBarLeading) {
                            Button { goBack() } label: { corner("chevron.left") }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Back").accessibilityIdentifier("watch.back")
                                .offset(x: stage.placed ? 0 : -80)
                        }
                    }
                }
        )
        // No navigation title: a bot's name can be long and the bar keeps only Back. The name stays for VoiceOver
        // (the portrait in the bar and the header line below).
        // The bar: keyboard, the bot's face and microphone in one row at the bottom edge, close together and centred,
        // as low as the display's rounded corners allow. Our own overlay, because the system's bottom bar puts its
        // items far out in the corners.
        .overlay {
            HStack(spacing: WatchBarMetrics.gap) { composer }
                // One transform for all three controls: a TextFieldLink and a Button must not take separate
                // hide/show paths. Use a whole display's height, including the bottom safe area and glass halo.
                .offset(y: barLift)
                .opacity(barFade)
                .allowsHitTesting(stage.placed && !barsOut)
                .padding(.bottom, WatchBarMetrics.bottomInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .ignoresSafeArea()
        }
        .alert("Show on iPhone", isPresented: presenting(.phoneHint)) {
            Button("OK", role: .cancel) { }
        } message: { Text("Open this chat in HQ on your iPhone. This demo does not transfer content.") }
        .watchQuestionSheet($presentation, question: store.latestQuestion(in: route.conversation)) {
            store.answer($0, toQuestion: store.latestQuestion(in: route.conversation)?.id ?? "", in: route.conversation)
        }
        .sheet(isPresented: Binding(
            get: { presentation == .approvalMore && store.pendingApproval(in: route.conversation)?.askID == nil && store.pendingApproval(in: route.conversation) != nil },
            set: { if !$0 && presentation == .approvalMore { presentation = .none } }
        )) {
            WatchApprovalMoreSheet(decide: decide, message: store.pendingApproval(in: route.conversation))
        }
        .sheet(isPresented: Binding(
            get: { presentation.isApprovalSheet && store.pendingApproval(in: route.conversation)?.askID == nil && store.pendingApproval(in: route.conversation) != nil },
            set: { if !$0 && presentation.isApprovalSheet { presentation = .none } }
        )) {
            if let message = store.pendingApproval(in: route.conversation) { approvalSheet(message) }
        }
        .sheet(item: $requestSheet, onDismiss: {
            if invalidatedRequestSheet {
                invalidatedRequestSheet = false
                requestChanged = true
            }
        }) { target in
            // After a tap: the request's own words and its answers or decisions, and nothing else.
            if !target.message.approval {
                WatchQuestionFlow(target: target, store: store, conversation: route.conversation).crownSheet()
            } else {
                WatchApprovalFlow(target: target, store: store, conversation: route.conversation).crownSheet()
            }
        }
        .onChange(of: requestOwner) { _, _ in invalidateRequestIfNeeded() }
        .onChange(of: store.requestRevision) { _, _ in invalidateRequestIfNeeded() }
        .confirmationDialog("This chat has moved on. Send it in the current chat?",
                            isPresented: Binding(get: { movedRetry != nil }, set: { if !$0 { movedRetry = nil } }),
                            presenting: movedRetry) { id in
            Button("Send") { Task { await store.retry(id, moved: true) } }
            Button("Cancel", role: .cancel) { }
        }
        .alert("This request changed", isPresented: $requestChanged) {
            Button("OK", role: .cancel) { }
        }
        .sheet(isPresented: $botMenu) {
            VStack {
                WatchOnPhoneCard(kind: "Open on iPhone", detail: "Chat") { phoneTarget = requestOwner; botMenu = false }
                WatchBotMenuView(store: store, bot: route.bot, name: route.title) { WatchAvatarView(bot: bot, name: route.title, size: 32) }
            }
        }
        // The messages' own sheets: a link, a table, some code, \"Show more\", \"Open on iPhone\" (and its Handoff activity).
        .sheet(item: $richSheet) { presented in WatchRichSheetView(sheet: presented, host: richHost) }
        .sheet(isPresented: Binding(get: { phoneTarget != nil }, set: { if !$0 { phoneTarget = nil } })) {
            WatchOnPhoneSheet(web: false, available: phoneTarget?.canHandoff == true).crownSheet()
        }
        .sheet(isPresented: Binding(get: { webURL != nil }, set: { if !$0 { webURL = nil } })) {
            WatchOnPhoneSheet(web: true).crownSheet()
        }
        .userActivity(WatchOpenTarget.activityType, isActive: phoneTarget?.canHandoff == true) { activity in
            guard let target = phoneTarget else { return }
            activity.title = WatchOpenTarget.title
            activity.isEligibleForHandoff = true
            activity.addUserInfoEntries(from: target.userInfo)
            activity.requiredUserInfoKeys = Set(target.userInfo.keys)
        }
        .userActivity(NSUserActivityTypeBrowsingWeb, isActive: webURL != nil) { activity in
            activity.isEligibleForHandoff = true
            activity.webpageURL = webURL
        }
    }

    /// The transcript: its scroll view and what reads its scrolling (the controls, older pages, the end).
    private var transcript: some View {
        ScrollView {
            // Not lazy: at most 200 messages, and exact heights keep the end and an older page from jumping.
            VStack(alignment: .leading, spacing: 7) {
                let messages = store.messages(in: route.conversation)
                historyRow
                let _ = richModels.keep(messages.lazy.map(\.id))
                // What waits for the person is last, where the chat opens and stays.
                // The identity is read here, with the scroll view's `.id`: read inside a row it is whatever the crown's
                // box holds when that row is built again, and the replaced scroll view's rows spoke for the new one.
                ForEach(Self.transcriptOrder(messages)) { [epoch = crownEpoch] message in
                    transcriptRow(message)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named("watch.transcript"))
                        } action: { frame in
                            if let request = tracker.reading.record(message.id, frame, epoch: epoch),
                               tracker.reading.pending == request { writePosition(y: request.offset) }
                        }
                        .onDisappear { tracker.reading.remove(message.id, epoch: epoch) }
                        .id(message.id)
                        #if DEBUG
                        .onAppear { WatchPerfMonitor.contentShown() }
                        #endif
                }
                if let draft = dictation.draft {
                    Text(draft).font(.footnote).padding(8)
                        .accessibilityIdentifier("watch.dictation.draft")
                    if let notice = dictation.draftNotice {
                        Text(notice).font(.caption2).foregroundStyle(.secondary)
                            .accessibilityIdentifier("watch.dictation.draftNotice")
                    }
                }
                if dictation.phase.hasBubble {
                    HStack {
                        Spacer(minLength: 20)
                        // Reads the microphone's levels and the countdown itself (ten times a second): the chat does not.
                        WatchDictationBubble(dictation: dictation, autoSend: store.local.autoSend, reduceMotion: reduceMotion)
                    }.accessibilityIdentifier("watch.dictation.bubble")
                }
                if store.working.contains(route.conversation) {
                    Text("Working…").font(.caption).foregroundStyle(.secondary)
                        .accessibilityIdentifier("watch.working")
                }
            }
            .coordinateSpace(name: "watch.transcript")
            .scrollTargetLayout()
            .padding(.horizontal, 6)
            // Keep clearance inside the content, including short, waiting-only transcripts.
            .padding(.bottom, face + WatchBarMetrics.bottomInset + 20)
        }
        .scrollPosition($position)
        // A link in a message's words opens the link sheet (one action for the whole chat).
        .environment(\.openURL, richHost.openLink)
        .id(crownEpoch)
        .watchCrownFocus(features.focusApart ? crownBox : nil, owns: crownOwns, input: crownKeeper.textInputPresented, here: $transcriptFocused, recover: recoverCrownApart) { focused in
            crownFocusChanged(focused)
            WatchScrollRecorder.shared.focusChanged(focused, owns: crownOwns)
            #if DEBUG
            focusSet(focused)
            #endif
        }
        // The last message ends above the floating bar; clearance lives in the VStack above.
        .ignoresSafeArea(.container, edges: .bottom)
        .alert(dictation.failure?.title ?? "", isPresented: Binding(
            get: { dictation.failure != nil },
            set: { if !$0 { dictation.dismissFailure() } }
        )) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(dictation.failure?.message ?? "")
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        // The person scrolled up to the top: the next older page (never on its own, never past the cap).
        .onScrollGeometryChange(for: Bool.self) { (geometry: ScrollGeometry) -> Bool in
            geometry.visibleRect.minY < 60 && geometry.contentSize.height > geometry.containerSize.height
        } action: { (_: Bool, nearTop: Bool) in
            nearTopChanged(nearTop)
        }
        // An older page inserted above the viewport after scrolling settles shifts the offset by its height.
        .onScrollGeometryChange(for: WatchScrollSpot.self) { (geometry: ScrollGeometry) -> WatchScrollSpot in
            // `scrollTo(y:)` counts from the content's top edge as it rests under the top inset (0 = at the top), while
            // `visibleRect.minY` is negative there: add the inset back.
            WatchScrollSpot(height: geometry.contentSize.height, offset: geometry.visibleRect.minY + geometry.contentInsets.top,
                            viewport: geometry.containerSize.height,
                            fits: geometry.containerSize.height > 0 && geometry.contentSize.height <= geometry.containerSize.height)
        } action: { (old: WatchScrollSpot, new: WatchScrollSpot) in
            holdOlderPage(old, new)
        }
        // The first page arrived (a live chat opens empty): start at its end.
        .onChange(of: store.history(in: route.conversation) == .loading) { (_: Bool, loading: Bool) in
            if !loading { followEnd() }
        }
        // The status turned `.more` with the top reached before it was (the first page came in): ask by itself. A page
        // that has just arrived over a top still in view asks for nothing more (`WatchOlderPaging`).
        .onChange(of: store.history(in: route.conversation)) { _, status in
            if status == .more, olderPage.waiting {
                olderPage.finishIfUnchanged(first: store.messages(in: route.conversation).first?.id)
            }
            if olderPage.paging.statusChanged(more: status == .more, settled: settled, waiting: olderPage.waiting) { loadOlderNow() }
        }
        // Which way the person scrolls (hysteresis in the detector) and whether the very end is reached.
        .onScrollGeometryChange(for: WatchScrollSample.self) { (geometry: ScrollGeometry) -> WatchScrollSample in
            WatchScrollSample(
                y: geometry.visibleRect.minY,
                remaining: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.visibleRect.maxY,
                contentHeight: geometry.contentSize.height,
                viewport: geometry.visibleRect.height,
                topInset: geometry.contentInsets.top)
        } action: { (old: WatchScrollSample, new: WatchScrollSample) in
            scrolled(old, new)
        }
        .onScrollPhaseChange { _, phase in
            #if DEBUG
            WatchPerfMonitor.scroll("phase \(phase) follow=\(tracker.followEnd)")
            if phase == .interacting, !thiefShown, ProcessInfo.processInfo.arguments.contains("-WatchFocusThiefDuringDrag") {
                Task {
                    try? await Task.sleep(for: .milliseconds(200))
                    WatchPerfMonitor.scroll("inject focus thief")
                    thiefShown = true
                }
            }
            #endif
            tracker.phaseChanged(phase)
            WatchScrollGate.shared.setBusy(phase != .idle)
            WatchScrollRecorder.shared.phaseChanged(phase, mode: scrolling, rows: store.messages(in: route.conversation).count)
            #if DEBUG
            if WatchChatProbe.phaseChanged(phase), WatchChatProbe.thiefYields { crownBox.gaveWay() }
            #endif
        }
        #if DEBUG
        .background { WatchTouchThief() }
        .background {
            if thiefShown {
                ScrollView { Color.clear.frame(width: 2, height: 40) }
                    .frame(width: 2, height: 2)
                    .focused($thiefFocused)
                    .onChange(of: thiefFocused) { _, focused in WatchFocusLog.set("thief", focused) }
                    .accessibilityHidden(true)
            }
        }
        #endif
        // Scope this to the transcript subtree, including any temporary crown owner
        // inside it. The sheets are outside; they keep the system's indicator.
        .scrollIndicators(.hidden, axes: .vertical)
        .overlay { WatchTranscriptIndicator(state: tracker.indicator) }
        // The down-arrow: small, alone at the bottom edge, only while the bar is out (never together with it).
        .overlay(alignment: .bottom) {
            if chrome.arrowVisible {
                Button { withAnimation { writePosition(edge: .bottom) } } label: {
                    Image(systemName: "arrow.down").font(.footnote.bold())
                        .frame(width: face, height: face)
                        .glassEffect(.regular.interactive(), in: Circle())
                        .contentShape(Circle().inset(by: -6))
                }
                .buttonStyle(.plain)
                .padding(.bottom, WatchBarMetrics.bottomInset)
                .ignoresSafeArea(edges: .bottom)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                .accessibilityLabel("Scroll to bottom").accessibilityIdentifier("watch.jump")
            }
        }
    }

    /// Which scroll view a row is in (its `.id`): a new value makes a new scroll view, and frames and departures from
    /// the one it replaced say nothing any more (the rows capture it as they are built).
    private var crownEpoch: Int { features.focusApart ? crownBox.identity : crownKeeper.identity }

    /// What the chat does as it appears, changes and goes away.
    private func lifecycle(_ content: some View) -> some View {
        content
        // Asked for by the bots list's keyboard (the words) or microphone. The list hands it over only once the chat's
        // flight is over (`entry == .open`), so there is nothing left to wait for: the microphone starts at once.
        .task(id: stage.launch) {
            guard let launch = stage.launch else { return }
            stage.consumeLaunch()
            switch launch {
            case .send(let id): store.deliver(id); requestEnd(explicit: true)
            case .dictate: startDictation()
            }
        }
        .onChange(of: chromeLocked) { _, locked in chromeEvent { $0.setLocked(locked) } }
        .onChange(of: scrollRequest) { followEnd() }
        .onChange(of: store.working.contains(route.conversation)) { scrollRequest += 1 }
        // The card becomes a taller receipt: keep it clear of the bottom bar.
        .onChange(of: store.pendingApproval(in: route.conversation) == nil) { scrollRequest += 1 }
        .onChange(of: store.pendingQuestion(in: route.conversation) == nil) { scrollRequest += 1 }
        .onChange(of: store.messages(in: route.conversation).last?.text) {
            // Follow a reply while it is being written.
            // Avoid an extra chat update for a request the scroll tracker will refuse.
            if !tracker.away, !tracker.touching, store.working.contains(route.conversation) { scrollRequest += 1 }
        }
        .onChange(of: dictation.phase) { _, phase in
            #if DEBUG
            WatchPerfMonitor.mark("dictation \(phase.rawValue)")   // the counters at the take's start and end
            #endif
            if phase.hasBubble { requestEnd(explicit: true) }
        }
        .onDisappear {
            chromeTask?.cancel()
            // The sign-in ran out over a dictated draft: its words stay, as an unsent message.
            if store.appState.needsSignIn, !dictation.dispatching, let draft = dictation.draft {
                store.hold(draft, in: route.conversation, owner: dictationOwner)
            }
            dictation.cancel(); store.close(route.conversation)
            tracker.reading.cancel()
            tracker.renewal?.cancel()
            tracker.phaseChanged(.idle)
            tracker.indicator.hide()
            WatchScrollRecorder.shared.chatClosed()
            if WatchScrollGate.shared.tracker === tracker {
                WatchScrollGate.shared.tracker = nil
                WatchScrollGate.shared.setBusy(false)
            }
            #if DEBUG
            focusSet(false); focusNote("left the tree")
            #endif
        }
        // One cancellable check: showing input or a sheet, regaining focus and leaving the
        // chat all cancel it. A later loss starts its own full delay.
        .task(id: features.focusApart ? false : needsCrown) { await keepCrown() }
        #if DEBUG
        .onChange(of: crownKeeper.textInputPresented) { _, presented in
            focusNote("system input \(presented ? "presented" : "dismissed")")
        }
        .task {
            guard thief else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            thiefShown = true
        }
        // `-WatchDictateDemo`: the chat starts a take (the demo engine: words, then quiet) once it has settled.
        .task {
            guard ProcessInfo.processInfo.arguments.contains("-WatchDictateDemo") else { return }
            try? await Task.sleep(for: .milliseconds(1200))
            if dictation.phase.showsComposer { startDictation() }
        }
        // `-WatchDemoScreen opensDraft`: words typed for the chat that was opened, handed over after it moved on (they wait
        // as an unsent bubble).
        .task {
            guard ProcessInfo.processInfo.arguments.contains("opensDraft") else { return }
            try? await Task.sleep(for: .seconds(6))
            sendTyped(WatchDemoChatOpens.words)
        }
        // `-WatchSendDemo <text>`: the chat sends this once it has settled (the stream measurements, no dictation needed).
        .task {
            let arguments = ProcessInfo.processInfo.arguments
            guard let flag = arguments.firstIndex(of: "-WatchSendDemo"), arguments.indices.contains(flag + 1) else { return }
            try? await Task.sleep(for: .milliseconds(1500))
            store.send(arguments[flag + 1], in: route.conversation)
        }
        #endif
        .onAppear {
            WatchScrollGate.shared.tracker = tracker
            WatchScrollRecorder.shared.chatOpened()
            richHost.present = { richSheet = $0 }
            richHost.onPhone = { phoneTarget = $0 }
            richHost.web = { webURL = $0 }
            store.open(route.conversation)
            typingOwner = store.voiceOwner(in: route.conversation)
            store.markRead(route.conversation)
            #if DEBUG
            focusNote("appeared")
            #endif
            #if DEBUG
            if demoScroll() { return }
            #endif
            // Once the rows have their real heights: the end, as on the iPhone.
            scrollRequest += 1
        }
        // A new message at the end (a refresh, a reply): followed while the person is at the end.
        .onChange(of: store.messages(in: route.conversation).last?.id) {
            if tracker.atBottom { scrollRequest += 1 }
        }
    }

    private static let chromeSpring = Animation.spring(duration: 0.3, bounce: 0)

    /// Runs one event of the controls' state machine inside the slide animation (a fade with Reduce Motion), and
    /// schedules the end of a slide: the next step waits for it, so bar and arrow are never on screen together.
    private func chromeEvent(_ event: (inout WatchChromeVisibility) -> Void) {
        var next = chrome
        event(&next)
        // A geometry callback may report the same direction/end repeatedly. Do not write @State or restart a
        // spring/task for a no-op: that invalidates the transcript while the native scroll view tracks the finger.
        guard next != chrome else { return }
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : Self.chromeSpring) { chrome = next }
        chromeTask?.cancel()
        guard chrome.needsSettling else { return }
        chromeTask = Task {
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 220 : 320))
            guard !Task.isCancelled else { return }
            chromeEvent { $0.settled(atBottom: tracker.atBottom) }
        }
    }

    /// Dictation in progress, the approval sheet or an alert: the controls stay where they are.
    private var chromeLocked: Bool { requestSheet != nil || !dictation.phase.showsComposer || presentation != .none || dictation.failure != nil }

    private func scrolled(_ old: WatchScrollSample, _ new: WatchScrollSample) {
        WatchScrollRecorder.shared.sample(offset: new.y, progress: new.progress, height: new.contentHeight)
        #if DEBUG
        WatchPerfMonitor.scroll("sample y=\(String(format: "%.1f", new.y)) content=\(String(format: "%.1f", new.contentHeight)) viewport=\(String(format: "%.1f", new.viewport)) remaining=\(String(format: "%.1f", new.remaining)) follow=\(tracker.followEnd) prog=\(tracker.programmatic) person=\(new.isPersonScroll(since: old))")
        #endif
        tracker.sample = new
        // A new scroll view is still finding the row that was being read (it starts at its end): none of this is
        // the person's scrolling, and the end it passes through is not reached.
        if tracker.reading.renewing { tracker.detector.reset(); return }
        if tracker.phase.isScrolling {
            tracker.indicator.show(new, resized: new.contentHeight != old.contentHeight)
        } else if new.travel <= 0 {
            tracker.indicator.hide()
        }
        // Keep a pinned, idle chat at the end as long bubbles take their final height. A
        // persistent size-change anchor could adjust the offset under an active contact.
        if settled, tracker.phase == .idle, !olderPage.waiting, !tracker.followEnd,
           WatchEndFollow.isAtEnd(old), new.contentHeight > old.contentHeight {
            tracker.followEnd = true
        }
        let atBottom = WatchEndFollow.isAtEnd(new)
        switch tracker.follow.step(old: old, new: new, hasMessages: !store.messages(in: route.conversation).isEmpty,
                                   olderPageWaiting: olderPage.waiting, animating: tracker.programmatic) {
        case .done: settle()
        // The view was resized (the bars coming in) or its content changed before the end was reached.
        case .scrollAgain:
            #if DEBUG
            WatchPerfMonitor.scroll("scrollTo end (follow again)")
            #endif
            writePosition(edge: .bottom)
        case .wait: break
        }
        if atBottom != tracker.atBottom {
            tracker.atBottom = atBottom
            if atBottom { tracker.away = false; chromeEvent { $0.reachedBottom() } }
        }
        // Only the person's movement counts: not the chat being placed, an older page arriving, our own scrollTo,
        // nor the content growing under a reply.
        guard stage.placed, settled, !tracker.programmatic, !olderPage.waiting,
              new.isPersonScroll(since: old) else { tracker.detector.reset(); return }
        // A rubber-band bounce past the end is not a scroll back.
        let y = new.y + min(0, new.remaining)
        switch tracker.detector.feed(y) {
        case .up: tracker.followEnd = false; tracker.away = true; chromeEvent { $0.scrolledUp() }
        case .down: if !atBottom { chromeEvent { $0.scrolledDown() } }
        case nil: break
        }
    }

    /// Only the person's own scrolling reads older pages, never the first layout before the chat is at its end.
    private func nearTopChanged(_ nearTop: Bool) {
        if olderPage.paging.topChanged(nearTop, settled: settled, more: store.history(in: route.conversation) == .more,
                                       waiting: olderPage.waiting) { loadOlderNow() }
    }

    /// The end is asked for: go there now, and again whenever the layout changes (the rows get their real heights, a
    /// reply grows) until the view is at the end (`scrolled`). Replaces fixed waits of 150 and 300 ms.
    /// The finger wins: not while a finger is on the scroll view, and not for what the chat does by itself (a reply
    /// growing, a card turning into a receipt) once the person has scrolled away from the end to read.
    private func followEnd() {
        tracker.followEnd = true
        guard tracker.followEnd, !tracker.away else {
            #if DEBUG
            WatchPerfMonitor.scroll("followEnd refused touching=\(tracker.touching) away=\(tracker.away)")
            #endif
            return
        }
        writePosition(edge: .bottom)
    }

    /// Asks for the end. `explicit`: the person did it (a message sent, a dictation started), which brings them back.
    private func requestEnd(explicit: Bool = false) {
        if explicit { tracker.away = false }
        scrollRequest += 1
    }

    /// The chat is at its end with its messages in: reaching the top after this is the person's own scrolling.
    private func settle() {
        guard !settled else { return }
        settled = true
        askIfShort()
    }

    /// Content shorter than the screen can't be scrolled to its top: the next page is read by itself, until it fills it.
    private func askIfShort() {
        let paging = olderPage.paging
        if olderPage.paging.layoutChanged(fits: paging.fits, settled: settled, more: store.history(in: route.conversation) == .more,
                                          waiting: olderPage.waiting) { loadOlderNow() }
    }

    /// The next older page (by reaching the top, or the Load earlier / Try Again button): what is on screen stays put.
    private func loadOlderNow() {
        olderPage.paging.requested()
        olderPage.waiting = true
        olderPage.firstID = store.messages(in: route.conversation).first?.id
        store.loadOlder(in: route.conversation)
    }

    /// The stage the bar's parts report to: while the chat is in its place their frames are told once their slides stop.
    private var reporting: WatchChatStage {
        var staged = stage
        let direct = stage.placed && !stage.holdsFace ? false : true
        staged.landing = { part, rect in
            // Once placed, the resting face has not moved: only its decorative hide/show transform has.
            // Nothing in the carousel needs these animation frames, even debounced. Keeping the last flight
            // measurement avoids scheduling/cancelling geometry-report tasks during a finger drag.
            guard direct else { return }
            landing.direct(part, rect, send: stage.landing)
        }
        return staged
    }

    private func goBack() {
        guard let back = stage.back else { return }
        WKInterfaceDevice.current().play(.click)
        // The controls are back in place first (they may be slid out after reading older messages): the portrait
        // flies from the bar's face and the carousel shows its buttons where the bar's are.
        chromeEvent { $0.leaving() }
        dictation.cancel(); back()
    }

    /// The chat is in front and should hold the crown (`WatchCrownKeeper.chatOwns`): its own sheets (an approval, a
    /// question, the bot menu) count with the ones its messages open.
    private var crownOwns: Bool {
        let own = presentation == .none && requestSheet == nil && !requestChanged && !invalidatedRequestSheet && !botMenu && movedRetry == nil ? 0 : 1
        return WatchCrownKeeper.chatOwns(placed: stage.placed, covered: stage.covered, sheets: WatchCrownSheets.shared.open + own)
    }

    private var needsCrown: Bool {
        !transcriptFocused && !crownKeeper.textInputPresented && crownOwns
    }

    /// A touch can take the Crown temporarily. Replacing the scroll view cancels that very
    /// contact, so recheck ownership and use the *final* offset only after scrolling settles.
    private func keepCrown() async {
        #if DEBUG
        if WatchFocusLog.keeperOff { return }
        #endif
        guard !features.focusApart, needsCrown else { return }
        do { try await Task.sleep(for: .milliseconds(450)) } catch { return }
        await WatchScrollGate.shared.afterScrolling()
        guard !Task.isCancelled, needsCrown else { return }
        guard tracker.recoverCrown(&crownKeeper, owns: crownOwns) else { return }
        tracker.reading.renewed(epoch: crownKeeper.identity, hold: false)
        WatchScrollRecorder.shared.renewed()
        #if DEBUG
        focusNote("renewed → identity \(crownKeeper.identity), phase \(tracker.phase)")
        WatchPerfMonitor.scroll("renew identity=\(crownKeeper.identity)")
        #endif
        if !tracker.atBottom, let offset = tracker.offset { writePosition(y: offset) }
    }

    /// The crown is still away at rest (`WatchCrownFocus`): a new scroll view when one is due. It starts at its end,
    /// with rows whose heights are not final, so the old one's offset is no place in it: away from the end the row
    /// that was being read is held where it was (`WatchReadingPosition.renewed`).
    private func recoverCrownApart() -> Bool {
        guard tracker.phase == .idle,
              crownBox.renew(owns: crownOwns, onlyAfterYield: features.renewOnlyAfterYield) else { return false }
        let held = tracker.reading.renewed(epoch: crownBox.identity, hold: !tracker.atBottom)
        WatchScrollRecorder.shared.renewed()
        #if DEBUG
        focusNote("renewed → identity \(crownBox.identity), phase \(tracker.phase)")
        WatchPerfMonitor.scroll("renew identity=\(crownBox.identity) held=\(held)")
        #endif
        // The old offset first, so that the new scroll view does not show its end meanwhile; the held row corrects it.
        if !tracker.atBottom, let offset = tracker.offset { writePosition(y: offset) }
        if held { settleRenewal() }
        return true
    }

    /// Once the new scroll view has its place, where it is counts again: it may be at its end after all (the row is
    /// gone), and no further report of its offset need come.
    private func settleRenewal() {
        tracker.renewal?.cancel()
        tracker.renewal = Task {
            while tracker.reading.renewing {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
            guard !Task.isCancelled, tracker.phase == .idle, let sample = tracker.sample else { return }
            scrolled(sample, sample)
        }
    }

    /// The transcript's focus changed. With the focus kept apart the keeper here only carries "the system's input is
    /// up" from the bar's links to `WatchCrownFocus`; the focus coming back ends that (Cancel has no callback).
    private func crownFocusChanged(_ focused: Bool) {
        if !features.focusApart { crownKeeper.focusChanged(focused) }
        else if focused, crownKeeper.textInputPresented { crownKeeper.textInputPresented = false }
    }

    private func writePosition(edge: Edge, line: Int = #line) {
        tracker.ifIdle {
            #if DEBUG
            WatchPerfMonitor.scroll("write edge=\(edge) line=\(line) phase=\(tracker.phase)")
            #endif
            position.scrollTo(edge: edge)
        }
    }

    private func writePosition(y: CGFloat, line: Int = #line) {
        tracker.ifIdle {
            #if DEBUG
            WatchPerfMonitor.scroll("write y=\(y) line=\(line) phase=\(tracker.phase)")
            #endif
            position.scrollTo(y: y)
        }
    }

    #if DEBUG
    private func writePosition(id: String, anchor: UnitPoint?, line: Int = #line) {
        tracker.ifIdle {
            WatchPerfMonitor.scroll("write id line=\(line) phase=\(tracker.phase)")
            position.scrollTo(id: id, anchor: anchor)
        }
    }
    #endif

    private func holdOlderPage(_ old: WatchScrollSpot, _ new: WatchScrollSpot) {
        tracker.offset = new.offset
        if let again = tracker.reading.observe(new) { writePosition(y: again.offset) }
        if old.offset != new.offset, old.height == new.height, settled {
            WatchScrollGate.shared.moved()
        }
        guard olderPage.waiting else {
            guard new.height != old.height || new.fits != old.fits else { return }
            if olderPage.paging.layoutChanged(fits: new.fits, settled: settled, more: store.history(in: route.conversation) == .more,
                                              waiting: false) { loadOlderNow() }
            return
        }
        olderPage.paging.fits = new.fits
        // Reading position is restored by the measured row, not by the total height delta.
        if store.history(in: route.conversation) != .loadingOlder {
            olderPage.waiting = false
            olderPage.paging.pageEnded()
            askIfShort()
        }
    }

    #if DEBUG
    /// DEBUG screens that start somewhere other than the end of the chat. True when the screen placed the chat itself.
    private func demoScroll() -> Bool {
        guard let screen = WatchDemoScreen(arguments: ProcessInfo.processInfo.arguments) else { return false }
        if WatchDemoLiveAsks.cardKind != nil {
            Task {
                try? await Task.sleep(for: .seconds(2))
                settled = true
                writePosition(edge: .top)
            }
            return true
        }
        switch screen {
        case .details:
            Task {
                try? await Task.sleep(for: .milliseconds(500))
                writePosition(id: "details", anchor: .top)
            }
            return true
        case .historyStart:
            return false   // scrolled by hand (axe swipes): the person's own scrolling reads the older page
        case .historyCap:
            // Read older pages as scrolling to the top would, until the cap, then show the top.
            Task {
                for _ in 0..<100 {
                    let status = store.history(in: route.conversation)
                    if status == .capped || status == .complete { break }
                    if status == .more { store.loadOlder(in: route.conversation) }
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(300))
                writePosition(edge: .top)
            }
            return true
        case .historyLoading, .historyError:
            // The top of the transcript as the person's own scrolling reaches it: the chat asks for an older page itself.
            Task {
                try? await Task.sleep(for: .milliseconds(800))
                settled = true
                writePosition(edge: .top)
            }
            return true
        case .botMenu, .thinkingGauge:
            botMenu = true
            return false
        case .liveQuestionSheet, .liveApprovalSheet:
            // Once the plugin's answer is in and the card is on screen: the request full screen, as a tap opens it.
            Task {
                // With `-WatchCardCase` the request opens as a tap opens it, with the watch's own answer path.
                for _ in 0..<(WatchDemoCardCases.name == nil ? 1 : 8) {
                    try? await Task.sleep(for: .milliseconds(1500))
                    guard let message = store.messages(in: route.conversation).first(where: {
                        screen == .liveQuestionSheet ? $0.question != nil : $0.approval
                    }) else { continue }
                    let native = WatchDemoCardCases.name == nil ? nil : store.nativeAskGrant(for: message, in: route.conversation)
                    if native == nil, WatchDemoCardCases.name != nil, message.askNote == nil, message.reviewStale != true { continue }
                    requestSheet = WatchRequestPresentation(message: message, owner: requestOwner, context: requestContext, native: native)
                    break
                }
            }
            return false
        case .rich, .richScrolled, .richTable, .richWide, .richCards, .richUnsupported:
            guard let target = screen.richTarget else { return false }
            Task {
                try? await Task.sleep(for: .milliseconds(700))
                writePosition(id: target.id, anchor: target.anchor)
            }
            return true
        default:
            return false
        }
    }
    #endif

    /// Above the oldest message shown (`WatchHistoryTopView`).
    private var historyRow: some View {
        WatchHistoryTopView(
            status: store.history(in: route.conversation),
            hasMessages: !store.messages(in: route.conversation).isEmpty,
            chat: store.openTarget(bot: route.bot, conversation: route.conversation, isThread: route.isThread),
            loadEarlier: loadOlderNow,
            retry: { store.loadOlder(in: route.conversation) })
    }

    /// A compact request: tapping it opens the approval sheet. It carries no decision buttons.
    private func approvalCard(_ message: WatchMessage) -> some View {
        Button { presentation = .approvalSheet } label: {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.shield.fill").font(.body).foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text(WatchApprovalWords.short).font(.footnote.bold()).lineLimit(1)
                    Text(message.commandSummary).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .contentShape(RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
        .watchChatBack(radius: 18, surface: .pendingRequest, interactive: true)
        .accessibilityLabel(WatchApprovalWords.title)
        .accessibilityHint(WatchApprovalWords.opensRequest)
        .accessibilityIdentifier("watch.approval.card")
    }

    /// Full-screen request: the whole command, then the decisions. No chat bar here, so nothing is covered.
    private func approvalSheet(_ message: WatchMessage) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label(WatchApprovalWords.title, systemImage: "exclamationmark.shield.fill")
                        .font(.headline).foregroundStyle(.orange)
                    Text(message.text).font(.footnote)
                    Text(message.command ?? "").font(.caption.monospaced())
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
                    if message.askID == nil {
                        Text(WatchApprovalWords.demo).font(.caption2).foregroundStyle(.secondary)
                    } else if !message.offers(.runOnce) {
                        Text(WatchApprovalWords.cutCommand).font(.caption2).foregroundStyle(.secondary)
                    }
                    // Small screen, small controls: compact glass capsules, not the system's full-height buttons.
                    if message.offers(.runOnce) {
                        WatchSheetButton(title: WatchApprovalChoice.runOnce.buttonTitle, tint: WatchPalette.strong) { decide(.runOnce) }
                            .accessibilityIdentifier("watch.approval.run")
                    }
                    WatchSheetButton(title: WatchApprovalChoice.reject.buttonTitle, tint: .red.opacity(0.6)) { decide(.reject) }
                        .accessibilityIdentifier("watch.approval.reject")
                    if message.offersMore {
                        WatchSheetButton(title: WatchApprovalWords.more) { presentation = .approvalOptions }
                            .accessibilityIdentifier("watch.approval.more")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 6)
            }
            // The sheet's scroll view has uneven side insets (more on the trailing side, most on the 49 mm watch),
            // which pushed the full-width buttons off centre: ignore them and set even margins on both sides.
            .contentMargins(.horizontal, 10, for: .scrollContent)
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
        }
        .confirmationDialog(WatchApprovalWords.more, isPresented: presenting(.approvalOptions), titleVisibility: .visible) {
            if message.offers(.allowForChat) {
                Button(WatchApprovalChoice.allowForChat.buttonTitle) { decide(.allowForChat) }
            }
            if message.offers(.alwaysAllow) {
                Button(WatchApprovalWords.alwaysAllow) {
                    Task {
                        try? await Task.sleep(for: .milliseconds(500))
                        if presentation.isApprovalSheet { presentation = .alwaysAllowConfirmation }
                    }
                }
            }
            Button(WatchApprovalWords.cancel, role: .cancel) { }
        }
        .confirmationDialog(WatchApprovalWords.alwaysTitle, isPresented: presenting(.alwaysAllowConfirmation), titleVisibility: .visible) {
            Button(WatchApprovalChoice.alwaysAllow.buttonTitle, role: .destructive) { decide(.alwaysAllow) }
            Button(WatchApprovalWords.cancel, role: .cancel) { }
        } message: { Text(message.askID == nil ? WatchApprovalWords.demoAlways : WatchApprovalWords.always) }
    }

    private func invalidateRequestIfNeeded() {
        if let target = requestSheet, let grant = target.native, target.owner == requestOwner {
            if store.nativeAskState(grant) != .changed { return }
        }
        guard let target = requestSheet, !target.matches(store.messages(in: route.conversation), owner: requestOwner) else { return }
        // A question is one card whatever the watch knows of it. Its screen stays while the same question waits (it
        // takes the answers when they come) and closes quietly once it no longer does: the card says what became of it.
        // An approval's screen without decisions does the same for the request with its id.
        if target.native == nil, target.owner == requestOwner {
            let shown = store.messages(in: route.conversation)
            let current = target.message.approval ? WatchApprovalCards.current(of: target.message, in: shown)
                : WatchQuestionCards.current(of: target.message, in: shown)
            if current == nil { requestSheet = nil }
            return
        }
        invalidatedRequestSheet = true
        requestSheet = nil
    }

    private var requestContext: String {
        [store.readingGateway?.label, route.title].compactMap { $0 }.joined(separator: " · ")
    }

    private var requestOwner: WatchOpenTarget {
        store.openTarget(bot: route.bot, conversation: route.conversation, isThread: route.isThread)
    }

    private func decide(_ choice: WatchApprovalChoice) {
        presentation = .none
        WKInterfaceDevice.current().play(.click)
        store.approve(choice, in: route.conversation)
    }

    @ViewBuilder private func transcriptRow(_ message: WatchMessage) -> some View {
        if message.askID == nil, message.id.hasPrefix("attention-") {
            WatchOnPhoneCard(kind: message.text, detail: "Open on iPhone") { phoneTarget = requestOwner }
        } else { messageView(message) }
    }

    @ViewBuilder private func messageView(_ message: WatchMessage) -> some View {
        if let delivery = message.delivery {
            WatchUnsentBubble(store: store, message: message, delivery: delivery) { movedRetry = $0 }
        } else if message.note {
            // The watch's own line (not sent, not changed): a little brighter than the transcript's grey, with a mark.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 10)).accessibilityHidden(true)
                Text(message.text).multilineTextAlignment(.leading)
            }
            .font(.caption2).foregroundStyle(.primary.opacity(0.8))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .watchChatBack(radius: 12)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("watch.note")
        } else if message.askID != nil, (message.approval && WatchApprovalFace(message).opens) || (message.question != nil && WatchQuestionFace(message).opens) {
            WatchRequestReviewCard(message: message, owner: requestOwner, context: requestContext,
                                   native: store.nativeAskGrant(for: message, in: route.conversation),
                                   revision: store.requestRevision, currentRevision: { store.requestRevision }) { target in
                guard requestSheet == nil else { return }
                guard target.matches(store.messages(in: route.conversation), owner: requestOwner) else {
                    requestChanged = true
                    return
                }
                requestSheet = target
            }
            .id(WatchRequestPresentation(message: message, owner: requestOwner).cardKey)
        } else if message.decided != nil {
            // An approval whose decision is on its way, or that no longer waits: its card with what became of it, at
            // its place in the chat. Nothing to tap.
            WatchDecidedCard(message: message)
        } else if message.asked != nil || (message.askID != nil && message.question != nil) {
            // A question that no longer waits, or whose answer is on its way: its card with what became of it, at its
            // place in the chat. Nothing to tap.
            WatchAskedCard(message: message)
        } else if message.approval {
            switch store.local.approvalStyle {
            case .card: approvalCard(message)
            case .inline:
                WatchInlineApproval(message: message, decide: decide, more: { presentation = .approvalMore })
            }
        } else if message.question != nil {
            WatchQuestionEntry(message: message, style: store.local.questionStyle, open: { presentation = .questionSheet },
                               answer: { store.answer($0, toQuestion: message.id, in: route.conversation) },
                               settled: { scrollRequest += 1 })
        } else { bubble(message) }
    }

    private func bubble(_ message: WatchMessage) -> some View {
        WatchStableBubble(message: message, speaker: route.title,
                          chat: store.openTarget(bot: route.bot, conversation: route.conversation, isThread: route.isThread),
                          host: richHost) {
            bubbleContent(message)
        }.equatable()
    }

    private func bubbleContent(_ message: WatchMessage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            // No author line: the bubble's side and tint say who wrote it; VoiceOver hears the name.
            // Markdown, tables, code and cards as the watch draws them (WatchRichView); what it can't is "Open on iPhone".
            WatchRichView(model: richModels.model(for: message, speaker: message.isUser ? "You" : route.title,
                                                  chat: store.openTarget(bot: route.bot, conversation: route.conversation, isThread: route.isThread)),
                          host: richHost)
                .equatable()
            ForEach(message.attachments, id: \.self) { attachment in
                switch attachment {
                case .image(let name):
                    Button { phoneHint = true } label: {
                        Image("TrailPreview").resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 10))
                    }.buttonStyle(.plain).accessibilityLabel(name)
                case .file(let name):
                    Label(name, systemImage: "doc").font(.caption2).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let thread = message.threadID {
                Button {
                    open(.init(bot: route.bot, conversation: thread, title: route.title, isThread: true))
                } label: {
                    Text("Thread · \(message.replies) replies").font(.caption2).frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.small)
                .accessibilityIdentifier("watch.thread")
            }
        }
        .buttonBorderShape(.capsule)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .watchChatBack(tint: message.isUser ? WatchPalette.strong.opacity(0.8) : nil, radius: 14)
        .padding(message.isUser ? .leading : .trailing, 12)
    }

    /// Keyboard (opens the system text input at once) in the leading corner, the bot's face in the centre, the
    /// microphone in the trailing corner. The system bottom bar places them inside the display's rounded corners.
    @ViewBuilder private var composer: some View {
        if dictation.phase.showsComposer {
            TextFieldLink(prompt: Text("Message")) {
                corner("keyboard")
            } onSubmit: { text in
                crownKeeper.textInputPresented = false
                sendTyped(text)
            }
            .buttonStyle(WatchInputLinkStyle { textInputOpened() }).disabled(inputDisabled)
            .offset(side(-1)).allowsHitTesting(!barsOut)
            .accessibilityLabel("Write").accessibilityIdentifier("watch.write")
        } else {
            Button { dictation.cancel() } label: { corner("xmark") }
                .buttonStyle(.plain)
                .offset(side(-1)).allowsHitTesting(!barsOut)
                .accessibilityLabel("Cancel dictation").accessibilityIdentifier("watch.dictation.cancel")
        }
        Button { botMenu = true } label: {
            // The portrait sits inside a glass circle as big as the side buttons (Liquid Glass, like theirs). The flight
            // lands on the portrait; the glass comes up after it, so nothing flies with a ring it hasn't earned yet.
            ZStack {
                Color.clear.frame(width: face, height: face)
                    .glassEffect(.regular.interactive(), in: Circle())
                    .opacity(stage.holdsFace ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: stage.holdsFace)
                    .accessibilityHidden(true)
                WatchAvatarView(bot: bot, name: route.title, size: face - 2 * Self.facePadding)
                    .barPart(.face, reporting, lift: barLift)
                    .opacity(stage.holdsFace ? 0 : 1)
                    .transaction(value: stage.holdsFace) { $0.animation = nil }
            }
            .frame(width: face, height: face)
            .contentShape(Circle().inset(by: -6))
        }
            .buttonStyle(.plain)
            .allowsHitTesting(!barsOut)
            .accessibilityLabel("\(route.title) menu").accessibilityIdentifier("watch.chat.avatar")
        if dictation.phase.showsComposer && store.dictation == .device {
            // Apple Watch dictation: the system's text input, which offers the microphone.
            TextFieldLink(prompt: Text("Dictate")) {
                corner("mic.fill")
            } onSubmit: { text in
                crownKeeper.textInputPresented = false
                sendTyped(text)
            }
            .buttonStyle(WatchInputLinkStyle { textInputOpened() }).disabled(inputDisabled)
            .offset(side(1)).allowsHitTesting(!barsOut)
            .accessibilityLabel("Dictate message").accessibilityIdentifier("watch.dictate")
        } else if dictation.phase.showsComposer {
            // Hermes dictation: the watch records, Hermes transcribes, the words go as a message.
            Button { startDictation() } label: { corner("mic.fill") }
                .buttonStyle(.plain).disabled(inputDisabled)
                .offset(side(1)).allowsHitTesting(!barsOut)
                .accessibilityLabel("Dictate message").accessibilityIdentifier("watch.dictate")
        } else {
            Button { dictation.finish() } label: { corner("arrow.up", prominent: true) }
                .buttonStyle(.plain)
                .offset(side(1)).allowsHitTesting(!barsOut)
                .overlay { WatchSilenceRing(dictation: dictation, autoSend: store.local.autoSend) }
                .accessibilityLabel("Send dictation")
                .modifier(WatchSilenceValue(dictation: dictation, autoSend: store.local.autoSend))
                .accessibilityIdentifier("watch.dictation.send")
                .disabled(dictation.phase == .transcribing)
        }
    }

    /// Where a corner button waits while the chat is not placed: outside the screen on its own side (-1 left, 1 right).
    private func side(_ direction: CGFloat) -> CGSize {
        CGSize(width: stage.placed ? 0 : direction * (WatchScreen.bounds.width + face), height: 0)
    }
    private var barsOut: Bool { !chrome.barsVisible }
    /// How far the bar slides down while out (none with Reduce Motion: it fades).
    private var barLift: CGFloat { barsOut && !reduceMotion ? WatchScreen.bounds.height + face : 0 }
    /// With Reduce Motion the controls fade instead of sliding.
    private var barFade: Double { barsOut && reduceMotion ? 0 : 1 }

    private func textInputOpened() {
        crownKeeper.textInputPresented = true
        typingOwner = store.voiceOwner(in: route.conversation)
    }

    /// Typed words go to the owner the text input was opened for; until they are in the chat they stay as a bubble.
    private func sendTyped(_ text: String) {
        store.post(text, in: route.conversation, owner: typingOwner)
        requestEnd(explicit: true)
    }

    private func startDictation() {
        let owner = store.voiceOwner(in: route.conversation)
        dictationOwner = owner
        dictation.start(engine: store.dictationEngine(for: route.conversation, autoSend: store.local.autoSend),
                        autoSend: store.local.autoSend, dispatching: { text in
            // The words are the chat's from here: their bubble says how the send goes.
            let id = store.post(text, in: route.conversation, owner: owner)
            requestEnd(explicit: true)
            // A full outbox refuses this entry; keep the dictated draft in review instead of claiming admission.
            return store.unsent(id) != nil
        })
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-WatchVoiceCapSwitch") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                store.selectGateway("demo-second")
            }
        }
        #endif
    }

    private func corner(_ symbol: String, prominent: Bool = false) -> some View {
        WatchCornerIcon(symbol: symbol, prominent: prominent)
    }
    private var inputDisabled: Bool { store.state(in: route.conversation) != .idle }
}

/// The person's words that are not in the chat yet (`WatchOutbox`): a tap tries again, never by itself.
private struct WatchUnsentBubble: View {
    let store: WatchStore
    let message: WatchMessage
    let delivery: WatchDelivery
    let askMoved: (String) -> Void

    private var id: String { String(message.id.dropFirst("unsent-".count)) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 3) {
            Button {
                Task { if await store.retry(id) == .askMoved { askMoved(id) } }
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(message.text).font(.footnote)
                    Text(message.deliveryReason.map { $0.contains("try again") ? $0 : "\($0) Tap to try again." } ?? delivery.line)
                        .font(.caption2).foregroundStyle(.primary.opacity(0.75))
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .watchChatBack(tint: WatchPalette.strong.opacity(0.4), radius: 14)
            }
            .buttonStyle(.plain).disabled(delivery == .sending)
            .accessibilityIdentifier("watch.unsent")
            if delivery != .sending {
                Button("Delete") { store.discard(id) }
                    .buttonStyle(.plain).font(.caption2).foregroundStyle(.secondary)
                    .accessibilityIdentifier("watch.unsent.delete")
            }
        }
        .padding(.leading, 12)
    }
}

/// Freeze the complete bubble, not only its Markdown child, across chrome updates. The glass, attachment and
/// thread layout otherwise rebuilds when the chat's bar animates. Message equality includes attachments/replies;
/// the chat address and speaker fence gateway/route changes. Actions capture the chat's stable State locations.
struct WatchStableBubble<Content: View>: View, Equatable {
    let message: WatchMessage
    let speaker: String
    let chat: WatchOpenTarget
    let host: WatchRichHost
    @ViewBuilder var content: () -> Content

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.speaker == rhs.speaker && lhs.chat == rhs.chat && lhs.host === rhs.host
    }

    var body: some View { content() }
}

/// The transcript's height and how far it is scrolled, for keeping an older page from moving what is on screen.
struct WatchScrollSpot: Equatable {
    var height: CGFloat
    var offset: CGFloat
    var viewport: CGFloat = .infinity
    /// The content is shorter than the screen.
    var fits = false
}

/// What the scroll view reports for the controls: where it is, how far from the end, how tall the content is.
struct WatchScrollSample: Equatable {
    var y: CGFloat
    var remaining: CGFloat
    var contentHeight: CGFloat
    /// The height of what is in view. The bars sliding in as the chat lands resize it for about half a second, and
    /// `y` moves with it (the end stays where it was).
    var viewport: CGFloat = 0

    /// At the top `y` is negative. `remaining` already includes the bottom inset.
    var topInset: CGFloat = 0
    var travel: CGFloat { y + topInset + remaining }
    var progress: Double {
        travel > 0 ? min(1, max(0, Double((y + topInset) / travel))) : 1
    }

    /// Whether `y` moved because the person scrolled, not because the content grew or the view was resized: the
    /// latter read as scrolling back and slid the controls out (and in again) right after the chat opened.
    func isPersonScroll(since old: WatchScrollSample) -> Bool {
        contentHeight == old.contentHeight && viewport == old.viewport
    }
}

/// Direction detection and its flags. A plain class: it changes every frame and must not redraw the chat.
final class ScrollTracker {
    var detector = WatchScrollDirectionDetector(threshold: 8)
    var atBottom = true
    private(set) var phase: ScrollPhase = .idle
    var programmatic: Bool { phase == .animating }
    var touching: Bool { phase != .idle && !programmatic }

    let reading = WatchReadingPosition()
    lazy var indicator = WatchIndicatorState(screenHeight: WatchScreen.bounds.height, scale: WKInterfaceDevice.current().screenScale,
                                             crownOnLeft: WKInterfaceDevice.current().crownOrientation == .left)

    func phaseChanged(_ phase: ScrollPhase) {
        if phase != .idle { reading.cancel() }
        self.phase = phase
        follow.touch(touching)
        if phase == .idle { indicator.rest() }
        else if phase.isScrolling, let sample { indicator.show(sample) }
    }

    func recoverCrown(_ keeper: inout WatchCrownKeeper, owns: Bool) -> Bool {
        phase == .idle && keeper.renewIfLost(owns: owns)
    }

    /// Check at the point of mutation, not when a callback or recovery was scheduled. Never
    /// queue a scroll for later: after a drag its target describes the old position.
    func ifIdle(_ action: () -> Void) {
        guard phase == .idle else { return }
        action()
    }

    /// The person scrolled up to read: what the chat does by itself does not take them back to the end.
    var away = false
    /// Where the transcript is scrolled to (`ScrollPosition.scrollTo(y:)`): a new transcript starts there.
    var offset: CGFloat?
    /// The scroll view's last report, and the wait for a new scroll view to find its place (`settleRenewal`).
    var sample: WatchScrollSample?
    var renewal: Task<Void, Never>?
    /// The end was asked for and is not reached yet: layout changes scroll to it again (`WatchEndFollow`).
    var follow = WatchEndFollow()
    var followEnd: Bool {
        get { follow.asked }
        // Refuse the request itself, not just its immediate scroll. After coasting, a streaming
        // paragraph otherwise arms both layout callbacks to jump to the end on the next line wrap.
        set { if newValue && !away { follow.ask() } else { follow.drop() } }
    }
}

/// Set while an older page is on its way. A plain class: changing it must not redraw the chat.
final class OlderPageHold {
    var waiting = false
    /// The oldest message when the read began: while it is still the first, only the top row changed (spinner, error).
    var firstID: String?
    /// When the next page is asked for (`WatchOlderPaging`).
    var paging = WatchOlderPaging()

    /// When a read returns only hidden rows, the spinner and button occupy the same space
    /// and no geometry callback need arrive. A real prepend still waits for the layout.
    func finishIfUnchanged(first: String?) {
        guard first == firstID else { return }
        waiting = false
        paging.pageEnded()
    }
}

/// A corner button of a bottom bar, as big as the system's toolbar buttons (Back): 34 pt, 30 pt on the narrowest
/// watches. Glass, white symbol; the dictation send button is tinted.
struct WatchCornerIcon: View {
    let symbol: String
    var prominent = false
    static var side: CGFloat { WKInterfaceDevice.current().screenBounds.width < 180 ? 30 : 34 }
    private var size: CGFloat { Self.side }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: prominent ? .bold : .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .glassEffect(prominent ? .regular.tint(WatchPalette.strong).interactive() : .regular.interactive(), in: Circle())
            .contentShape(Circle().inset(by: -6))
    }
}

extension EnvironmentValues {
    /// What a chat draws in glass: its bar, arrow and waiting cards. The repeated rows are plain, so they scroll smoothly.
    @Entry var watchChatMaterials = WatchChatMaterials()
}

/// A message's own button: plain, like the row it is in.
private struct WatchGlassButton: ViewModifier {
    @Environment(\.watchChatMaterials) private var materials

    func body(content: Content) -> some View {
        if materials.usesGlass(.row) { content.buttonStyle(.glass) } else { content.buttonStyle(.bordered) }
    }
}

/// The same shape, padding and text with no live material in ordinary repeated rows.
struct WatchChatBack: ViewModifier {
    @Environment(\.watchChatMaterials) private var materials
    var tint: Color?
    var radius: CGFloat
    var surface: WatchChatMaterials.Surface
    var interactive: Bool

    func body(content: Content) -> some View {
        if materials.usesGlass(surface) {
            content.glassEffect((tint.map { Glass.regular.tint($0) } ?? .regular).interactive(interactive),
                                in: RoundedRectangle(cornerRadius: radius))
        } else {
            content.background(tint ?? Color.white.opacity(0.13), in: RoundedRectangle(cornerRadius: radius))
                // A fixed hairline keeps the old rim/contrast on black without a live glass material or a blur.
                .overlay {
                    RoundedRectangle(cornerRadius: radius)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
        }
    }
}

extension View {
    func watchGlassButton() -> some View { modifier(WatchGlassButton()) }

    func watchChatBack(tint: Color? = nil, radius: CGFloat, surface: WatchChatMaterials.Surface = .row,
                       interactive: Bool = false) -> some View {
        modifier(WatchChatBack(tint: tint, radius: radius, surface: surface, interactive: interactive))
    }
}

/// The bubble of a take in progress: the waveform (or "Transcribing…"). It reads the dictation's levels and countdown,
/// which change ten times a second, in its own body, so the chat view is not drawn again for each reading.
struct WatchDictationBubble: View {
    let dictation: WatchDictation
    let autoSend: Bool
    let reduceMotion: Bool

    var body: some View {
        Group {
            if dictation.phase == .transcribing {
                Text("Transcribing…").font(.footnote)
            } else {
                // What the microphone heard, newest on the right; still while the countdown runs.
                WatchWaveform(levels: dictation.levels, reduceMotion: reduceMotion)
                    .frame(height: 32)
                    .accessibilityLabel(autoSend && dictation.countdown.progress > 0 ? "Sending after silence" : "Listening")
            }
        }
        .padding(12)
        .watchChatBack(tint: WatchPalette.strong, radius: 16, surface: .pendingRequest)
    }
}

/// The Send button's ring. Drawn from the clock, every frame: it fills evenly (not a step per microphone reading) and
/// runs back to empty when speech returns. Not at all with Auto-Send After Silence off. Its own view, so the countdown
/// (it changes with every reading) is read here and not in the chat.
struct WatchSilenceRing: View {
    let dictation: WatchDictation
    let autoSend: Bool

    var body: some View {
        if autoSend {
            TimelineView(.animation(paused: !dictation.phase.isCapturing)) { timeline in
                Circle().trim(from: 0, to: dictation.countdown.progress(at: timeline.date))
                    .stroke(.white, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(-2)
            }
        }
    }
}

/// VoiceOver's value of the Send button (the countdown's percent), read in the modifier's own body for the same reason.
struct WatchSilenceValue: ViewModifier {
    let dictation: WatchDictation
    let autoSend: Bool

    func body(content: Content) -> some View {
        content.accessibilityValue(autoSend ? "Silence countdown \(Int(dictation.countdown.progress * 100)) percent" : "")
    }
}

/// The recording bubble's bars: they react to the microphone's level while there is speech and keep a calm, slow
/// swell travelling across them in quiet (phase from the clock, so it lives the whole take). Reduce Motion: in quiet
/// the bars rest, small and still.
struct WatchWaveform: View {
    let levels: [Double]
    let reduceMotion: Bool

    /// Idle height (0…1) of bar `index` at `time`: low, with a gentle wave drifting across.
    static func idle(index: Int, time: TimeInterval, reduceMotion: Bool) -> Double {
        guard !reduceMotion else { return 0.1 }
        return 0.14 + 0.1 * sin(time * 2.4 - Double(index) * 0.55)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 3) {
                ForEach(Array(levels.enumerated()), id: \.offset) { index, level in
                    let height = max(level, Self.idle(index: index, time: time, reduceMotion: reduceMotion))
                    Capsule().fill(.white).frame(width: 4, height: 5 + 23 * height)
                }
            }
            .animation(.linear(duration: 0.1), value: levels)
        }
        .accessibilityIdentifier("watch.dictation.wave")
    }
}
