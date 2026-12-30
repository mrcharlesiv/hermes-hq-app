import XCTest

extension PhoneDock {
    /// Filter › Bot chats in Sessions: Off, Mixed in and Own section, open and closed, with nine Bots.
    @MainActor
    func checkBotChatsInSessions(_ app: XCUIApplication, shot: (String) -> Void) {
        let phone = app.frame.width < 600
        func tap(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(item.waitForExistence(timeout: 10), file: file, line: line)
            XCTAssertTrue(item.isHittable || item.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
            item.tap()
        }
        let tip = app.buttons["memo.tip.close"]
        if tip.waitForExistence(timeout: 2) { tip.tap() }
        let tab = phone ? app.buttons["tab-sessions"] : app.buttons["Sessions"].firstMatch
        if !tab.waitForExistence(timeout: 3) || !tab.isHittable { app.buttons["BackButton"].firstMatch.tap() }
        tap(tab)
        XCTAssertTrue(app.cells["session-row-weekly"].waitForExistence(timeout: 10))

        // Otto's main chat, by its stored id. Its title is "Otto · Bot chat" when mixed in and "Otto" under the heading.
        let otto = app.cells["session-row-20260301_090000_bb0000"]
        func titled(_ title: String) -> Bool { otto.debugDescription.contains("label: '\(title)") }
        func choose(_ title: String, picture: String? = nil) {
            tap(app.buttons["sessions.filter"].firstMatch)
            tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bot chats in Sessions'")).firstMatch)
            let choice = app.buttons[title].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            if let picture { shot(picture) }
            tap(choice)
        }
        let heading = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'sessions.header' AND label BEGINSWITH 'Bot chats'")).firstMatch

        // Off is where everyone starts.
        XCTAssertFalse(otto.exists)
        XCTAssertFalse(heading.exists)
        choose("Mixed in", picture: "Bot chats setting")
        XCTAssertTrue(otto.waitForExistence(timeout: 8))
        XCTAssertTrue(titled("Otto · Bot chat"), otto.debugDescription)
        XCTAssertFalse(heading.exists)
        // Pinned stays on top, then the newest first whoever wrote it.
        XCTAssertLessThan(app.cells["session-row-weekly"].frame.minY, otto.frame.minY)
        XCTAssertLessThan(otto.frame.minY, app.cells["session-row-finish"].frame.minY)
        // Wren answered after the app's first look, so its row is unread. Otto's chat has nothing new.
        let wren = app.cells["session-row-20260301_090001_bb0001"]
        XCTAssertTrue(wren.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS 'Wren · Bot chat' AND label CONTAINS 'Unread'")).firstMatch.waitForExistence(timeout: 30),
            wren.debugDescription)
        XCTAssertFalse(otto.debugDescription.contains("Unread"), otto.debugDescription)
        shot("Bot chats mixed in")
        otto.press(forDuration: 1)
        let open = app.buttons["Open Chat"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        for title in ["Archive", "Delete Chat", "Rename…", "Pin"] { XCTAssertFalse(app.buttons[title].exists, title) }
        tap(open)
        XCTAssertTrue(app.descendants(matching: .any).matching(
            NSPredicate(format: "label CONTAINS 'The print proof is ready to look at.'")).firstMatch.waitForExistence(timeout: 10))
        // A portrait iPad's chat covers the list too.
        if phone || !app.buttons["sessions.filter"].firstMatch.exists { tap(app.buttons["BackButton"].firstMatch) }

        choose("Own section")
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertTrue(otto.waitForExistence(timeout: 5))
        XCTAssertFalse(titled("Otto · Bot chat"))
        XCTAssertLessThan(app.cells["session-row-floor"].frame.minY, heading.frame.minY)
        XCTAssertLessThan(heading.frame.minY, otto.frame.minY)
        shot("Bot chats section open")
        tap(heading)
        XCTAssertTrue(otto.waitForNonExistence(timeout: 5))
        XCTAssertTrue(heading.label.contains("9 chats, 2 new"), heading.label)
        shot("Bot chats section closed")

        // Closed is remembered, and Off puts the page back.
        choose("Off")
        XCTAssertTrue(heading.waitForNonExistence(timeout: 5))
        choose("Own section")
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertFalse(otto.exists)
        tap(heading)
        XCTAssertTrue(otto.waitForExistence(timeout: 5))
    }
}
