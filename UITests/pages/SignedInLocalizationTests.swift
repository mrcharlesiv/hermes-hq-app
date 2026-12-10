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

    @MainActor private func launchSignedIn(resetEndpoint: String = "/__fixture/reset") throws -> XCUIApplication {
        let account = try FixtureAccount.load()
        try account.control(resetEndpoint, [:])
        let app = XCUIApplication()
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugNoDrag", "YES",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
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

    @MainActor private func audit(_ id: String, in app: XCUIApplication, children: [String] = []) {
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
            if navigation.buttons.firstMatch.isHittable {
                navigation.buttons.firstMatch.tap()
            } else {
                XCTFail("No back button on \(id)")
            }
        }
    }
}
