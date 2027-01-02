import XCTest

extension PhoneDock {
    /// Visiting a listing and cancelling its review leave the catalog and the unsent chat alone.
    @MainActor func checkMarketAgents(_ app: XCUIApplication, shot: (String) -> Void) {
        let all = app.descendants(matching: .any)
        func item(_ id: String) -> XCUIElement { all["market-agents." + id].firstMatch }
        func tap(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 6), file: file, line: line)
            element.tap()
        }
        let journal = item("card.field-journal")
        XCTAssertTrue(journal.waitForExistence(timeout: 8))
        shot("Agents catalog")
        tap(item("installed"))
        XCTAssertTrue(journal.waitForNonExistence(timeout: 5))
        XCTAssertTrue(item("card.studio-palette").exists)
        tap(item("installed"))
        let field = app.textViews["market-agents.search.field"].firstMatch
        let magnifier = app.buttons["market-agents.search"].firstMatch
        let mode = Bundle(for: PhoneDock.self).url(forResource: "market-agents", withExtension: "txt")
        let hidden = mode.flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.hasPrefix("agents-hidden") == true
        if hidden {
            XCTAssertFalse(field.exists)
            tap(magnifier)
        } else {
            XCTAssertFalse(magnifier.exists)
            tap(field)
        }
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.typeText("Journal")
        XCTAssertTrue(item("card.studio-palette").waitForNonExistence(timeout: 5))
        XCTAssertTrue(journal.exists)
        shot("Agents quick search")
        tap(item("search.action"))
        XCTAssertTrue(item("detail").waitForExistence(timeout: 6))
        XCTAssertFalse(item("name").exists)
        tap(app.navigationBars.buttons["BackButton"].firstMatch)
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertEqual(field.value as? String, "Journal")
        tap(item("search.cancel"))
        XCTAssertTrue(item("card.studio-palette").waitForExistence(timeout: 5))
        if hidden { XCTAssertTrue(field.waitForNonExistence(timeout: 5)) }
        tap(journal)
        XCTAssertTrue(item("detail").waitForExistence(timeout: 6))
        shot("Field Journal")
        let review = item("review")
        for _ in 0..<3 where !review.isHittable { app.swipeUp(velocity: .slow) }
        tap(review)
        XCTAssertTrue(item("name").waitForExistence(timeout: 6))
        XCTAssertEqual(item("name").value as? String, "field-journal")
        let revision = all.matching(NSPredicate(format: "label CONTAINS %@", String(repeating: "c", count: 40))).firstMatch
        for _ in 0..<4 where !revision.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(revision.isHittable)
        XCTAssertTrue(all.matching(NSPredicate(format: "label CONTAINS %@", "Plugin · Required")).firstMatch.exists)
        shot("Review Field Journal")
        tap(item("cancel"))
        XCTAssertTrue(item("cancel").waitForNonExistence(timeout: 6))
        XCTAssertFalse(item("added").exists)
        tap(review)
        XCTAssertTrue(item("name").waitForExistence(timeout: 6))
        let confirm = item("confirm")
        for _ in 0..<4 where !confirm.isHittable { app.swipeUp(velocity: .slow) }
        tap(confirm)
        XCTAssertTrue(item("open.field-journal").waitForExistence(timeout: 8))
        XCTAssertFalse(item("cancel").exists)
        shot("Field Journal added")
        tap(app.navigationBars.buttons["BackButton"].firstMatch)
        XCTAssertTrue(journal.waitForExistence(timeout: 6))
    }
}
