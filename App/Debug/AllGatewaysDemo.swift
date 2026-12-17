// [all-gateways] DEBUG demo harness (`-HQDemoAllGateways`): runs the REAL `AppModel`, `MultiGatewayPool`,
// `BotsViewController`, `MacSidebar`, `MacWorkspaceBar`, `GatewayTitleSwitcher`, `MacOpenQuickly`, and
// `NotificationHub` against 3 in-memory stand-in gateways (Mac Studio, sleeping Cloud, OpenClaw Lab) without
// touching Keychain or real accounts. Optional `-HQDemoAllGatewaysSnap <dir>` saves live window PNGs and exits.

#if DEBUG
import Foundation
import Synchronization
import UIKit

@MainActor enum AllGatewaysDemo {
    /// Holds the active demo `AppModel` for the lifetime of the launch.
    private static var activeModel: AppModel?

    static func install(in window: UIWindow, openInitialChat: Bool = true, mergedSessions: Bool = false) -> MainTabController {
        var vault = AccountVault(
            service: "hqn.demo.allgateways.\(UUID().uuidString)",
            signedOutKey: "hqn.demo.allgateways.signedOut.\(UUID().uuidString)"
        )
        #if targetEnvironment(macCatalyst)
        // [all-gateways] An unsigned Mac build has no Keychain: without this a cross-gateway open can't save the switch
        // and the tour's hop never happens.
        vault.memoryOnly = true
        #endif
        let store = AccountStore(vault: vault)

        let studioStored = StoredAccount(
            url: "https://studio.example.com",
            username: "demo",
            cookies: [SavedCookie(name: "session", value: "demo-studio", domain: "studio.example.com", secure: true)],
            label: ProcessInfo.processInfo.arguments.contains("-HQDemoChatsUnder") ? "Gateway A" : "Mac Studio",
            engine: .hermes
        )
        let homeStored = StoredAccount(
            url: "https://home.example.com",
            username: "demo",
            cookies: [SavedCookie(name: "session", value: "demo-home", domain: "home.example.com", secure: true)],
            label: ProcessInfo.processInfo.arguments.contains("-HQDemoChatsUnder") ? "Gateway B" : "Home Server",
            engine: .hermes
        )
        let cloudStored = StoredAccount(
            url: "https://demo.agents.nousresearch.com",
            username: "demo",
            cookies: [SavedCookie(name: "session", value: "demo-cloud", domain: "demo.agents.nousresearch.com", secure: true)],
            label: "Cloud",
            engine: .hermes
        )
        var openClawStored = StoredAccount(
            url: "https://lab.example.com",
            username: "demo",
            cookies: nil,
            label: "OpenClaw Lab",
            engine: .openclaw
        )
        openClawStored.openclaw = OpenClawCredentials(
            token: "demo-openclaw",
            devicePrivateKey: Data(repeating: 1, count: 32),
            clientId: "openclaw-demo"
        )

        try? store.save(studioStored)
        try? store.save(homeStored)
        try? store.save(cloudStored)
        try? store.save(openClawStored)

        let studioAccount = studioStored.gatewayAccount!
        let homeAccount = homeStored.gatewayAccount!
        let cloudAccount = cloudStored.gatewayAccount!
        _ = try? store.select(studioAccount)

        // Reset clean demo ordering & fold state and turn All Gateways Together ON (Hermes gateways only).
        GatewayGroupPrefs.order = [studioAccount.id, cloudAccount.id, homeAccount.id]
        for id in [studioAccount.id, cloudAccount.id, homeAccount.id] {
            GatewayGroupPrefs.setCollapsed(id, false)
        }
        AllGatewaysMode.isOn = !UserDefaults.standard.bool(forKey: "HQDemoSingleGateway")
        BotsView.chatsUnder = BotChatsChoice(mode: .pinned, count: 2)
        // [all-gateways] Tasks and Files as places in the shared layout (D5), for the tour's selector shots; marked as
        // started so the first focus doesn't replace it with the gateway in use's.
        UserDefaults.standard.set(true, forKey: SidebarLayout.unifiedSeededKey)
        var shared = TabOrder.defaultTabs.filter { $0 != .page("tasks") && $0 != .page("files") }
        shared.insert(contentsOf: [.page("tasks"), .page("files")], at: min(1, shared.count))
        TabOrder.set(shared, for: SidebarLayout.unifiedId)

        // Mark the Cloud gateway as sleeping so we demonstrate the no-auto-wake guardrail with cached bots.
        CloudSleepTracker.shared.reset()
        if !mergedSessions && !UserDefaults.standard.bool(forKey: "HQDemoMergedSessions") {
            CloudSleepTracker.shared.markSleeping(cloudAccount.baseURL)
        }

        let now = Date().timeIntervalSince1970
        let fixtures: [String: DemoGatewayFixture] = [
            studioAccount.id: DemoGatewayFixture(
                account: studioAccount,
                profiles: [
                    makeProfile(
                        name: "default", displayName: "Hermes", role: "General assistant",
                        pinned: true, sessionId: "studio-default-s1",
                        preview: "Ready when you are — all 3 gateways are visible together.",
                        lastActive: now - 45, messageCount: 4
                    ),
                    makeProfile(
                        name: "otto", displayName: "Otto", role: "Code & ops",
                        pinned: true, sessionId: "studio-otto-s1",
                        preview: "Unit tests passed (50/50) on Mac Catalyst & iOS.",
                        lastActive: now - 180, messageCount: 6
                    ),
                    makeProfile(
                        name: "herald", displayName: "Herald", role: "Docs & release notes",
                        pinned: false, sessionId: "studio-herald-s1",
                        preview: "Drafted the release checklist for this build.",
                        lastActive: now - 900, messageCount: 2
                    ),
                ],
                activeProfiles: ["otto"],
                transcripts: [
                    "studio-default-s1": [
                        ("user", "Show me how All Gateways Together works."),
                        ("assistant", "Mac Studio is focused as Primary. Cloud stays sleeping until you tap Wake or open one of its bots, and OpenClaw Lab stays live in MultiGatewayPool."),
                    ],
                    "studio-otto-s1": [
                        ("user", "Run the multi-gateway unit test suite."),
                        ("assistant", "All 50 tests across Milestones 1–4 passed with zero warnings on both iOS Simulator and Mac Catalyst."),
                    ],
                    "studio-herald-s1": [
                        ("user", "Summarize the All Gateways toggle."),
                        ("assistant", "It lives in Settings → Gateways and the Gateway Switcher menu. Turning it off tears down secondary sockets and restores single-gateway mode completely."),
                    ],
                ]
            ),
            cloudAccount.id: DemoGatewayFixture(
                account: cloudAccount,
                profiles: [
                    makeProfile(
                        name: "default", displayName: "Hermes", role: "Cloud assistant",
                        pinned: true, sessionId: "cloud-default-s1",
                        preview: "Cached roster — tap Wake or open to connect live.",
                        lastActive: now - 3600, messageCount: 2
                    ),
                    makeProfile(
                        name: "wren", displayName: "Wren", role: "Research",
                        pinned: false, sessionId: "cloud-wren-s1",
                        preview: "Saved research digest from yesterday afternoon.",
                        lastActive: now - 7200, messageCount: 2
                    ),
                ],
                activeProfiles: [],
                transcripts: [
                    "cloud-default-s1": [
                        ("user", "Are you awake now?"),
                        ("assistant", "Yes! Cloud stayed asleep while idle and woke on demand when you opened this chat."),
                    ],
                    "cloud-wren-s1": [
                        ("user", "Pull up yesterday's research notes."),
                        ("assistant", "Here is the saved digest from Cloud — promoted seamlessly with zero list flicker."),
                    ],
                ]
            ),
            homeAccount.id: DemoGatewayFixture(
                account: homeAccount,
                profiles: [
                    makeProfile(
                        name: "juno", displayName: "Juno", role: "Automation",
                        pinned: false, sessionId: "home-juno-s1",
                        preview: "Overnight check finished — 3 items ready for review.",
                        lastActive: now - 120, messageCount: 3
                    ),
                    makeProfile(
                        name: "ivy", displayName: "Ivy", role: "Triage",
                        pinned: false, sessionId: "home-ivy-s1",
                        preview: "Queue is clear and sensors are green.",
                        lastActive: now - 2400, messageCount: 2
                    ),
                ],
                activeProfiles: [],
                transcripts: [
                    "home-juno-s1": [
                        ("user", "Status report from Home Server?"),
                        ("assistant", "Promoted via MultiGatewayPool without closing Mac Studio's socket, and Tools refreshed to Home Server automatically."),
                    ],
                    "home-ivy-s1": [
                        ("user", "Anything waiting in triage?"),
                        ("assistant", "All clear — nothing urgent right now."),
                    ],
                ]
            ),
        ]

        // Pre-seed disk cache for the sleeping Cloud gateway so its cached bots paint immediately without dialing.
        try? FileManager.default.createDirectory(at: AppModel.listsCacheDirectory, withIntermediateDirectories: true)
        if let cloudFixture = fixtures[cloudAccount.id] {
            let cacheFile = RosterCacheFile(at: now, profiles: cloudFixture.profiles)
            RosterDisk.write(cacheFile, to: RosterDisk.url(AppModel.listsCacheDirectory, RosterDisk.rosterKind, cloudAccount))
        }

        let signIn = SignInService(store: store)
        signIn.debugClientFactory = { (account: GatewayAccount) -> (any GatewayClient)? in
            guard let fixture = fixtures[account.id] else { return nil }
            return DemoMultiGatewayClient(fixture: fixture)
        }

        let model = AppModel(signIn: signIn)
        activeModel = model
        model.activate(studioAccount)
        // [all-gateways] The More pages (Tasks, Files…), as a normal launch's `M2Wiring.install` adds them (the demo
        // returns before it), so they can be places with their gateway selectors.
        MorePages.install()

        let tabs = MainTabController(services: model) { [weak model] chat in
            model?.makeChatScreen(chat) ?? ChatViewController(session: chat)
        }
        window.rootViewController = AppRoot.make(tabs, window: window)
        if let mode = UserDefaults.standard.string(forKey: "HQDebugAppearance") {
            window.overrideUserInterfaceStyle = Theme.shared.style(for: mode == "dark" ? .dark : .light)
        }
        window.makeKeyAndVisible()

        // Open Mac Studio's default Hermes chat on the right pane so the Mac demo opens populated.
        if openInitialChat {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                #if targetEnvironment(macCatalyst)
                if let defaultBot = model.bots.first(where: { $0.id == "default" }) {
                    tabs.sessionsViewController.openChat(model: model.chat(for: defaultBot))
                }
                #endif
            }
        }

