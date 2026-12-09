import XCTest

final class OnboardingLocalizationTests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor func testSimplifiedChineseFirstRun() {
        let app = XCUIApplication()
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugWelcome", "YES", "-HQFirstRunArrival", "YES",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        let start = app.buttons["onboarding.welcome.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertEqual(start.label, "开始使用")
        start.tap()

        let computer = app.buttons["onboarding.start.computer"]
        XCTAssertTrue(computer.waitForExistence(timeout: 5))
        XCTAssertTrue(computer.label.hasPrefix("在我的电脑上"))
        computer.tap()

        let copy = app.buttons["onboarding.hermes.copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue(copy.label.contains("改为复制"))
        copy.tap()

        let address = app.buttons["onboarding.hermes.have-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 5))
        XCTAssertEqual(address.label, "我已拿到地址")
        address.tap()

        XCTAssertTrue(app.textFields["sign-in-address"].waitForExistence(timeout: 5))
    }

    @MainActor func testChineseLinuxSetupWithExistingTailscale() {
        let app = XCUIApplication()
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugWelcome", "YES", "-HQFirstRunArrival", "NO",
                               "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()

        for id in ["onboarding.welcome.start", "onboarding.start.computer", "onboarding.hermes.myself",
                   "onboarding.where.linux"] {
            let button = app.buttons[id]
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            button.tap()
        }
        let tailnet = app.switches["onboarding.linux-1.tailnet"]
        XCTAssertTrue(tailnet.waitForExistence(timeout: 5))
        tailnet.tap()
        app.buttons["onboarding.linux-1.next"].tap()

        let steps = app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS %@", "按终端提示操作")
        ).firstMatch
        XCTAssertTrue(steps.waitForExistence(timeout: 5))
        XCTAssertTrue(steps.label.contains("相同的"))
    }

    @MainActor func testEnglishWelcome() {
        let app = XCUIApplication()
        app.launchArguments = ["-HQDebugResetAccounts", "YES", "-HQDebugWelcome", "YES", "-HQFirstRunArrival", "NO",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let start = app.buttons["onboarding.welcome.start"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        XCTAssertEqual(start.label, "Get Started")
        XCTAssertEqual(app.buttons["onboarding.welcome.address"].label, "I Already Have an Address")
    }
}
