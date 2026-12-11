import UIKit
import XCTest

/// Runs against the loopback pages/jobs fixture with the same debug sign-in used by the other gateway UI tests.
final class SignedInLocalizationTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor func testChineseBotsSessionsAndChat() throws {
        let app = try launchSignedIn()
        XCTAssertTrue(app.collectionViews["bots.list"].waitForExistence(timeout: 10))
        shot("01-bots")

        tab("tab-sessions", titled: "会话", in: app)
        XCTAssertTrue(app.collectionViews["sessions.list"].waitForExistence(timeout: 10))
        shot("02-sessions")

        tab("tab-bots", titled: "智能体", in: app)
        let pinned = app.descendants(matching: .any)["bot-tile-default"].firstMatch
        if pinned.waitForExistence(timeout: 3) {
            pinned.tap()
        } else {
            tap("bot-row-default", in: app)
        }
        let composer = app.textViews["composer.text"]
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.label, "发消息")
        shot("03-chat")

        composer.tap()
        composer.typeText("Localization smoke")
        let send = app.buttons["composer.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(send.label, "发送")
        XCTAssertTrue(send.isEnabled)
        composer.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Localization smoke".count))

        tap("composer.plus", in: app)
        let camera = app.buttons["composer.plus.camera"]
        XCTAssertTrue(camera.waitForExistence(timeout: 8))
        XCTAssertEqual(camera.label, "相机")
        XCTAssertEqual(app.buttons["composer.plus.files"].label, "文件")
        XCTAssertEqual(app.buttons["composer.plus.link"].label, "链接…")
        shot("03a-chat-add")
    }

    @MainActor func testChineseJobsAndKanbanEditors() throws {
        let app = try launchSignedIn()
        tab("tab-jobs", titled: "定时任务", in: app)
        XCTAssertTrue(app.collectionViews["jobs.list"].waitForExistence(timeout: 10))
        let addJob = app.buttons["jobs.new"]
        XCTAssertTrue(addJob.waitForExistence(timeout: 8))
        XCTAssertEqual(addJob.label, "新建定时任务")
        shot("04-jobs")
        addJob.tap()
        XCTAssertTrue(app.buttons["job.editor.save"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars.staticTexts["新建定时任务"].firstMatch.exists)
        shot("05-job-editor")
        tap("sheet.close", in: app)

        tab("tab-kanban", titled: "看板", in: app)
        XCTAssertTrue(app.collectionViews["kanban.list"].waitForExistence(timeout: 10))
        let addCard = app.buttons["kanban.new"]
        XCTAssertTrue(addCard.waitForExistence(timeout: 8))
        XCTAssertEqual(addCard.label, "新建待办事项")
        shot("06-kanban")
        addCard.tap()
        XCTAssertTrue(app.buttons["kanban.new.add"].waitForExistence(timeout: 8))
        shot("07-kanban-editor")
    }

    @MainActor func testChineseMoreTasksFilesArtifactsAndSettings() throws {
        let app = try launchSignedIn()
        tab("tab-more", titled: "更多", in: app)
        let tasks = app.cells["more-row-tasks"]
        XCTAssertTrue(tasks.waitForExistence(timeout: 15))
        XCTAssertTrue(tasks.label.contains("待办事项"))
        shot("08-more")
        tasks.tap()

        XCTAssertTrue(app.collectionViews["tasks.list"].waitForExistence(timeout: 10))
        let add = app.buttons["tasks.new"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        XCTAssertEqual(add.label, "新建待办事项")
        shot("09-tasks")
        add.tap()
        XCTAssertTrue(app.buttons["tasks.new.add"].waitForExistence(timeout: 8))
        shot("10-task-editor")
        tap("sheet.close", in: app)
        returnToMore(in: app)

        openMoreRow("files", titled: "文件", in: app)
        XCTAssertTrue(app.tables["more.files"].waitForExistence(timeout: 8))
        shot("11-files")
        returnToMore(in: app)

        openMoreRow("artifacts", titled: "产物", in: app)
        XCTAssertTrue(app.collectionViews["artifacts.list"].waitForExistence(timeout: 8))
        shot("12-artifacts")
        returnToMore(in: app)

        openMoreRow("settings", titled: "设置", in: app)
        XCTAssertTrue(app.buttons["settings.gateway-card"].waitForExistence(timeout: 10))
        if UIDevice.current.userInterfaceIdiom == .phone {
            for (id, label) in [("settings.appearance-row", "外观"), ("settings.chat-row", "聊天"),
                                ("settings.sounds-row", "声音与触感")] {
                let item = app.descendants(matching: .any)[id].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 5), id)
                XCTAssertTrue(item.label.contains(label), item.label)
            }
        }
        shot("13-settings")
    }

    @MainActor private func launchSignedIn(resetEndpoint: String = "/__fixture/reset",
                                          credentialsKey: String = "HQN_UI_CREDENTIALS",
                                          extraArguments: [String] = []) throws -> XCUIApplication {
        let account = try FixtureAccount.load(credentialsKey: credentialsKey)
        try account.control(resetEndpoint, resetEndpoint == "/__seed" ? ["reset": true] : [:])
        let app = XCUIApplication()
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugNoDrag", "YES",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + extraArguments
        app.launchEnvironment = ["HQN_SIGNIN_URL": account.url, "HQN_SIGNIN_USERNAME": account.username,
                                 "HQN_SIGNIN_PASSWORD": account.password]
        app.launch()
        let bots = app.tabButton(id: "tab-bots", label: "智能体")
        XCTAssertTrue(bots.waitForExistence(timeout: 30), "The local gateway authenticates and the app opens.")
        XCTAssertEqual(bots.label, "智能体")
        bots.tap()
        return app
    }

    @MainActor private func tab(_ id: String, titled title: String, in app: XCUIApplication) {
        let item = app.tabButton(id: id, label: title)
        XCTAssertTrue(item.waitForExistence(timeout: 10), id)
        XCTAssertEqual(item.label, title)
        item.tap()
        if id == "tab-more" {
            let list = app.collectionViews["more.list"]
            for _ in 0..<2 where !list.waitForExistence(timeout: 2) { item.tap() }
            XCTAssertTrue(list.exists)
        }
    }

    @MainActor private func tap(_ id: String, in app: XCUIApplication) {
        let item = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), id)
        item.tap()
    }

    @MainActor private func returnToMore(in app: XCUIApplication) {
        let root = app.collectionViews["more.list"]
        if !root.isHittable {
            app.navigationBars.buttons.firstMatch.tap()
            XCTAssertTrue(root.waitForExistence(timeout: 8))
        }
    }

    @MainActor private func openMoreRow(_ id: String, titled title: String, in app: XCUIApplication) {
        let row = app.cells["more-row-\(id)"]
        let list = app.collectionViews.firstMatch
        for _ in 0..<4 where !row.isHittable { list.swipeDown(velocity: .slow) }
        for _ in 0..<6 where !row.isHittable { list.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.waitForExistence(timeout: 5), id)
        XCTAssertTrue(row.label.contains(title), row.label)
        row.tap()
    }

    @MainActor private func shot(_ name: String) {
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = "\(device)-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let directory = ProcessInfo.processInfo.environment["HQN_SHOTS_DIR"] {
            let file = URL(fileURLWithPath: directory).appendingPathComponent("\(device)-\(name).png")
            try? screenshot.pngRepresentation.write(to: file)
        }
    }

    @MainActor func testChineseSettingsAppPages() throws {
        let app = try openSettingsForAudit()
        audit("settings.appearance-row", in: app, children: [
            "settings.theme-row", "settings.chat-bubbles-row", "settings.backgrounds-row", "settings.tab-order", "settings.app-icon",
        ])
        audit("settings.chat-row", in: app, children: ["工具调用"])
        audit("settings.notifications", in: app)
        audit("settings.sounds-row", in: app, children: ["settings.sound"])
        audit("settings.device-access", in: app, children: ["contacts", "location", "reminders", "calendar", "alarms", "photos", "health", "motion", "music", "drafts"].map { "device-access.kind.\($0)" } + ["device-access.recent"])
        audit("settings.proactivity-beta", in: app)
    }

    @MainActor func testChineseSettingsModelAndWorkspace() throws {
        let app = try openSettingsForAudit()
        auditConfig("model", pages: ["main", "context", "fallbacks", "auxiliary", "moa"], in: app, extras: ["settings.tile-model"])
        auditConfig("chat", pages: ["behavior", "attachments"], in: app)
        auditConfig("workspace", pages: ["projects", "shell", "files"], in: app, extras: ["settings.sessions"])
        auditConfig("safety", pages: ["approvals", "privacy", "checkpoints"], in: app)
    }

    @MainActor func testChineseSettingsRuntimeAndVoice() throws {
        let app = try openSettingsForAudit()
        auditConfig("browser", pages: ["profile", "network"], in: app)
        auditConfig("memory", pages: ["persistent", "context"], in: app)
        auditConfig("voice", pages: ["conversation", "transcription", "speech"], in: app, extras: ["settings.phone-calls"])
        auditConfig("advanced", pages: ["runtime", "tools", "terminal", "output", "delegation"], in: app)
    }

    @MainActor func testChineseAboutAndBackupConfirmation() throws {
        let app = try openSettingsForAudit()
        audit("settings.about", in: app, children: ["about.whats-new", "about.licenses", "about.diagnostics"])
        audit("settings.backup-reset", in: app)
    }

    @MainActor func testChineseSettingsAccountsAndAbout() throws {
        let app = try openSettingsForAudit()
        audit("settings.gateway-card", in: app)
        audit("settings.capabilities", in: app)
        audit("settings.vault", in: app, children: ["passwords.provider-keys", "passwords.tool-keys"])
        audit("settings.providers", in: app, children: ["providers.add"])
        audit("settings.keys", in: app)
        audit("settings.billing", in: app)
        audit("settings.about", in: app, children: ["about.whats-new", "about.licenses", "about.diagnostics"])
        audit("settings.backup-reset", in: app)
    }

    @MainActor func testChineseNotificationCopy() throws {
        let app = try openSettingsForAudit()
        tapVisible("settings.notifications", in: app)
        XCTAssertTrue(app.navigationBars.staticTexts["通知"].firstMatch.waitForExistence(timeout: 8))
        let approval = app.staticTexts["有命令等待你批准或拒绝。"].firstMatch
        XCTAssertTrue(approval.waitForExistence(timeout: 6))
        shot("notifications-types-and-explanations")
        tapVisible("notifications.previews", in: app, activate: false)
        shot("notifications-preview-and-footer")
    }

    @MainActor func testChineseProactivitySubpages() throws {
        let app = try openSettingsForAudit()
        tapVisible("settings.proactivity-beta", in: app)
        let morning = app.buttons["proactivity.morning-row"]
        XCTAssertTrue(morning.waitForExistence(timeout: 15))
        shot("proactivity-overview")
        for (page, copy) in [("morning", "时间安排"), ("midday", "时间安排"), ("quiet-hours", "免打扰时段"),
                             ("behavior", "模式"), ("delivery", "发送位置"), ("sources", "信息来源"), ("guidance", "关注")] {
            audit("proactivity.\(page)-row", in: app, expectedCopy: copy)
        }
    }

    @MainActor func testChineseBotAndSessionMenus() throws {
        let app = try launchSignedIn(resetEndpoint: "/__settings/reset")
        let bot = app.cells["bot-row-ivy"]
        XCTAssertTrue(bot.waitForExistence(timeout: 12))
        bot.press(forDuration: 1)
        tapMenuItem("更多", in: app)
        XCTAssertTrue(app.buttons["编辑智能体"].firstMatch.waitForExistence(timeout: 6))
        shot("bot-more")
        tapMenuItem("编辑智能体", in: app)
        XCTAssertTrue(app.buttons["edit-bot.save"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.navigationBars["编辑智能体"].firstMatch.exists)
        shot("bot-more-edit")
        app.navigationBars["编辑智能体"].buttons.firstMatch.tap()
        if app.buttons["bot-info.close"].firstMatch.isHittable { app.buttons["bot-info.close"].firstMatch.tap() }

        XCTAssertTrue(bot.waitForExistence(timeout: 8))
        bot.press(forDuration: 1)
        tapMenuItem("更多", in: app)
        tapMenuItem("移动到分组", in: app)
        shot("bot-more-move")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()

        tab("tab-sessions", titled: "会话", in: app)
        let session = app.cells["session-row-20260929_120000_aabbcc06"].firstMatch
        for _ in 0..<5 where !session.isHittable { app.collectionViews["sessions.list"].swipeUp(velocity: .slow) }
        XCTAssertTrue(session.isHittable)
        session.press(forDuration: 1)
        tapMenuItem("更多", in: app)
        XCTAssertTrue(app.buttons["导出聊天"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["复制聊天 ID"].firstMatch.exists)
        shot("session-more")
    }

    @MainActor func testChineseArtifactFiltersAndSearch() throws {
        let app = try launchSignedIn(credentialsKey: "HQN_UI_PAGES_CREDENTIALS")
        if app.tabButton(id: "tab-artifacts", label: "产物").exists {
            tab("tab-artifacts", titled: "产物", in: app)
        } else {
            tab("tab-more", titled: "更多", in: app)
            openMoreRow("artifacts", titled: "产物", in: app)
        }
        let list = app.collectionViews["artifacts.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let filters = app.segmentedControls["artifacts.filter"]
        for name in ["图片", "文件", "链接", "全部"] {
            let filter = filters.buttons[name]
            XCTAssertTrue(filter.waitForExistence(timeout: 5))
            filter.tap()
            shot("artifacts-filter-\(name)")
        }
        let sample = list.cells["artifact-row-summary.md"]
        for _ in 0..<6 where !sample.isHittable { list.swipeUp(velocity: .slow) }
        XCTAssertTrue(sample.isHittable)
        sample.tap()
        XCTAssertTrue(app.textViews["artifact.text.body"].waitForExistence(timeout: 8))
        let modes = app.segmentedControls["artifact.text.mode"]
        XCTAssertTrue(modes.buttons["预览"].firstMatch.exists)
        let source = modes.buttons["源文本"].firstMatch
        XCTAssertTrue(source.exists)
        source.tap()
        shot("artifact-source")
        app.navigationBars.buttons.firstMatch.tap()

        tap("artifacts.search", in: app)
        let search = app.searchFields["artifacts.search.field"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 6))
        XCTAssertEqual(search.placeholderValue, "搜索产物")
        search.tap()
        search.typeText("zznomatchingartifact")
        XCTAssertTrue(app.staticTexts["没有与“zznomatchingartifact”匹配的结果"].firstMatch.waitForExistence(timeout: 6))
        shot("artifacts-no-results")
    }

    @MainActor func testChinesePluginUpdate() throws {
        let app = try launchSignedIn(resetEndpoint: "/__seed", credentialsKey: "HQN_UI_PLUGIN_CREDENTIALS")
        tab("tab-more", titled: "更多", in: app)
        openMoreRow("capabilities", titled: "能力", in: app)
        tap("capabilities.row.plugins", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["plugin-row-web-clipper"].firstMatch.waitForExistence(timeout: 10))
        shot("plugins-list")
        app.navigationBars.buttons.firstMatch.tap()
        app.navigationBars.buttons.firstMatch.tap()
        openMoreRow("settings", titled: "设置", in: app)
        let row = app.buttons["settings.plugin-update"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 12))
        XCTAssertTrue(row.label.contains("有可用的插件更新"))
        XCTAssertTrue(app.staticTexts["Web Clipper有新版本。"].firstMatch.exists)
        shot("plugin-update-settings")
        row.tap()
        XCTAssertTrue(app.buttons["addon-update.go"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["要更新Web Clipper吗？"].firstMatch.exists)
        XCTAssertTrue(app.navigationBars["更新插件"].firstMatch.exists)
        XCTAssertEqual(app.buttons["addon-update.go"].firstMatch.label, "更新")
        XCTAssertTrue(app.staticTexts["安装更新"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["更新内容"].firstMatch.exists)
        shot("plugin-update-confirmation")
        tap("addon-update.close", in: app)
    }

    @MainActor func testChineseFavoritesAndConnectors() throws {
        let app = try launchSignedIn(resetEndpoint: "/__seed", credentialsKey: "HQN_UI_PLUGIN_CREDENTIALS",
                                     extraArguments: ["-HQDebugResetQuickActions", "YES", "-HQDebugResetConnectApps", "YES"])
        tab("tab-more", titled: "更多", in: app)
        openMoreRow("quick-actions", titled: "收藏", in: app)
        XCTAssertTrue(app.collectionViews["quick-actions.grid"].waitForExistence(timeout: 8))
        shot("favorites")
        tap("quick-actions.add", in: app)
        XCTAssertTrue(app.buttons["favorites.gallery.create-custom-tile"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["实时卡片"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["初始布局"].firstMatch.exists)
        shot("favorites-gallery")
        app.navigationBars.buttons.firstMatch.tap()
        returnToMore(in: app)

        openMoreRow("composio", titled: "Composio", in: app)
        let key = app.secureTextFields["connect-apps.key"]
        XCTAssertTrue(key.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["connect-apps.continue"].firstMatch.label, "继续")
        shot("composio-setup")
        returnToMore(in: app)

        openMoreRow("capabilities", titled: "能力", in: app)
        tap("capabilities.row.plugins", in: app)
        tap("plugin-row-web-clipper", in: app)
        XCTAssertTrue(app.descendants(matching: .any)["plugin-page"].firstMatch.waitForExistence(timeout: 10))
        shot("installed-plugin-detail")
    }

    @MainActor func testChineseBuiltInJobTemplates() throws {
        let app = try launchSignedIn()
        tab("tab-jobs", titled: "定时任务", in: app)
        let list = app.collectionViews["jobs.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let template = list.staticTexts["早间简报"]
        for _ in 0..<8 where !template.isHittable { list.swipeUp(velocity: .slow) }
        XCTAssertTrue(template.isHittable)
        shot("job-template-list-copy")
        template.tap()
        XCTAssertTrue(app.buttons["job.editor.save"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["早间简报"].firstMatch.exists)
        shot("job-template-editor-copy")
    }

    @MainActor func testChineseScreenshotMenusAndNewBot() throws {
        let app = try launchSignedIn(resetEndpoint: "/__settings/reset")
        tap("bots.compose", in: app)
        tapMenuItem("新建智能体", in: app)
        XCTAssertTrue(app.navigationBars["新建智能体"].waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["new-bot.create"].label, "创建")
        XCTAssertTrue(app.staticTexts["可用小写字母、数字和连字符。空格会转换为连字符。"].exists)
        shot("new-bot-copy")
        app.navigationBars["新建智能体"].buttons.firstMatch.tap()

        tab("tab-sessions", titled: "会话", in: app)
        tap("sessions.filter", in: app)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "排序方式")).firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "分组方式")).firstMatch.exists)
        shot("sessions-filter-copy")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.65)).tap()

        let chat = app.cells["session-row-20260929_120000_aabbcc06"].firstMatch
        XCTAssertTrue(chat.waitForExistence(timeout: 10))
        chat.tap()
        tap("chat.more", in: app)
        XCTAssertTrue(app.buttons["chat.more.prompts"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["chat.more.prompts"].label.contains("提示词"))
        shot("chat-conditional-actions-copy")

        let settings = try openSettingsForAudit()
        tapVisible("settings.chat-row", in: settings)
        for (id, label) in [
            ("settings.intro-splash", "空白聊天显示问候语"),
            ("settings.composer-style", "消息输入栏"),
            ("settings.open-links-in", "链接打开方式"),
            ("settings.send-while-busy", "回复期间发送消息"),
        ] {
            tapVisible(id, in: settings, activate: false)
            XCTAssertTrue(settings.descendants(matching: .any)[id].firstMatch.label.contains(label))
        }
        shot("chat-settings-copy")

    }

    @MainActor func testChineseChatActionsAndNewChat() throws {
        let app = try launchSignedIn(resetEndpoint: "/__settings/reset")
        tab("tab-sessions", titled: "会话", in: app)
        tap("sessions.compose", in: app)
        XCTAssertTrue(app.navigationBars["新建聊天"].firstMatch.waitForExistence(timeout: 8))
        shot("session-new-chat-form")
        app.navigationBars["新建聊天"].buttons.firstMatch.tap()

        let chat = app.cells["session-row-20260929_120000_aabbcc06"].firstMatch
        for _ in 0..<5 where !chat.isHittable { app.collectionViews["sessions.list"].swipeUp(velocity: .slow) }
        XCTAssertTrue(chat.isHittable)
        chat.tap()
        tap("chat.more", in: app)
        XCTAssertTrue(app.buttons["chat.more.newChat"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["chat.more.newChat"].firstMatch.label, "新建聊天")
        shot("chat-actions")
        tapMenuItem("更多", in: app)
        XCTAssertTrue(app.buttons["chat.more.files"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons["chat.more.files"].firstMatch.label, "文件")
        shot("chat-actions-more")
    }

    @MainActor private func tapMenuItem(_ title: String, in app: XCUIApplication) {
        let item = app.buttons.matching(NSPredicate(format: "label == %@ AND identifier != %@", title, "tab-more")).firstMatch
        if item.waitForExistence(timeout: 4) {
            item.tap()
        } else {
            tap(title, in: app)
        }
    }

    @MainActor private func tapVisible(_ id: String, in app: XCUIApplication, activate: Bool = true) {
        let row = app.descendants(matching: .any)[id].firstMatch
        for _ in 0..<8 where !row.isHittable { app.swipeUp(velocity: .slow) }
        for _ in 0..<6 where !row.isHittable { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(row.isHittable, id)
        if activate { row.tap() }
    }

    @MainActor private func openSettingsForAudit() throws -> XCUIApplication {
        let app = try launchSignedIn(resetEndpoint: "/__settings/reset")
        continueAfterFailure = true
        tab("tab-more", titled: "更多", in: app)
        openMoreRow("settings", titled: "设置", in: app)
        XCTAssertTrue(app.buttons["settings.gateway-card"].waitForExistence(timeout: 10))
        return app
    }

    @MainActor private func auditConfig(_ section: String, pages: [String], in app: XCUIApplication, extras: [String] = []) {
        audit("settings.config.\(section)", in: app, children: pages.map { "config-page.\(section).\($0)" } + extras)
    }

    @MainActor private func audit(_ id: String, in app: XCUIApplication, children: [String] = [], expectedCopy: String? = nil) {
        XCTContext.runActivity(named: id) { activity in
            let exact = app.buttons[id]
            let row = exact.exists || id.contains(".") ? exact.firstMatch
                : app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", id)).firstMatch
            let before = app.navigationBars.firstMatch.identifier
            for _ in 0..<8 where !row.exists || !row.isHittable { app.swipeUp(velocity: .slow) }
            for _ in 0..<6 where !row.exists || !row.isHittable { app.swipeDown(velocity: .slow) }
            guard row.exists, row.isHittable else {
                XCTFail("Could not reach settings row \(id) on \(before)")
                return
            }
            row.tap()
            if id == "about.whats-new" {
                let close = app.buttons["whats-new.close"]
                guard close.waitForExistence(timeout: 8) else {
                    XCTFail("What’s New sheet did not open")
                    return
                }
                shot(id)
                close.tap()
                return
            }
            let navigation = app.navigationBars.firstMatch
            let changed = NSPredicate(format: "identifier != %@", before)
            func didNavigate(timeout: TimeInterval) -> Bool {
                XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: changed, object: navigation)], timeout: timeout) == .completed
            }
            if !didNavigate(timeout: 3), row.exists, row.isHittable {
                row.tap()
            }
            guard didNavigate(timeout: 5) else {
                XCTFail("Settings row \(id) did not navigate from \(before)")
                return
            }
            let title = navigation.identifier
            XCTAssertNotNil(title.range(of: "\\p{Han}", options: .regularExpression), "\(id) opened with English title: \(title)")
            if let expectedCopy {
                let copy = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", expectedCopy)).firstMatch
                XCTAssertTrue(copy.waitForExistence(timeout: 4), "\(id) should show \(expectedCopy)")
            }
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = id
            screenshot.lifetime = .keepAlways
            activity.add(screenshot)
            let transcript = XCTAttachment(string: app.debugDescription)
            transcript.name = "\(id)-visible-copy"
            transcript.lifetime = .keepAlways
            activity.add(transcript)
            for child in children { audit(child, in: app) }
            if id == "config-page.chat.attachments" {
                audit("settings.attachment-limit", in: app)
            }
            if id == "settings.backup-reset" {
                let reset = app.buttons["settings.reset"]
                if reset.exists, reset.isHittable {
                    reset.tap()
                    let confirmation = app.alerts["要将所有设置恢复为默认值吗？"]
                    XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
                    let cancel = confirmation.buttons["取消"]
                    XCTAssertTrue(cancel.exists, "The reset confirmation has a localized cancel action")
                    shot("settings-backup-reset-confirmation")
                    if cancel.exists { cancel.tap() }
                } else {
                    XCTFail("Reset button was missing on Backup & Reset")
                }
            }
            if id == "config-page.model.main" {
                audit("main-model.model", in: app)
                audit("main-model.reasoning", in: app)
            }
            let returned = NSPredicate(format: "identifier == %@", before)
            func didReturn(timeout: TimeInterval) -> Bool {
                XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: returned, object: navigation)], timeout: timeout) == .completed
            }
            for _ in 0..<2 {
                if navigation.identifier == before { return }
                let back = navigation.buttons["BackButton"].firstMatch
                let button = back.exists ? back : navigation.buttons.firstMatch
                if button.isHittable { button.tap() }
                if didReturn(timeout: 3) { return }
            }
            XCTFail("Could not return from \(id) to \(before)")
        }
    }
}
