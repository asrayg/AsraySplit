import XCTest

/// The photo editor on the demo backend: `-uiTestingPhotos` adds two generated photos to the trip, and saving
/// goes to a stand-in library (no permission prompt, nothing written).
final class PhotoEditorUITests: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    /// Attaches a screenshot; also writes it to SCREENSHOT_DIR when set (simulator only).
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

    func testLeaderMakesAFolderAndFilesAPhoto() {
        let app = XCUIApplication()
        openPhotos(app)
        let newFolder = app.buttons["newFolder"]
        XCTAssertTrue(newFolder.waitForExistence(timeout: 10), "leaders can add folders")
        newFolder.tap()
        let name = app.alerts.textFields.firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.typeText("Beach day")
        app.alerts.buttons["Save"].tap()
        let folder = app.buttons["Beach day"]
        XCTAssertTrue(folder.waitForExistence(timeout: 5), "the new folder is a chip")
        XCTAssertTrue(app.staticTexts["0 photos"].waitForExistence(timeout: 5), "a new folder starts empty")

        app.buttons["All photos"].tap()
        XCTAssertTrue(app.staticTexts["2 photos"].waitForExistence(timeout: 10))
        app.buttons["Select"].tap()
        let first = firstPhoto(app)
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        first.tap()
        let move = app.buttons["moveToFolder"]
        XCTAssertTrue(move.waitForExistence(timeout: 5))
        move.tap()
        app.buttons["Beach day"].firstMatch.tap()
        folder.tap()
        XCTAssertTrue(app.staticTexts["1 photo"].waitForExistence(timeout: 10), "the photo is in the folder")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "photo-folders"
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Scrolls the filter strip until `look` can be tapped.
    private func revealLook(_ id: String, in app: XCUIApplication) -> XCUIElement {
        let look = app.buttons[id]
        let strip = app.scrollViews["lookStrip"]
        XCTAssertTrue(strip.waitForExistence(timeout: 10), "the filter strip appears")
        // `isHittable` can throw for far off-screen cells, so compare frames instead.
        // Short held drags (no momentum) so the strip stops where we checked it.
        for _ in 0..<16 where !(look.exists && strip.frame.insetBy(dx: -1, dy: -1).contains(look.frame)) {
            let start = strip.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: strip.coordinate(withNormalizedOffset: CGVector(dx: 0.35, dy: 0.5)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        return look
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
        sleep(1)
        capture("editor-01-viewer")
        edit.tap()

        let mono = revealLook("look-classic-mono", in: app)
        XCTAssertTrue(mono.exists, "the filter strip shows the classic looks")
        mono.tap()
        XCTAssertTrue(mono.isSelected)
        XCTAssertTrue(app.sliders["lookIntensity"].waitForExistence(timeout: 3), "a chosen filter gets an intensity slider")
        sleep(2)
        capture("editor-02-filters")

        // Adjust and crop tabs work too.
        app.buttons["editorMode-adjust"].tap()
        XCTAssertTrue(app.sliders["adjustSlider"].waitForExistence(timeout: 3))
        app.sliders["adjustSlider"].adjust(toNormalizedSliderPosition: 0.8)
        sleep(1)
        capture("editor-03-adjust")
        app.buttons["editorMode-crop"].tap()
        let square = app.buttons["aspect-square"]
        XCTAssertTrue(square.waitForExistence(timeout: 3))
        square.tap()
        XCTAssertTrue(square.isSelected)
        sleep(1)
        capture("editor-04-crop")

        app.buttons["editorSave"].tap()
        let saved = app.staticTexts["Saved with your edits."]
        XCTAssertTrue(saved.waitForExistence(timeout: 20), "the edited copy is saved")
        capture("editor-05-saved")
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
        capture("editor-06-select-bar")
        editSelection.tap()

        let warm = revealLook("look-classic-warm", in: app)
        XCTAssertTrue(warm.exists)
        warm.tap()
        app.buttons["editorSave"].tap()
        XCTAssertTrue(app.staticTexts["Saved 2 edited photos."].waitForExistence(timeout: 30))
    }
}
