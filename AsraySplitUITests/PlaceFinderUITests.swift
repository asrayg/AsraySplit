import XCTest

/// The Map tab's place finder, with Apple Maps replaced by fixed Lisbon places (`-stubPlaces`).
final class PlaceFinderUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Attaches a screenshot, and writes it to SCREENSHOT_DIR when set (simulator only).
    private func capture(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    private func openMap() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-stubPlaces"]
        app.launch()
        let trip = app.staticTexts["Lisbon Escape"]
        if !trip.waitForExistence(timeout: 15) {
            throw XCTSkip("crew flavor or no demo trip")
        }
        trip.tap()
        if !app.tabBars.firstMatch.waitForExistence(timeout: 5) { trip.tap() }
        let map = app.tabBars.buttons["Map"]
        XCTAssertTrue(map.waitForExistence(timeout: 10))
        map.tap()
        return app
    }

    func testChipShowsRestaurantsAndPlaceSheetOffersTripActions() throws {
        let app = try openMap()
        let chip = app.buttons["placeChip-restaurants"]
        XCTAssertTrue(chip.waitForExistence(timeout: 10))
        for category in ["cafes", "bars", "attractions", "museums"] {
            XCTAssertTrue(app.buttons["placeChip-\(category)"].exists, "\(category) chip")
        }
        chip.tap()
        let card = app.buttons["placeCard"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10), "a result card appears")
        XCTAssertTrue(card.label.contains("Taberna da Rua"))
        sleep(1)
        capture("places-1-restaurants")
        card.tap()

        // The header is one VoiceOver element ("Taberna da Rua, Restaurants") around the name text.
        let name = app.staticTexts["placeName"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10), "the place sheet opens")
        XCTAssertTrue(name.label.contains("Taberna da Rua"), name.label)
        sleep(1)
        capture("places-2-sheet")
        XCTAssertTrue(app.buttons["placeDirections"].exists)
        XCTAssertTrue(app.buttons["placeShare"].exists)
        XCTAssertTrue(app.buttons["placeAddToPlan"].exists, "the demo user owns the trip, so can edit the plan")
        // "Popular nearby" sits further down the sheet: scroll to it, then back up to the actions.
        let sheet = app.collectionViews["placeSheet"]
        let popular = app.staticTexts.matching(NSPredicate(format: "label ==[c] 'Popular nearby'")).firstMatch
        for _ in 0..<5 where !popular.exists { sheet.swipeUp() }
        XCTAssertTrue(popular.waitForExistence(timeout: 5), "popular places nearby are listed")
        capture("places-3-popular")
        // Swiping down past the top closes the sheet; reopen the place from its card to reach the actions again.
        for _ in 0..<6 where sheet.exists { sheet.swipeDown() }
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        let split = app.buttons["placeSplit"]
        XCTAssertTrue(split.waitForExistence(timeout: 10))
        split.tap()
        let title = app.textFields["expenseTitle"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Split a bill here opens a new expense")
        XCTAssertEqual(title.value as? String, "Taberna da Rua")
    }

    func testTypedSearchAndLongPressOpenPlaces() throws {
        let app = try openMap()
        let field = app.textFields["placeSearchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Castelo")
        XCTAssertTrue(app.buttons["placeCard"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["clearPlaceSearch"].tap()
        XCTAssertFalse(app.buttons["placeCard"].firstMatch.waitForExistence(timeout: 2))

        app.maps.firstMatch.press(forDuration: 1.0)
        let name = app.staticTexts["placeName"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 10), "pressing the map opens what's there")
        XCTAssertTrue(name.label.contains("Praça do Comércio"), name.label)
        sleep(1)
        capture("places-4-long-press")
    }
}
