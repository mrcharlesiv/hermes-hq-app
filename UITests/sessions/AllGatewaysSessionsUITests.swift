import XCTest

/// Real UIKit scope menu over the in-memory multi-gateway AppModel, no private accounts or network fixture.
final class AllGatewaysSessionsUITests: XCTestCase {
    @MainActor func testMergedSessionsShowsThreeOwnersAndOwnerQualifiedFilter() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-HQDemoAllGateways", "YES", "-HQDemoMergedSessions", "YES", "-HQDemoMergedSessionsCompact", "YES",
                               "-HQDebugNoDrag", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let sessions = app.tabBars.buttons["tab-sessions"]
        XCTAssertTrue(sessions.waitForExistence(timeout: 20), app.debugDescription)
        sessions.tap()
        let list = app.collectionViews["sessions.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 15), app.debugDescription)
        for identity in ["Hermes · Mac Studio", "Hermes · Cloud", "Juno · Home Server"] {
            XCTAssertTrue(list.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", identity)).firstMatch.waitForExistence(timeout: 15), "Missing subtitle \(identity): \(app.debugDescription)")
        }
        XCTAssertTrue((list.buttons.matching(NSPredicate(format: "label == 'Pinned'")).firstMatch.value as? String)?.contains("3 chats") == true, "Pinned includes its count: \(app.debugDescription)")
        let rows = list.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'session-row-'"))
        XCTAssertEqual(rows.count, 3, app.debugDescription)
        let mergedHeights = rows.allElementsBoundByIndex.map { $0.frame.height }
        for height in mergedHeights {
            XCTAssertEqual(height, 40, accuracy: 0.5, "Pinned rows keep the single-gateway height")
        }
        let merged = XCTAttachment(screenshot: app.screenshot())
        merged.name = "sessions-merged-three-gateways"
        merged.lifetime = .keepAlways
        add(merged)
        let scope = app.buttons["pages.scope"].firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 10), app.debugDescription)
        scope.tap()
        let juno = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Juno'")).firstMatch
        XCTAssertTrue(juno.waitForExistence(timeout: 10), app.debugDescription)
        juno.tap()
        XCTAssertTrue(list.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Juno · Home Server'")).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(list.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Hermes · Cloud'")).firstMatch.exists, app.debugDescription)
        XCTAssertFalse(list.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Hermes · Mac Studio'")).firstMatch.exists, app.debugDescription)
        XCTAssertTrue((list.buttons.matching(NSPredicate(format: "label == 'Pinned'")).firstMatch.value as? String)?.contains("1 chat") == true, "Pinned count follows the bot filter")
        XCTAssertEqual(list.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'session-row-'")).count, 1, app.debugDescription)
        let filtered = XCTAttachment(screenshot: app.screenshot())
        filtered.name = "sessions-merged-filter-home-server"
        filtered.lifetime = .keepAlways
        add(filtered)
    }

    @MainActor func testSingleGatewaySessionsKeepsFocusedRows() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-HQDemoAllGateways", "YES", "-HQDemoMergedSessions", "YES", "-HQDemoSingleGateway", "YES",
                               "-HQDebugNoDrag", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let sessions = app.tabBars.buttons["tab-sessions"]
        XCTAssertTrue(sessions.waitForExistence(timeout: 20), app.debugDescription)
        sessions.tap()
        let list = app.collectionViews["sessions.list"]
        XCTAssertTrue(list.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(list.cells.firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        for row in list.cells.matching(NSPredicate(format: "identifier BEGINSWITH 'session-row-'")).allElementsBoundByIndex {
            XCTAssertEqual(row.frame.height, 40, accuracy: 0.5, "Single-gateway baseline height")
        }
        XCTAssertFalse(list.staticTexts["Cloud"].exists, app.debugDescription)
        XCTAssertFalse(list.staticTexts["Home Server"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["gateway-switcher"].firstMatch.label.contains("Mac Studio"), app.debugDescription)
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "sessions-single-gateway"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testSessionsFilterShowsBotsFromTwoGateways() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-HQDemoAllGateways", "YES", "-HQDebugNoDrag", "YES", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let sessions = app.tabBars.buttons["tab-sessions"]
        XCTAssertTrue(sessions.waitForExistence(timeout: 20), app.debugDescription)
        sessions.tap()
        let scope = app.buttons["pages.scope"].firstMatch
        XCTAssertTrue(scope.waitForExistence(timeout: 15), app.debugDescription)
        scope.tap()
        let juno = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Juno'")).firstMatch
        XCTAssertTrue(juno.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Home Server"].exists || app.buttons.matching(NSPredicate(format: "label CONTAINS 'Home Server'")).firstMatch.exists,
                      "secondary owner is visible in the menu: \(app.debugDescription)")
        XCTAssertTrue(app.staticTexts["Mac Studio"].exists || app.buttons.matching(NSPredicate(format: "label CONTAINS 'Mac Studio'")).firstMatch.exists,
                      "focused owner is visible too: \(app.debugDescription)")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "sessions-two-gateway-bot-filter"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
