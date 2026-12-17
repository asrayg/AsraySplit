import XCTest

/// Trip alarms against the demo backend: a personal wake-up, then a leader alarm for one person.
final class AlarmUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func openAlarms() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting"]
        app.launch()
        let interruption = addUIInterruptionMonitor(withDescription: "permissions") { alert in
            for label in ["Allow", "Allow Notifications"] where alert.buttons[label].exists { alert.buttons[label].tap(); return true }
            return false
        }
        _ = interruption
        if app.tabBars.buttons["Plan"].waitForExistence(timeout: 8) {
            // Crew build: the row lives on the trip's money page.
            let link = app.buttons["alarmsNavLink"]
            for _ in 0..<8 where !link.exists { app.swipeUp() }
            link.tap()
        } else {
            let trip = app.staticTexts["Lisbon Escape"]
            XCTAssertTrue(trip.waitForExistence(timeout: 15))
            trip.tap()
            XCTAssertTrue(app.tabBars.buttons["Plan"].waitForExistence(timeout: 10))
            app.tabBars.buttons["Plan"].tap()
            let link = app.buttons["alarmsLink"]
            XCTAssertTrue(link.waitForExistence(timeout: 5))
            link.tap()
        }
        XCTAssertTrue(app.navigationBars["Alarms"].waitForExistence(timeout: 5))
        return app
    }

    private func dismissPermissionAlert(_ app: XCUIApplication) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for label in ["Allow", "Allow Notifications"] {
            let button = springboard.alerts.buttons[label]
            if button.waitForExistence(timeout: 2) { button.tap(); return }
        }
    }

    private func element(_ app: XCUIApplication, containing text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    /// Set TEST_RUNNER_ALARM_SHOTS=/some/dir to also write PNGs for review.
    private func snap(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
        if let dir = ProcessInfo.processInfo.environment["ALARM_SHOTS"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    private func name(_ app: XCUIApplication, _ text: String) {
        let label = app.textFields["alarmLabel"]
        XCTAssertTrue(label.waitForExistence(timeout: 5))
        label.tap()
        label.typeText(text)
    }

    func testPersonalAlarmThenLeaderAlarmForOnePerson() throws {
        let app = openAlarms()

        // 1. My own alarm.
        app.buttons["addPersonalAlarm"].tap()
        dismissPermissionAlert(app)
        name(app, "Sunrise at Miradouro")
        app.buttons["saveAlarm"].tap()
        XCTAssertTrue(element(app, containing: "Sunrise at Miradouro").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, containing: "Just you").exists)

        // 2. As the trip owner, an alarm for Maya only.
        // Toolbar menus can't be "scrolled to visible" on iOS 17; tap where the button is.
        app.buttons["addAlarmMenu"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let groupItem = app.buttons["Alarm for the group"]
        XCTAssertTrue(groupItem.waitForExistence(timeout: 5))
        groupItem.tap()
        name(app, "Airport shuttle")
        let everyone = app.switches["alarmEveryone"]
        XCTAssertTrue(everyone.waitForExistence(timeout: 5))
        if (everyone.value as? String) == "1" {
            let inner = everyone.switches.firstMatch
            (inner.exists ? inner : everyone).tap()
        }
        let maya = app.buttons["alarmTarget-Maya"]
        XCTAssertTrue(maya.waitForExistence(timeout: 5))
        maya.tap()
        snap(app, "alarm-editor-leader")
        app.buttons["saveAlarm"].tap()

        XCTAssertTrue(element(app, containing: "Airport shuttle").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, containing: "For others").exists, "an alarm only for Maya is listed under others")
        XCTAssertTrue(element(app, containing: "For Maya").exists)
        XCTAssertTrue(element(app, containing: "Maya: not yet").exists, "the leader sees Maya hasn't acknowledged yet")

        snap(app, "alarms-list")
    }
}
