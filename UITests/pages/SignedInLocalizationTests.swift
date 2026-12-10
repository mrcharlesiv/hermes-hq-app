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

    @MainActor private func launchSignedIn() throws -> XCUIApplication {
        let account = try FixtureAccount.load()
        try account.control("/__fixture/reset", [:])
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
}
