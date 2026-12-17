import XCTest

/// The whole plan flow on the demo trip: paste a plan, fix it in review, save, add a suggested stop,
/// see it on the map, then re-import an updated version and merge it without duplicates.
final class ItineraryUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private let plan = """
    Day 4 - Belém
    9:30 AM Breakfast
    📍 Pastéis de Belém
    2:00 PM Tower visit
    📍 Torre de Belém
    Day 5
    8:00 PM Fado night
    📍 Tasca do Chico
    """

    func testImportEditSaveSuggestMapAndMerge() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-stubPlaces"]
        app.launch()
        let trip = app.staticTexts["Lisbon Escape"]
        guard trip.waitForExistence(timeout: 15) else { throw XCTSkip("crew flavor") }
        trip.tap()
        let tabs = app.tabBars.firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 10))
        tabs.buttons["Plan"].tap()

        // Import by pasting.
        let importButton = app.buttons["importItinerary"]
        XCTAssertTrue(importButton.waitForExistence(timeout: 10))
        importButton.tap()
        paste(plan, in: app)

        // Review: everything parsed, and it's editable before saving.
        let tower = app.textFields["Tower visit"]
        XCTAssertTrue(tower.waitForExistence(timeout: 10), "review shows the parsed stops")
        XCTAssertTrue(app.textFields["Breakfast"].exists)
        XCTAssertTrue(app.textFields["Fado night"].exists)
        tower.tap()
        tower.typeText(" + views")
        attach(app, "itinerary-review")
        app.buttons["saveItinerary"].tap()

        // Saved plan.
        XCTAssertTrue(app.staticTexts["Tower visit + views"].waitForExistence(timeout: 10), "the edit was saved")
        XCTAssertTrue(app.staticTexts["Pastéis de Belém"].exists || app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Pastéis de Belém'")).firstMatch.exists)

        // Quick suggestion: Day 4 has no lunch, so "Lunch" is offered; pick a real (stub) place.
        let lunch = app.buttons["Add Lunch"].firstMatch
        XCTAssertTrue(lunch.waitForExistence(timeout: 5), "gap suggestions appear under the day")
        attach(app, "itinerary-saved")
        lunch.tap()
        let firstPlace = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Taberna' OR label CONTAINS 'Time Out' OR label CONTAINS 'Cervejaria'")).firstMatch
        XCTAssertTrue(firstPlace.waitForExistence(timeout: 10), "nearby places are listed")
        attach(app, "itinerary-suggestion")
        firstPlace.tap()
        XCTAssertTrue(app.staticTexts["Lunch"].waitForExistence(timeout: 10), "the suggestion joined the plan")

        // Map shows the plan's places.
        tabs.buttons["Map"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["planPin"].firstMatch.waitForExistence(timeout: 15), "plan pins on the map")
        attach(app, "itinerary-map")

        // Re-import an updated plan and merge: changed stops update, nothing duplicates.
        tabs.buttons["Plan"].tap()
        let menu = app.buttons["itineraryMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let again = app.buttons["Import itinerary"]
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        again.tap()
        paste(plan.replacingOccurrences(of: "8:00 PM Fado night", with: "8:30 PM Fado night") + "\n10:30 PM Rooftop drinks", in: app)
        XCTAssertTrue(app.textFields["Rooftop drinks"].waitForExistence(timeout: 10))
        app.buttons["saveItinerary"].tap()
        let merge = app.buttons["mergeItinerary"]
        XCTAssertTrue(merge.waitForExistence(timeout: 5), "an existing plan offers merge")
        merge.tap()
        XCTAssertTrue(app.staticTexts["Rooftop drinks"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts.matching(identifier: "Fado night").count, 1, "updated, not duplicated")
        XCTAssertTrue(app.staticTexts["8:30 PM"].exists, "the new time was taken")
        XCTAssertTrue(app.staticTexts["Lunch"].exists, "merging keeps stops that aren't in the import")
        XCTAssertTrue(app.staticTexts["Tower visit + views"].exists, "merging keeps wording edited in the app")
        attach(app, "itinerary-merged")
    }

    private func paste(_ text: String, in app: XCUIApplication) {
        let field = app.descendants(matching: .any)["itineraryPaste"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(text)
        let use = app.buttons["Use pasted text"]
        if !use.isHittable { app.swipeUp() }
        use.tap()
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
