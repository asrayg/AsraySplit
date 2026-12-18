import XCTest

/// Runs against the in-memory demo backend (`-uiTesting`), so no network or credentials are needed.
/// The public (App Store) flavor opens on the trip list; the crew flavor opens on its one trip with a tab bar.
/// Each test skips itself on the other flavor.
final class CoreFlowUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func launch(seeded: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"] + (seeded ? [] : ["-emptyDemo"])
        app.launch()
        return app
    }

    private func isCrew(_ app: XCUIApplication) -> Bool {
        app.tabBars.buttons["Plan"].waitForExistence(timeout: 8)
    }

    private func addRamen(_ app: XCUIApplication) {
        let addExpense = app.buttons["addExpense"]
        XCTAssertTrue(addExpense.waitForExistence(timeout: 10))
        addExpense.tap()
        let title = app.textFields["expenseTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        title.tap()
        title.typeText("Ramen")
        let amount = app.textFields["expenseAmount"]
        amount.tap()
        amount.typeText("30")
        app.buttons["saveExpense"].tap()
        XCTAssertTrue(app.buttons["addExpense"].waitForExistence(timeout: 10))
        app.swipeUp()
        XCTAssertTrue(app.staticTexts["Ramen"].waitForExistence(timeout: 10))
        app.swipeDown()
    }

    // MARK: Public flavor

    func testCreateTripAddExpenseAndSeeBalance() throws {
        let app = launch(seeded: false)
        try XCTSkipIf(isCrew(app), "crew flavor")

        let create = app.buttons["Create a trip"]
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        let name = app.textFields["tripName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Kyoto\n")
        let guest = app.textFields["Add a traveler’s name"]
        app.swipeUp()
        XCTAssertTrue(guest.waitForExistence(timeout: 5))
        guest.tap()
        guest.typeText("Kai\n")
        app.buttons["saveTrip"].tap()

        addRamen(app)
        app.buttons["balancesLink"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'pays'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testDemoTripShowsMoneyChatPhotosAndMap() throws {
        let app = launch(seeded: true)
        try XCTSkipIf(isCrew(app), "crew flavor")
        let trip = app.staticTexts["Lisbon Escape"]
        XCTAssertTrue(trip.waitForExistence(timeout: 15))
        trip.tap()
        XCTAssertTrue(app.buttons["addExpense"].waitForExistence(timeout: 10))
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 5))
        for name in ["Money", "Chat", "Photos", "Plan", "Map"] { XCTAssertTrue(tabs.buttons[name].exists, "\(name) tab") }
        tabs.buttons["Chat"].tap()
        XCTAssertTrue(app.buttons["backToTrips"].waitForExistence(timeout: 5))
        app.buttons["backToTrips"].tap()
        XCTAssertTrue(trip.waitForExistence(timeout: 5), "back on the trip list")
        XCTAssertFalse(app.tabBars.firstMatch.exists, "the trip list has no tab bar")
    }

    func testChatSendsMessagesLikeMessages() throws {
        let app = launch(seeded: true)
        try XCTSkipIf(isCrew(app), "crew flavor")
        let trip = app.staticTexts["Lisbon Escape"]
        XCTAssertTrue(trip.waitForExistence(timeout: 15))
        trip.tap()
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        tabs.buttons["Chat"].tap()
        let field = app.descendants(matching: .any)["chatField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["chatSend"].exists, "no send arrow until there is text")
        XCTAssertTrue(app.buttons["chatPlus"].exists, "photos and location live behind +")
        for text in ["Dinner at 8?", "🔥"] {
            field.tap()
            field.typeText(text)
            XCTAssertTrue(app.buttons["chatSend"].waitForExistence(timeout: 3))
            app.buttons["chatSend"].tap()
        }
        XCTAssertTrue(app.staticTexts["Dinner at 8?"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Delivered"].waitForExistence(timeout: 10), "status under my last message")
        XCTAssertEqual(app.staticTexts.matching(identifier: "Delivered").count, 1, "only on the last one")
        app.staticTexts["Dinner at 8?"].firstMatch.doubleTap()
        let heart = app.buttons["React ❤️"]
        XCTAssertTrue(heart.waitForExistence(timeout: 3), "double-tap opens tapbacks")
        heart.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reactions: ❤️'")).firstMatch.waitForExistence(timeout: 5))
        attach(app, "chat-imessage")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    func testSettingsOffersExportSignOutAndAccountDeletion() throws {
        let app = launch(seeded: true)
        try XCTSkipIf(isCrew(app), "crew flavor")
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
        let export = app.buttons["Export my data"]
        for _ in 0..<8 where !export.exists { app.swipeUp() }
        XCTAssertTrue(export.exists)
        for _ in 0..<6 where !app.buttons["Delete account"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["signOut"].exists)
        XCTAssertTrue(app.buttons["Delete account"].exists)
    }

    func testChangeAppIcon() throws {
        let app = launch(seeded: true)
        _ = isCrew(app)
        let settings = app.buttons["settingsButton"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        let link = app.buttons["appIconLink"]
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        link.tap()
        let sunset = app.buttons["appIcon-Sunset"]
        XCTAssertTrue(sunset.waitForExistence(timeout: 5))
        sunset.tap()
        // iOS confirms with an alert ("You have changed the icon for …").
        let ok = app.alerts.buttons["OK"].exists ? app.alerts.buttons["OK"] : XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.buttons["OK"]
        if ok.waitForExistence(timeout: 5) { ok.tap() }
        XCTAssertTrue(sunset.waitForExistence(timeout: 5))
        XCTAssertTrue(sunset.isSelected, "the picked icon is marked as selected")
        // Put it back so other tests and screenshots see the default icon.
        app.buttons["appIcon-Default"].tap()
        if ok.waitForExistence(timeout: 5) { ok.tap() }
    }

    // MARK: Crew flavor

    func testAddExpenseToCrewTripAndSeeBalance() throws {
        let app = launch(seeded: false)
        try XCTSkipUnless(isCrew(app), "public flavor")
        addRamen(app)
        app.buttons["balancesLink"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'pays'")).firstMatch.waitForExistence(timeout: 10))
    }

    func testOpensStraightIntoTheCrewTrip() throws {
        let app = launch(seeded: false)
        try XCTSkipUnless(isCrew(app), "public flavor")
        XCTAssertTrue(app.buttons["addExpense"].waitForExistence(timeout: 15))
        for tab in ["Money", "Chat", "Photos", "Plan", "Map"] {
            XCTAssertTrue(app.tabBars.buttons[tab].exists, "missing tab \(tab)")
        }
        app.tabBars.buttons["Plan"].tap()
        XCTAssertTrue(app.buttons["Food"].waitForExistence(timeout: 5))
    }
}