        let snapDir = argument("-HQDemoAllGatewaysSnap")
        let postBase = argument("-HQDemoAllGatewaysPost")
        if snapDir != nil || postBase != nil {
            runSnapshotTour(window: window, tabs: tabs, model: model, secondHermesAccount: homeAccount,
                            outputDir: snapDir, postBase: postBase)
        }

        return tabs
    }

    private static func argument(_ flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func makeProfile(name: String, displayName: String, role: String, pinned: Bool,
                                    sessionId: String, preview: String, lastActive: Double, messageCount: Int) -> JSONValue {
        .object([
            "name": .string(name),
            "is_default": .bool(name == "default"),
            "display_name": .string(displayName),
            "description": .string(role),
            "model": .string("claude-sonnet-4-5"),
            "canonical_session": .object([
                "id": .string(sessionId),
                "title": .string(RosterRules.botChatTitle),
                "preview": .string(preview),
                "last_active": .number(lastActive),
                "message_count": .number(Double(messageCount)),
            ]),
            "ui_meta": .object([
                "hermes-bots": .object([
                    "title": .string(displayName),
                    "description": .string(role),
                    "pinned": .bool(ProcessInfo.processInfo.arguments.contains("-HQDemoChatsUnder")
                        ? (sessionId == "studio-default-s1" || name == "juno") : pinned),
                ]),
            ]),
        ])
    }

    private static func shoot(_ window: UIWindow, name: String, dir: URL?, postBase: String?) async {
        let bounds = window.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(window.screen.scale, 2)
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: true)
        }
        guard let png = image.pngData() else { return }
        if let dir {
            try? png.write(to: dir.appendingPathComponent(name), options: .atomic)
        }
        if let postBase, let url = URL(string: "\(postBase)/\(name)") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("image/png", forHTTPHeaderField: "Content-Type")
            _ = try? await URLSession.shared.upload(for: req, from: png)
        }
    }

    #if !targetEnvironment(macCatalyst)
    /// [all-gateways] Opens `button`'s menu as a tap does (the interaction's own presenter, as `ModelPanel.debugOpenMenu`),
    /// leaves `<name>.ready` in `dir` and holds the menu open for a simulator screenshot (menus are drawn outside the
    /// window, so `drawHierarchy` can't take them), then closes it.
    private static func holdMenu(_ button: UIButton, name: String, dir: URL?) async {
        guard let dir, let interaction = button.contextMenuInteraction else { return }
        let sel = NSSelectorFromString("_presentMenuAtLocation:")
        guard let method = class_getInstanceMethod(type(of: interaction), sel) else { return }
        typealias Present = @convention(c) (AnyObject, Selector, CGPoint) -> Void
        unsafeBitCast(method_getImplementation(method), to: Present.self)(interaction, sel, CGPoint(x: button.bounds.midX, y: button.bounds.midY))
        try? await Task.sleep(for: .milliseconds(1200))
        let mark = dir.appendingPathComponent("\(name).ready")
        try? Data().write(to: mark)
        try? await Task.sleep(for: .seconds(6))
        try? FileManager.default.removeItem(at: mark)
        interaction.dismissMenu()
        try? await Task.sleep(for: .milliseconds(600))
    }
    #endif

    /// [all-gateways] D10: the Bots page's shared view settings and the section order, to compare around a focus hop.
    @MainActor private static func viewState(_ model: AppModel) -> String {
        let set = BotsView.shared
        let order = model.unifiedRoster().gateways.map(\.meta.title).joined(separator: ", ")
        return "show \(set.kind.rawValue), activity \(set.activity.rawValue), sort \(set.sort.rawValue), "
            + "group by \(set.groupBy.rawValue), pinned \(set.pinnedLook.rawValue), chats \(set.chatsUnder.stored); "
            + "sections \(order)"
    }

    /// [all-gateways] One view drawn on its own (the sidebar before and after a cross-gateway open).
    /// The page's gateway line: under its title, or [mac] on a place's bar after its own items.
    @MainActor private static func selectorLine(_ root: UIViewController) -> UIView? {
        #if targetEnvironment(macCatalyst)
        if let view = MacPlaceTitle.selector(for: root) { return view }
        #endif
        return root.navigationItem.largeSubtitleView ?? root.navigationItem.subtitleView
    }

    private static func shootView(_ view: UIView, name: String, dir: URL?) async {
        guard let dir, view.bounds.width > 0, view.bounds.height > 0 else { return }
        let format = UIGraphicsImageRendererFormat()
        format.scale = max(view.window?.screen.scale ?? 2, 2)
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: view.bounds.size, format: format).image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
        }
        try? image.pngData()?.write(to: dir.appendingPathComponent(name), options: .atomic)
    }

    #if targetEnvironment(macCatalyst)
    /// The sidebar's "Tools · Gateway" heading's words.
    private static func toolsHeading(_ sidebar: MacSidebar) -> String {
        func find(_ view: UIView) -> String? {
            if let heading = view as? MacSidebarHeading, heading.title.hasPrefix("Tools") { return heading.title }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
        }
        return find(sidebar) ?? "none"
    }
    #endif

    /// [all-gateways] What a page's gateway selector shows: on or off, its line, its menu's items.
    private static func selectorReport(_ page: String, place: UIViewController, tabs: MainTabController) -> String {
        let root = (place as? UINavigationController)?.viewControllers.first ?? place
        guard let selector = tabs.pages?.gatewaySelector(on: root) else { return "\(page): no selector" }
        let lineView = selectorLine(root)
        let line = (lineView as? UIButton)?.configuration?.attributedTitle.map { String($0.characters) } ?? "none"
        let items = selector.pageMenuContent().children.flatMap { ($0 as? UIMenu)?.children ?? [$0] }
            .compactMap { ($0 as? UIAction).map { "\($0.title)\($0.state == .on ? " ✓" : "")" } }
        var bar = ""
        #if targetEnvironment(macCatalyst)
        // Where the line stands on the Mac's bar, and whether it is drawn.
        let item = root.navigationItem
        let lead = (item.leftBarButtonItems ?? []).map { $0 is MacPlaceTitle.SelectorItem ? "selector" : String(describing: type(of: $0)) }
        bar = ", root \(type(of: root)), leading [\(lead.joined(separator: ", "))], title mode \(item.largeTitleDisplayMode.rawValue), "
            + "on screen \(lineView?.window != nil), top \((place as? UINavigationController)?.topViewController === root)"
        #endif
        return "\(page): active \(selector.isActive), menu shown \(selector.isPageSelectorShown), line \"\(line)\", items [\(items.joined(separator: ", "))]"
            + bar
    }

    private static func runSnapshotTour(window: UIWindow, tabs: MainTabController, model: AppModel,
                                        secondHermesAccount: GatewayAccount, outputDir: String?, postBase: String?) {
        let dir = outputDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let dir { try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }

        Task { @MainActor in
            #if targetEnvironment(macCatalyst)
            // 1. All Gateways Together (Mac sidebar + top workspace bar + Hermes chat)
            try? await Task.sleep(for: .milliseconds(1600))
            if ProcessInfo.processInfo.arguments.contains("-HQDemoChatsUnder"), let sidebar = tabs.split?.macSidebar {
                MacSidebar.botsInSidebar = true
                if MacSidebar.isCollapsed { sidebar.toggleCollapsed() }
                if let bots = tabs.controller(for: .bots) { tabs.show(bots) }
                try? await Task.sleep(for: .milliseconds(1200))
                await shoot(window, name: "mac-chats-under.png", dir: dir, postBase: postBase)
                exit(0)
            }
            if let defaultBot = model.bots.first(where: { $0.id == "default" }) {
                tabs.sessionsViewController.openChat(model: model.chat(for: defaultBot))
            }
            try? await Task.sleep(for: .milliseconds(800))
            await shoot(window, name: "mac-01-all-gateways.png", dir: dir, postBase: postBase)

            let firstAccountId = model.account?.id
            // 2. Cross-gateway open: click Juno on Home Server -> zero-teardown promote + cross-gateway workspace tabs + Tools refresh.
            // [all-gateways] Phase 1a: the sidebar is not made again and its bots don't glide (`MacSidebar.debugRebuilds`).
            var report: [String] = []
            let sidebar = tabs.split?.macSidebar
            if let sidebar { await shootView(sidebar, name: "mac-02a-sidebar-before.png", dir: dir) }
            let rebuilds = MacSidebar.debugRebuilds, glides = MacSidebar.debugGlides
            MacSidebar.debugRebuildNotes = []
            let toolsBefore = sidebar.map(toolsHeading) ?? "?"
            let viewBefore = viewState(model)
            model.focusGatewayForUnifiedOpen(accountId: secondHermesAccount.id, from: tabs) {
                if let juno = model.bots.first(where: { $0.id == "juno" }) {
                    tabs.sessionsViewController.openChat(model: model.chat(for: juno))
                }
            }
            try? await Task.sleep(for: .milliseconds(2600))
            if let sidebar { await shootView(sidebar, name: "mac-02b-sidebar-after.png", dir: dir) }
            report.append("cross-gateway open: in use \(model.account?.label ?? "?"), sidebar rebuilds \(MacSidebar.debugRebuilds - rebuilds), "
                          + "glides \(MacSidebar.debugGlides - glides), tools heading \(toolsBefore) -> \(sidebar.map(toolsHeading) ?? "?")")
            let viewAfter = viewState(model)
            report.append("D10 view settings and order unchanged: \(viewBefore == viewAfter) (\(viewAfter))")
            report += MacSidebar.debugRebuildNotes.map { "rebuild: " + $0 }
            await shoot(window, name: "mac-02-cross-gateway.png", dir: dir, postBase: postBase)

            // [all-gateways] 2b. The one-gateway pages keep the gateway switcher in phase 1 (their selector is phase 2): the report says so.
            // The stand-in gateways don't answer the Files probe; the picker is what this shot shows.
            for account in model.signIn.store.accounts { MoreAvailability.set("files", available: true, account: account) }
            for (page, name) in [("tasks", "mac-02c-tasks-selector.png"), ("files", "mac-02d-files-picker.png")] {
                guard let place = tabs.placedTab(tagged: PagesTabs.placeTag(page)) else { report.append("\(page): not a place"); continue }
                if let split = tabs.split { split.switchPlace(to: place) { tabs.show(place) } } else { tabs.show(place) }
                try? await Task.sleep(for: .milliseconds(900))
                await shoot(window, name: name, dir: dir, postBase: postBase)
                report.append(selectorReport(page, place: place, tabs: tabs))
            }

            // [all-gateways] 2f. Phase 1a again with the bots in the sidebar (Settings › Sidebar › Bots in Sidebar) and the
            // sidebar open: back to Herald on Mac Studio. The open chat's row is marked, so the pictures may differ there;
            // the counters say whether the sidebar was made again or its bots glided.
            if let sidebar, let firstAccountId {
                MacSidebar.botsInSidebar = true
                if MacSidebar.isCollapsed { sidebar.toggleCollapsed() }
                try? await Task.sleep(for: .milliseconds(1200))
                await shootView(sidebar, name: "mac-02f-bots-in-sidebar-before.png", dir: dir)
                let rebuilds = MacSidebar.debugRebuilds, glides = MacSidebar.debugGlides
                MacSidebar.debugRebuildNotes = []
                model.focusGatewayForUnifiedOpen(accountId: firstAccountId, from: tabs) {
                    if let herald = model.bots.first(where: { $0.id == "herald" }) {
                        tabs.sessionsViewController.openChat(model: model.chat(for: herald))
                    }
                }
                try? await Task.sleep(for: .milliseconds(2600))
                await shootView(sidebar, name: "mac-02g-bots-in-sidebar-after.png", dir: dir)
                report.append("bots in sidebar, open: cross-gateway open back: in use \(model.account?.label ?? "?"), sidebar rebuilds "
                              + "\(MacSidebar.debugRebuilds - rebuilds), glides \(MacSidebar.debugGlides - glides), "
                              + "tools heading \(toolsHeading(sidebar))")
                report += MacSidebar.debugRebuildNotes.map { "rebuild: " + $0 }
            }
            if let dir {
                try? report.joined(separator: "\n").write(to: dir.appendingPathComponent("mac-report.txt"), atomically: true, encoding: .utf8)
            }
            print("[AllGatewaysDemo] " + report.joined(separator: "\n[AllGatewaysDemo] "))

            // 3. Cross-gateway ⌘K Open Quickly showing bots from all gateways
            if let more = tabs.pages?.more {
                more.loadViewIfNeeded()
                if let search = more.quickSearch, let host = window.rootViewController {
                    MacOpenQuickly.present(from: host, search: search, ownTab: { kind, item in
                        MacOpenQuickly.openOnOwnTab(tabs, kind, item)
                    }, showMore: {})
                    try? await Task.sleep(for: .milliseconds(300))
                    MacOpenQuickly.debugSetQuery("hermes")
                }
            }
            try? await Task.sleep(for: .milliseconds(600))
            await shoot(window, name: "mac-03-open-quickly.png", dir: dir, postBase: postBase)
            window.rootViewController?.dismiss(animated: false)
            try? await Task.sleep(for: .milliseconds(300))

            // 4. Toggle All Gateways OFF -> clean single-gateway mode
            AllGatewaysMode.isOn = false
            try? await Task.sleep(for: .milliseconds(800))
            await shoot(window, name: "mac-04-single-gateway-off.png", dir: dir, postBase: postBase)
            // [all-gateways] Rule 2: no page selector in one gateway mode (Tasks shows nothing, Bots a plain line).
            if let place = tabs.placedTab(tagged: PagesTabs.placeTag("tasks")) {
                if let split = tabs.split { split.switchPlace(to: place) { tabs.show(place) } } else { tabs.show(place) }
                try? await Task.sleep(for: .milliseconds(900))
                await shoot(window, name: "mac-05-single-gateway-tasks.png", dir: dir, postBase: postBase)
                let line = selectorReport("tasks (one gateway mode)", place: place, tabs: tabs)
                print("[AllGatewaysDemo] " + line)
                if let dir, let handle = try? FileHandle(forWritingTo: dir.appendingPathComponent("mac-report.txt")) {
                    handle.seekToEndOfFile()
                    handle.write(Data(("\n" + line + "\n").utf8))
                    try? handle.close()
                }
            }
            exit(0)
            #else
            // 1. iOS unified Bots list (All Gateways Together)
            try? await Task.sleep(for: .milliseconds(1600))
            await shoot(window, name: "ios-01-all-gateways.png", dir: dir, postBase: postBase)

            // [all-gateways] D10: a focus hop to another gateway leaves the page's view settings and its sections alone.
            var report: [String] = []
            let viewBefore = viewState(model), inUseBefore = model.account?.label ?? "?"
            model.focusGatewayForUnifiedOpen(accountId: secondHermesAccount.id, from: tabs) {}
            try? await Task.sleep(for: .milliseconds(1800))
            let viewAfter = viewState(model)
            report.append("D10 focus \(inUseBefore) -> \(model.account?.label ?? "?"): view settings and order unchanged: "
                          + "\(viewBefore == viewAfter) (\(viewAfter))")
            await shoot(window, name: "ios-01d-after-focus.png", dir: dir, postBase: postBase)

            // [all-gateways] 1c. The one-gateway pages keep the gateway switcher in phase 1 (their selector is phase 2).
            for (page, name) in [("tasks", "ios-04-tasks-selector"), ("files", "ios-05-files-picker")] {
                if page == "files" {   // the iPhone's bar has room for three places beside More
                    // The stand-in gateways don't answer the Files probe; the picker is what this shot shows.
                    if let account = model.account { MoreAvailability.set("files", available: true, account: account) }
                    TabOrder.setTabs([.main(.bots), .page("files"), .main(.sessions)], for: SidebarLayout.unifiedId)
                    try? await Task.sleep(for: .milliseconds(800))
                }
                guard let place = tabs.placedTab(tagged: PagesTabs.placeTag(page)) else { report.append("\(page): not a place"); continue }
                tabs.show(place)
                try? await Task.sleep(for: .milliseconds(1200))
                await shoot(window, name: "\(name).png", dir: dir, postBase: postBase)
                report.append(selectorReport(page, place: place, tabs: tabs))
                let root = (place as? UINavigationController)?.viewControllers.first ?? place
                if page == "files", let button = selectorLine(root) as? UIButton {
                    await holdMenu(button, name: "\(name)-menu", dir: dir)
                }
            }
            if let dir {
                try? report.joined(separator: "\n").write(to: dir.appendingPathComponent("ios-report.txt"), atomically: true, encoding: .utf8)
            }
            print("[AllGatewaysDemo] " + report.joined(separator: "\n[AllGatewaysDemo] "))
            tabs.selectedIndex = 0
            try? await Task.sleep(for: .milliseconds(400))

            // 2. Settings → Gateways showing the optional toggle
            SettingsScreens.presentGateways(from: tabs, services: model)
            try? await Task.sleep(for: .milliseconds(1600))
            await shoot(window, name: "ios-02-gateways-settings.png", dir: dir, postBase: postBase)
            tabs.dismiss(animated: false)
            try? await Task.sleep(for: .milliseconds(500))

            // 3. Toggle All Gateways OFF -> clean single-gateway Bots list
            AllGatewaysMode.isOn = false
            try? await Task.sleep(for: .milliseconds(800))
            await shoot(window, name: "ios-03-single-gateway-off.png", dir: dir, postBase: postBase)
            #endif
        }
    }
}

