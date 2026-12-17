import XCTest

/// The Map tab's place finder, with Apple Maps replaced by fixed Lisbon places (`-stubPlaces`).
final class PlaceFinderUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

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
        card.tap()

        XCTAssertTrue(app.staticTexts["placeName"].waitForExistence(timeout: 10), "the place sheet opens")
        XCTAssertEqual(app.staticTexts["placeName"].label, "Taberna da Rua")
        XCTAssertTrue(app.buttons["placeDirections"].exists)
        XCTAssertTrue(app.buttons["placeShare"].exists)
        XCTAssertTrue(app.buttons["placeAddToPlan"].exists, "the demo user owns the trip, so can edit the plan")
        XCTAssertTrue(app.staticTexts["Popular nearby"].waitForExistence(timeout: 5) || app.staticTexts["POPULAR NEARBY"].exists)

        app.buttons["placeSplit"].tap()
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
        XCTAssertTrue(app.staticTexts["placeName"].waitForExistence(timeout: 10), "pressing the map opens what's there")
        XCTAssertEqual(app.staticTexts["placeName"].label, "Praça do Comércio")
    }
}
