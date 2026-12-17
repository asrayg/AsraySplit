import XCTest

final class WelcomeTourUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    func testTourPagesThenGetStarted() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-showTour", "-showSetup"]
        app.launch()
        let next = app.buttons["tourNext"]
        guard next.waitForExistence(timeout: 15) else { throw XCTSkip("crew flavor has no tour") }
        XCTAssertTrue(app.staticTexts["Split as you go"].exists)
        attach(app, "tour-1")
        for title in ["Everyone sees the same numbers", "The whole trip in one place", "Bring your people"] {
            next.tap()
            XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 3), title)
        }
        XCTAssertFalse(app.buttons["tourSkip"].exists, "no Skip on the last page")
        XCTAssertEqual(next.label, "Get started")
        next.tap()
        let trip = app.staticTexts["Lisbon Escape"]
        XCTAssertTrue(trip.waitForExistence(timeout: 10), "the tour closes into the app")

        // The new-trip checklist on the trip page: the demo trip has expenses and Maya joined, so those are done.
        trip.tap()
        let plan = app.buttons["setup-plan"]
        XCTAssertTrue(plan.waitForExistence(timeout: 10), "setup card shows what's left")
        XCTAssertFalse(app.buttons["setup-expense"].isEnabled, "already has expenses")
        XCTAssertFalse(app.buttons["setup-invite"].isEnabled, "Maya already joined")
        attach(app, "setup-card")
        plan.tap()
        XCTAssertTrue(app.buttons["importItinerary"].waitForExistence(timeout: 10), "Add the plan opens the Plan tab")
        app.tabBars.buttons["Money"].tap()
        let hide = app.buttons["hideSetup"]
        XCTAssertTrue(hide.waitForExistence(timeout: 5))
        hide.tap()
        XCTAssertFalse(app.buttons["setup-plan"].waitForExistence(timeout: 2), "Hide removes the card")
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
