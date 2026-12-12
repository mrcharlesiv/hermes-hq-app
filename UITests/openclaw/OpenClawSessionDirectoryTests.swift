import XCTest

/// Run with TEST_RUNNER_HQN_OC_URL pointed at openclaw-gateway.py --pages --organized.
final class OpenClawSessionDirectoryTests: XCTestCase {
    @MainActor private func launch(_ page: String) throws -> XCUIApplication {
        let env = ProcessInfo.processInfo.environment
        guard let url = env["HQN_OC_URL"], let host = URL(string: url)?.host,
              ["localhost", "127.0.0.1", "::1"].contains(host) else { throw XCTSkip("Requires the local organized fixture") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["HQN_SIGNIN_URL"] = url
        app.launchEnvironment["HQN_SIGNIN_OPENCLAW_TOKEN"] = "demo-token-123"
        app.launchArguments = [
            "-HQDebugResetAccounts", "YES", "-HQDebugResetTheme", "YES", "-HQDebugThemeSide", "openclaw",
            "-HQDebugDesktopLook", "YES", "-HQDebugOpenClawPage", page, "-HQDebugNoSwipePeek", "YES",
            "-dispatch.notifications.asked", "YES"
        ]
        app.launch()
        return app
    }

    @MainActor func testNativeCommandChoicesAndSideChat() throws {
        let app = try launch("chat")
        let composer = app.textViews["composer.text"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 30))
        composer.tap()
        composer.typeText("/thi")
        let think = app.descendants(matching: .any).matching(identifier: "drawer.row./think").firstMatch
        XCTAssertTrue(think.waitForExistence(timeout: 10))
        think.tap()
        let high = app.descendants(matching: .any).matching(identifier: "drawer.row.high").firstMatch
        XCTAssertTrue(high.waitForExistence(timeout: 6))
        high.tap()
        XCTAssertEqual((composer.value as? String)?.trimmingCharacters(in: .whitespaces), "/think high")
        app.buttons["chat.more"].firstMatch.tap()
        let side = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "chat.more.sideChat", "Side Chat")).firstMatch
        XCTAssertTrue(side.waitForExistence(timeout: 6))
        side.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "openclaw.side-chat.draft").firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testUsageRangeAndChart() throws {
        let app = try launch("usage")
        let filters = app.buttons["openclaw.usage.filters"].firstMatch
        XCTAssertTrue(filters.waitForExistence(timeout: 30))
        let cost = app.buttons.matching(NSPredicate(format: "label == 'Cost'")).firstMatch
        XCTAssertTrue(cost.waitForExistence(timeout: 5))
        XCTAssertTrue(cost.isHittable, "The chart controls should be visible without scrolling")
        cost.tap()
        let daily = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Daily cost'")).firstMatch
        XCTAssertTrue(daily.waitForExistence(timeout: 5))
        filters.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "openclaw.usage.start").firstMatch.waitForExistence(timeout: 5))
        filters.tap()
        XCTAssertTrue(cost.isHittable)
    }

    @MainActor func testMoreAndJobsNavigation() throws {
        let app = try launch("more-root")
        let settings = app.cells["more-row-settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        XCTAssertTrue(app.cells["more-row-gateway"].firstMatch.exists)
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 8))
        app.navigationBars["Settings"].buttons.firstMatch.tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        app.tabButton(id: "tab-jobs", label: "Jobs").tap()
        XCTAssertTrue(app.navigationBars["Jobs"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["jobs.new"].firstMatch.isHittable)
    }

    @MainActor func testManageFromChats() throws {
        let app = try launch("chats")
        let filter = app.buttons["sessions.filter"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 30))
        filter.tap()
        let manage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Manage Sessions")).firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 6))
        manage.tap()

        let row = app.buttons["openclaw.manage.session.agent:otto:hq-release"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let thinking = app.buttons["openclaw.manage.option.thinkingLevel"].firstMatch
        XCTAssertTrue(thinking.waitForExistence(timeout: 6))
        if !thinking.isHittable { app.swipeUp() }
        thinking.tap()
        let high = app.buttons["High"].firstMatch
        XCTAssertTrue(high.waitForExistence(timeout: 4))
        high.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "High"), object: thinking)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        if !app.buttons["Session Tools"].firstMatch.isHittable { app.swipeDown() }
        app.buttons["Session Tools"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Session Tools"].waitForExistence(timeout: 6))
        app.navigationBars["Session Tools"].buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Session"].waitForExistence(timeout: 6))
        app.navigationBars["Session"].buttons.firstMatch.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        // The Chats view behind the sheet also has an Archived control.
        let archived = app.buttons.matching(NSPredicate(format: "label == 'Archived' AND identifier != 'sessions.side.archived'")).firstMatch
        if !archived.isHittable { row.swipeDown() }
        archived.tap()
        XCTAssertTrue(app.buttons["openclaw.manage.session.agent:otto:hq-old-trip"].waitForExistence(timeout: 6))
        XCTAssertFalse(row.exists)
    }
}
