import XCTest

/// The photo editor on the demo backend: `-uiTestingPhotos` adds two generated photos to the trip, and saving
/// goes to a stand-in library (no permission prompt, nothing written).
final class PhotoEditorUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    private func openPhotos(_ app: XCUIApplication) {
        app.launchArguments = ["-uiTesting", "-uiTestingPhotos"]
        app.launch()
        if !app.tabBars.buttons["Photos"].waitForExistence(timeout: 8) {
            // App Store flavor: open the demo trip first.
            let trip = app.staticTexts["Lisbon Escape"]
            XCTAssertTrue(trip.waitForExistence(timeout: 15))
            trip.tap()
            if !app.tabBars.firstMatch.waitForExistence(timeout: 5) { trip.tap() }
        }
        let tab = app.tabBars.buttons["Photos"]
        XCTAssertTrue(tab.waitForExistence(timeout: 10))
        tab.tap()
    }

    private func firstPhoto(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Photo from'")).firstMatch
    }

    func testEditAPhotoWithAFilterAndSaveIt() throws {
        let app = XCUIApplication()
        openPhotos(app)
        let photo = firstPhoto(app)
        XCTAssertTrue(photo.waitForExistence(timeout: 15), "the generated test photos appear")
        photo.tap()

        let edit = app.buttons["photoEdit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 5))
        edit.tap()

        let mono = app.buttons["look-classic-mono"]
        XCTAssertTrue(mono.waitForExistence(timeout: 10), "the filter strip shows the classic looks")
        mono.tap()
        XCTAssertTrue(mono.isSelected)
        XCTAssertTrue(app.sliders["lookIntensity"].waitForExistence(timeout: 3), "a chosen filter gets an intensity slider")

        // Adjust and crop tabs work too.
        app.buttons["editorMode-adjust"].tap()
        XCTAssertTrue(app.sliders["adjustSlider"].waitForExistence(timeout: 3))
        app.sliders["adjustSlider"].adjust(toNormalizedSliderPosition: 0.8)
        app.buttons["editorMode-crop"].tap()
        let square = app.buttons["aspect-square"]
        XCTAssertTrue(square.waitForExistence(timeout: 3))
        square.tap()
        XCTAssertTrue(square.isSelected)

        app.buttons["editorSave"].tap()
        let saved = app.staticTexts["Saved with your edits."]
        XCTAssertTrue(saved.waitForExistence(timeout: 20), "the edited copy is saved")
    }

    func testEditAndSaveSeveralPhotos() throws {
        let app = XCUIApplication()
        openPhotos(app)
        XCTAssertTrue(firstPhoto(app).waitForExistence(timeout: 15))
        let select = app.buttons["Select"]
        XCTAssertTrue(select.waitForExistence(timeout: 5))
        select.tap()
        app.buttons["Select all"].tap()
        let editSelection = app.buttons["editSelection"]
        XCTAssertTrue(editSelection.waitForExistence(timeout: 5))
        editSelection.tap()

        let warm = app.buttons["look-classic-warm"]
        XCTAssertTrue(warm.waitForExistence(timeout: 10))
        warm.tap()
        app.buttons["editorSave"].tap()
        XCTAssertTrue(app.staticTexts["Saved 2 edited photos."].waitForExistence(timeout: 30))
    }
}