private struct DemoGatewayFixture: Sendable {
    let account: GatewayAccount
    let profiles: [JSONValue]
    let activeProfiles: Set<String>
    let transcripts: [String: [(role: String, text: String)]]
}

private nonisolated final class DemoMultiGatewayClient: GatewayClient, Sendable {
    private struct State: Sendable {
        var connection: ConnectionState = .ready
        var shutDown = false
        var events: [UUID: AsyncStream<GatewayEvent>.Continuation] = [:]
        var states: [UUID: AsyncStream<ConnectionState>.Continuation] = [:]
    }

    let account: GatewayAccount
    private let fixture: DemoGatewayFixture
    private let state = Mutex(State())

    init(fixture: DemoGatewayFixture) {
        self.account = fixture.account
        self.fixture = fixture
    }

    var connectionState: ConnectionState { state.withLock { $0.connection } }
    var isShutDown: Bool { state.withLock { $0.shutDown } }
    var latestReady: JSONValue? { ["heartbeat": true, "change_events": true] }

    func rest(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
        if path.hasSuffix("/sidebar") {
            let profiles = ProcessInfo.processInfo.arguments.contains("-HQDemoMergedSessionsCompact")
                ? Array(fixture.profiles.prefix(1)) : fixture.profiles
            let rows: [JSONValue] = profiles.map { profile in
                let name = profile["name"]?.string ?? "default"
                return ["id": .string("demo-chat-" + name), "profile": .string(name),
                        "title": .string("Plan with " + (profile["display_name"]?.string ?? name)),
                        "source": "desktop", "message_count": 4, "pinned": true,
                        "last_active": .number(Date().timeIntervalSince1970 - 120)]
            }
            return try JSONValue.object(["recents": ["sessions": .array(rows)],
                                         "cron": ["sessions": []], "messaging": ["sessions": []]]).encoded()
        }
        if path.contains("/api/sessions/") && path.hasSuffix("/history") {
            let comps = path.split(separator: "/")
            if let idx = comps.firstIndex(of: "sessions"), idx + 1 < comps.count {
                let sid = String(comps[idx + 1])
                let rows = historyRows(for: sid)
                let obj: [String: Any] = ["messages": rows, "count": rows.count, "has_more": false]
                if let data = try? JSONSerialization.data(withJSONObject: obj) { return data }
            }
        }
        return Data("{}".utf8)
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        switch method {
        case "profiles.list":
            return .object(["profiles": .array(fixture.profiles)])
        case "session.active_list":
            let rows: [JSONValue] = fixture.activeProfiles.map { profile in
                .object([
                    "session_id": .string("rt-\(account.id)-\(profile)"),
                    "profile": .string(profile),
                    "running": .bool(true),
                    "waiting": .bool(false),
                ])
            }
            return .object(["sessions": .array(rows)])
        case "session.list":
            return .object(["sessions": .array([])])
        case "session.resume":
            let sid = params["session_id"]?.string ?? ""
            let profile = params["profile"]?.string ?? "default"
            return .object([
                "session_id": .string("rt-\(sid.isEmpty ? profile : sid)"),
                "stored_session_id": .string(sid),
                "profile": .string(profile),
                "running": .bool(fixture.activeProfiles.contains(profile)),
                "messages": .array(historyJSONValues(for: sid)),
                "info": .object([
                    "model": .string("claude-sonnet-4-5"),
                    "profile": .string(profile),
                ]),
            ])
        case "session.history":
            let sid = params["session_id"]?.string ?? ""
            let msgs = historyJSONValues(for: sid)
            return .object(["count": .number(Double(msgs.count)), "messages": .array(msgs)])
        default:
            return .object([:])
        }
    }

    private func historyRows(for sessionId: String) -> [[String: Any]] {
        let pairs = fixture.transcripts[sessionId] ?? [("assistant", "Connected to \(account.label).")]
        let base = Date().timeIntervalSince1970 - Double(pairs.count * 60)
        return pairs.enumerated().map { idx, item in
            [
                "id": idx + 1,
                "role": item.role,
                "content": item.text,
                "timestamp": base + Double(idx * 45),
            ]
        }
    }

    private func historyJSONValues(for sessionId: String) -> [JSONValue] {
        let pairs = fixture.transcripts[sessionId] ?? [("assistant", "Connected to \(account.label).")]
        let base = Date().timeIntervalSince1970 - Double(pairs.count * 60)
        return pairs.enumerated().map { idx, item in
            .object([
                "id": .number(Double(idx + 1)),
                "role": .string(item.role),
                "content": .string(item.text),
                "timestamp": .number(base + Double(idx * 45)),
            ])
        }
    }

    func events() -> AsyncStream<GatewayEvent> {
        let id = UUID()
        return AsyncStream { continuation in
            state.withLock { $0.events[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.events.removeValue(forKey: id) }
            }
        }
    }

    func connectionStates() -> AsyncStream<ConnectionState> {
        let id = UUID()
        let current = connectionState
        return AsyncStream { continuation in
            state.withLock { $0.states[id] = continuation }
            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.states.removeValue(forKey: id) }
            }
        }
    }

    func appDidBecomeActive() {}
    func appDidEnterBackground() {}
    func setPowerSaving(_ saving: Bool) {}
    func reconnectNow() {}
    func shutdown() {
        let (events, states) = state.withLock { s -> ([AsyncStream<GatewayEvent>.Continuation], [AsyncStream<ConnectionState>.Continuation]) in
            s.shutDown = true
            let e = Array(s.events.values); s.events.removeAll()
            let st = Array(s.states.values); s.states.removeAll()
            return (e, st)
        }
        for c in events { c.finish() }
        for c in states { c.finish() }
    }
}
#endif
