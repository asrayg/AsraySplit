import XCTest

/// Captures key screens for visual review and App Store screenshots. Writes PNGs to SCREENSHOT_DIR
/// when set (simulator only); otherwise attaches them to the test result.
final class ScreenshotTests: XCTestCase {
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

    private func run(contentSize: String?, suffix: String) {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-demoShowcase"] + (contentSize.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        if app.tabBars.buttons["Plan"].waitForExistence(timeout: 8) {
            // Crew flavor opens on its one trip.
            XCTAssertTrue(app.navigationBars["Puerto Rico Thanksgiving"].waitForExistence(timeout: 15))
        } else {
            let trip = app.staticTexts["Lisbon Escape"]
            XCTAssertTrue(trip.waitForExistence(timeout: 15))
            capture("01-trips\(suffix)")
            trip.tap()
            // The list can still be animating in after launch; tap again if the first tap didn't land.
            if !app.tabBars.firstMatch.waitForExistence(timeout: 5) { trip.tap() }
            XCTAssertTrue(app.tabBars.buttons["Money"].waitForExistence(timeout: 10), "the trip opened")
        }
        capture("02-trip\(suffix)")
        let balances = app.buttons["balancesLink"].firstMatch
        for _ in 0..<4 where !balances.isHittable { app.swipeUp() }
        balances.tap()
        sleep(1)
        capture("03-balances\(suffix)")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let add = app.buttons["addExpense"]
        // At the largest text sizes the button sits below the trip card; lists only create rows on screen.
        for _ in 0..<6 where !(add.exists && add.isHittable) { app.swipeUp() }
        add.tap()
        sleep(1)
        capture("04-add-expense\(suffix)")
        // The trip's other tabs (both flavors have a tab bar).
        let cancel = app.buttons["Cancel"].firstMatch
        if cancel.waitForExistence(timeout: 3) { cancel.tap() }
        for (i, tab) in ["Chat", "Photos", "Plan", "Map"].enumerated() {
            let button = app.tabBars.buttons[tab]
            guard button.waitForExistence(timeout: 5) else { continue }
            button.tap()
            sleep(2)
            capture("0\(i + 5)-\(tab.lowercased())\(suffix)")
        }
    }

    func testScreensDefaultSize() { run(contentSize: nil, suffix: "") }
    func testScreensLargestAccessibilitySize() { run(contentSize: "UICTContentSizeCategoryAccessibilityXXXL", suffix: "-ax5") }
}
