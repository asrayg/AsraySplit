import XCTest

/// Sign up, sign in, forgot password, and every Settings row, the way a person would do them.
/// Runs against the in-memory backend with realistic email accounts (`-uiTestingAuth`): new accounts must be
/// confirmed, wrong passwords fail, and confirm/reset links are opened through the app's URL handler.
/// Sign in with Apple can't be driven from UI tests; it's checked on a device.
final class AuthSettingsUITests: XCTestCase {
    private let email = "sam@example.com"
    private let password = "beach2026"

    override func setUp() { continueAfterFailure = false }

    // MARK: Helpers

    private func launch() throws -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingAuth", "-emptyDemo"]
        app.launch()
        try XCTSkipIf(app.buttons["crew-Asray"].waitForExistence(timeout: 3), "crew flavor has no email sign-in")
        XCTAssertTrue(app.textFields["emailField"].waitForExistence(timeout: 10), "starts on the sign-in screen")
        return app
    }

    private func replace(_ field: XCUIElement, with text: String) {
        field.tap()
        // Tap again near the right end so the cursor sits after the existing text before deleting it.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        let current = (field.value as? String) ?? ""
        let placeholder = field.placeholderValue ?? ""
        if !current.isEmpty, current != placeholder {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
        }
        field.typeText(text)
    }

    /// Opens a link as if tapped in Mail. iOS asks "Open in “AsraySplit”?" first.
    private func openLink(_ app: XCUIApplication, _ link: String) {
        // XCUIApplication.open relaunches the app (losing the in-memory accounts); the system opener doesn't.
        XCUIDevice.shared.system.open(URL(string: link)!)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let open = springboard.buttons["Open"]
        if open.waitForExistence(timeout: 3) { open.tap() }
    }

    /// Types the 8-digit code from the (in-memory) email and submits it.
    private func enterCode(_ app: XCUIApplication, _ code: String = "12345678", newPassword: String? = nil) {
        let field = app.textFields["emailCodeField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "asks for the emailed code")
        replace(field, with: code)
        if let newPassword { replace(app.secureTextFields["newPasswordField"], with: newPassword) }
        app.buttons["emailCodeSubmit"].tap()
    }

    private func mode(_ app: XCUIApplication, _ title: String) {
        app.segmentedControls["authMode"].buttons[title].tap()
    }

    /// Asserts an error alert containing `text` appears, then dismisses it.
    private func expectAlert(_ app: XCUIApplication, containing text: String, file: StaticString = #filePath, line: UInt = #line) {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "alert for “\(text)”", file: file, line: line)
        let match = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        XCTAssertTrue(match.exists, "alert says “\(text)”; got \(alert.staticTexts.allElementsBoundByIndex.map(\.label))", file: file, line: line)
        alert.buttons.firstMatch.tap()
        XCTAssertTrue(alert.waitUntilGone(timeout: 3), file: file, line: line)
    }

    /// Notification permission or "Save password?" prompts come from the system, not the app.
    private func dismissSystemPrompt(_ preferred: [String] = ["Allow", "Not Now"]) {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let alert = springboard.alerts.firstMatch
        guard alert.waitForExistence(timeout: 2) else { return }
        for title in preferred where alert.buttons[title].exists { alert.buttons[title].tap(); return }
        alert.buttons.element(boundBy: alert.buttons.count - 1).tap()
    }

    private func signIn(_ app: XCUIApplication, email: String, password: String) {
        mode(app, "Sign in")
        replace(app.textFields["emailField"], with: email)
        replace(app.secureTextFields["passwordField"], with: password)
        app.buttons["authSubmit"].tap()
    }

    /// Sign up → type the emailed code → name the profile → trip list.
    private func createAccount(_ app: XCUIApplication, name: String = "Sam") {
        mode(app, "Create account")
        replace(app.textFields["emailField"], with: email)
        replace(app.secureTextFields["passwordField"], with: password)
        app.buttons["authSubmit"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["authNotice"].waitForExistence(timeout: 5), "asks to confirm the email")
        enterCode(app)
        let profileName = app.textFields["profileName"]
        XCTAssertTrue(profileName.waitForExistence(timeout: 10), "a new account is asked for a name")
        replace(profileName, with: name)
        app.buttons["Avatar 🌴"].tap()
        app.navigationBars.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["settingsButton"].waitForExistence(timeout: 10), "lands on the trip list")
    }

    private func openSettings(_ app: XCUIApplication) {
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 5))
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, up: Bool = false) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { up ? app.swipeDown() : app.swipeUp() }
        XCTAssertTrue(element.isHittable, "\(element) on screen")
    }

    /// Taps a row and waits for where it leads. Newer iOS lays a floating tab bar over the list, and a tap
    /// during the scroll's deceleration can land on nothing, so nudge the row up and try again.
    private func tap(_ element: XCUIElement, until destination: XCUIElement, in app: XCUIApplication) {
        for attempt in 0..<3 {
            if attempt > 0 { app.swipeUp(velocity: .slow) }
            if element.isHittable { element.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5)).tap() }
            if destination.waitForExistence(timeout: 4) { return }
        }
    }

    private func signOut(_ app: XCUIApplication) {
        openSettings(app)
        let signOut = app.buttons["signOut"]
        scrollTo(signOut, in: app)
        signOut.tap()
        // The confirmation adds a second "Sign out…" button (the dialog's) next to the row.
        let buttons = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sign out'"))
        let asked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count > 1"), object: buttons)
        XCTAssertEqual(XCTWaiter().wait(for: [asked], timeout: 5), .completed, "sign out asks first")
        buttons.allElementsBoundByIndex.first { $0.identifier != "signOut" }?.tap()
        XCTAssertTrue(app.textFields["emailField"].waitForExistence(timeout: 10), "back on the sign-in screen")
    }

    // MARK: Sign up and sign in

    func testSignUpValidatesThenConfirmsByEmailLink() throws {
        let app = try launch()
        mode(app, "Create account")
        let emailField = app.textFields["emailField"], passwordField = app.secureTextFields["passwordField"]
        let submit = app.buttons["authSubmit"]

        // Return on the email field moves to the password field.
        replace(emailField, with: "not-an-email\n")
        XCTAssertEqual(passwordField.value(forKey: "hasKeyboardFocus") as? Bool, true, "return moves to the password")
        passwordField.typeText("abc")
        XCTAssertTrue(app.staticTexts["Use at least 8 characters."].exists)
        XCTAssertFalse(submit.isEnabled)
        replace(passwordField, with: "abcdefgh")
        XCTAssertTrue(app.staticTexts["Include both letters and numbers."].exists)
        XCTAssertFalse(submit.isEnabled)
        replace(passwordField, with: password)
        XCTAssertFalse(app.staticTexts["Include both letters and numbers."].exists, "no hint once the password is fine")
        XCTAssertFalse(submit.isEnabled, "still off: the email isn't valid")
        replace(emailField, with: "  Sam@Example.com ")
        XCTAssertTrue(submit.isEnabled)
        submit.tap()

        let notice = app.descendants(matching: .any)["authNotice"]
        XCTAssertTrue(notice.waitForExistence(timeout: 5), "asks to confirm the email")
        XCTAssertTrue(app.textFields["emailCodeField"].exists, "asks for the code from the email")
        XCTAssertFalse(app.buttons["resendCode"].isEnabled, "no resend right away")
        app.buttons["Back"].tap()
        XCTAssertTrue(app.segmentedControls["authMode"].buttons["Sign in"].isSelected, "back on Sign in")

        // Same address again.
        mode(app, "Create account")
        replace(passwordField, with: password)
        submit.tap()
        expectAlert(app, containing: "already exists")

        // A wrong password, an unknown address, then the right password before confirming: that asks for the code.
        signIn(app, email: email, password: "wrong12345")
        expectAlert(app, containing: "don’t match")
        signIn(app, email: "nobody@example.com", password: password)
        expectAlert(app, containing: "don’t match")
        signIn(app, email: email, password: password)
        enterCode(app, "87654321")
        expectAlert(app, containing: "wrong or has expired")
        app.buttons["Back"].tap()

        // The link in the email still works on this phone: it confirms the account and signs in.
        openLink(app, "asraysplit://auth-callback/confirm?email=\(email)")
        let profileName = app.textFields["profileName"]
        XCTAssertTrue(profileName.waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars.buttons["Continue"].isEnabled, "a name is required")
        replace(profileName, with: "Sam")
        app.navigationBars.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["Create a trip"].waitForExistence(timeout: 10))
    }

    func testReturnKeyOnPasswordSignsIn() throws {
        let app = try launch()
        createAccount(app)
        signOut(app)
        mode(app, "Sign in")
        replace(app.textFields["emailField"], with: email + "\n")
        app.secureTextFields["passwordField"].typeText(password + "\n")
        XCTAssertTrue(app.buttons["settingsButton"].waitForExistence(timeout: 10), "Go on the keyboard signs in")
    }

    // MARK: Forgot password

    func testForgotPasswordCodeSetsNewPassword() throws {
        let app = try launch()
        createAccount(app)
        signOut(app)

        // No email typed yet.
        mode(app, "Sign in")
        replace(app.textFields["emailField"], with: "")
        app.buttons["Forgot password?"].tap()
        expectAlert(app, containing: "valid email")

        // An unknown address looks the same as a real one (no account lookup through this form).
        replace(app.textFields["emailField"], with: "stranger@example.com")
        app.buttons["Forgot password?"].tap()
        XCTAssertTrue(app.textFields["emailCodeField"].waitForExistence(timeout: 10), "code screen for an unknown address")
        // Newer iOS can expose the sentence as a non-static-text element, so match any element.
        let sentTo = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'stranger@example.com'")).firstMatch
        XCTAssertTrue(sentTo.waitForExistence(timeout: 5), "says where the code went")
        enterCode(app, newPassword: "sunset2027")
        expectAlert(app, containing: "wrong or has expired")
        app.buttons["Back"].tap()

        replace(app.textFields["emailField"], with: email)
        app.buttons["Forgot password?"].tap()

        // The code and the new password on one screen; a too-weak password keeps the button off.
        let field = app.textFields["emailCodeField"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), "code screen for the real address")
        replace(field, with: "12345678")
        replace(app.secureTextFields["newPasswordField"], with: "short1")
        XCTAssertFalse(app.buttons["emailCodeSubmit"].isEnabled)
        replace(app.secureTextFields["newPasswordField"], with: "sunset2027")
        app.buttons["emailCodeSubmit"].tap()
        dismissSystemPrompt(["Not Now"])
        XCTAssertTrue(app.buttons["settingsButton"].waitForExistence(timeout: 10), "signed in with the new password set")

        // A used code doesn't work twice (the reset link has the same rule).
        signOut(app)
        openLink(app, "asraysplit://auth-callback/reset?email=\(email)")
        expectAlert(app, containing: "expired")

        signIn(app, email: email, password: password)
        expectAlert(app, containing: "don’t match")
        signIn(app, email: email, password: "sunset2027")
        XCTAssertTrue(app.buttons["settingsButton"].waitForExistence(timeout: 10), "new password works")
    }

    // MARK: Settings

    func testSettingsProfileNotificationsAndExport() throws {
        let app = try launch()
        createAccount(app)
        openSettings(app)

        let signedInAs = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", email)).firstMatch
        scrollTo(app.buttons["signOut"], in: app)
        XCTAssertTrue(signedInAs.exists, "shows who is signed in")
        for _ in 0..<8 where !app.textFields["displayNameField"].isHittable { app.swipeDown() }

        // Profile edits stick, including when the sheet is swiped away instead of tapping Done.
        let name = app.textFields["displayNameField"]
        XCTAssertEqual(name.value as? String, "Sam")
        replace(name, with: "Sam Rivera")
        app.buttons["Avatar 🎒"].tap()
        app.buttons["currencyPicker"].tap()
        // The menu opens scrolled to the current currency; pick one near it.
        let thb = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'THB'")).firstMatch
        XCTAssertTrue(thb.waitForExistence(timeout: 5), "currency menu lists THB")
        thb.tap()
        // Drag the sheet down by its title bar, like a person closing it without tapping Done.
        let bar = app.navigationBars["Settings"]
        for _ in 0..<2 where bar.exists {
            bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.98)))
            _ = bar.waitUntilGone(timeout: 3)
        }
        XCTAssertFalse(bar.exists, "Settings closed by swiping down")
        openSettings(app)
        XCTAssertEqual(app.textFields["displayNameField"].value as? String, "Sam Rivera")
        let avatar = app.buttons["Avatar 🎒"]
        XCTAssertTrue(avatar.waitForExistence(timeout: 5) && (avatar.isSelected || (avatar.value as? String) == "Selected"),
                      "chosen avatar is still selected")
        XCTAssertTrue(app.buttons["currencyPicker"].label.contains("THB"), app.buttons["currencyPicker"].label)

        // A notification toggle round-trips to the server.
        let payments = app.switches["Payments recorded"]
        scrollTo(payments, in: app)
        XCTAssertEqual(payments.value as? String, "1")
        payments.switches.firstMatch.tap()
        dismissSystemPrompt()
        XCTAssertEqual(payments.value as? String, "0")
        app.buttons["settingsDone"].tap()
        openSettings(app)
        let reloaded = app.switches["Payments recorded"]
        scrollTo(reloaded, in: app)
        XCTAssertEqual(reloaded.value as? String, "0", "saved to the account, not just the screen")

        // Turning push off hides the per-kind switches.
        let push = app.switches["Push notifications"]
        scrollTo(push, in: app, up: true)
        push.switches.firstMatch.tap()
        XCTAssertFalse(app.switches["Payments recorded"].exists)
        push.switches.firstMatch.tap()

        // Sub-screens open and come back.
        let sync = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Sync'")).firstMatch
        scrollTo(sync, in: app, up: true)
        sync.tap()
        XCTAssertTrue(app.navigationBars["Sync issues"].waitForExistence(timeout: 5), "Sync issues opens")
        app.navigationBars["Sync issues"].buttons.element(boundBy: 0).tap()
        let iconLink = app.buttons["appIconLink"]
        if iconLink.waitForExistence(timeout: 2) {
            scrollTo(iconLink, in: app)
            tap(iconLink, until: app.navigationBars["App icon"], in: app)
            XCTAssertTrue(app.navigationBars["App icon"].waitForExistence(timeout: 8), "App icon opens")
            app.navigationBars["App icon"].buttons.element(boundBy: 0).tap()
        }
        let scanning = app.buttons["scanPrivacyLink"]
        scrollTo(scanning, in: app)
        tap(scanning, until: app.navigationBars["Scanning & privacy"], in: app)
        XCTAssertTrue(app.navigationBars["Scanning & privacy"].exists, "Scanning & privacy opens")
        app.navigationBars["Scanning & privacy"].buttons.element(boundBy: 0).tap()

        // Export makes a file to share.
        let export = app.buttons["exportData"]
        scrollTo(export, in: app)
        export.tap()
        XCTAssertTrue(app.buttons["shareExport"].waitForExistence(timeout: 10), "export ready to share")

        // Legal and support rows exist (their URLs are checked in AppConfigTests).
        for row in ["Privacy policy", "Terms of service", "Help & support"] { XCTAssertTrue(app.buttons[row].exists, row) }
        let version = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'AsraySplit '")).firstMatch
        scrollTo(version, in: app)
    }

    func testChangePasswordSignOutAndBackInKeepsTrips() throws {
        let app = try launch()
        createAccount(app)

        // A trip made before signing out is there after signing back in.
        app.buttons["Create a trip"].tap()
        let tripName = app.textFields["tripName"]
        XCTAssertTrue(tripName.waitForExistence(timeout: 15))
        tripName.tap()
        tripName.typeText("Kyoto\n")
        app.buttons["saveTrip"].tap()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
        app.buttons["backToTrips"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Kyoto"].waitForExistence(timeout: 15))

        openSettings(app)
        let change = app.buttons["changePassword"]
        scrollTo(change, in: app)
        change.tap()
        // On slower CI simulators the first tap can land while the Settings sheet is still settling; tap once more.
        if !app.navigationBars["New password"].waitForExistence(timeout: 8) {
            scrollTo(change, in: app)
            change.tap()
        }
        XCTAssertTrue(app.navigationBars["New password"].waitForExistence(timeout: 15))
        let field = app.secureTextFields["newPasswordField"]
        field.tap()
        field.typeText(password)
        app.navigationBars["New password"].buttons["Save"].tap()
        expectAlert(app, containing: "different from the old one")
        replace(field, with: "harbor2028")
        app.navigationBars["New password"].buttons["Save"].tap()
        dismissSystemPrompt(["Not Now"])
        XCTAssertTrue(app.navigationBars["New password"].waitUntilGone(timeout: 15))
        app.buttons["settingsDone"].tap()

        signOut(app)
        XCTAssertFalse(app.staticTexts["Kyoto"].exists, "nothing from the account is left on screen")
        signIn(app, email: email, password: password)
        expectAlert(app, containing: "don’t match")
        signIn(app, email: email, password: "harbor2028")
        XCTAssertTrue(app.staticTexts["Kyoto"].waitForExistence(timeout: 20), "trips come back after signing in again")
    }

    func testDeleteAccountNeedsConfirmationAndRemovesTheLogin() throws {
        let app = try launch()
        createAccount(app)
        openSettings(app)
        let delete = app.buttons["deleteAccount"]
        scrollTo(delete, in: app)
        delete.tap()
        let confirm = app.buttons["confirmDeleteAccount"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        XCTAssertFalse(confirm.isEnabled, "needs DELETE typed first")
        let field = app.textFields["deleteConfirmField"]
        field.tap()
        field.typeText("DEL")
        XCTAssertFalse(confirm.isEnabled, "a partial word isn't enough")
        replace(field, with: "DELETE")
        XCTAssertTrue(confirm.isEnabled)
        confirm.tap()
        XCTAssertTrue(app.textFields["emailField"].waitForExistence(timeout: 10), "signed out after deleting")
        signIn(app, email: email, password: password)
        expectAlert(app, containing: "don’t match")
    }

    // MARK: Screenshots (only when SCREENSHOT_DIR is set)

    private func capture(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func screenshots(contentSize: String?, suffix: String) throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SCREENSHOT_DIR"] == nil, "set SCREENSHOT_DIR to capture")
        let app = XCUIApplication()
        app.launchArguments = ["-uiTesting", "-uiTestingAuth", "-emptyDemo"] + (contentSize.map { ["-UIPreferredContentSizeCategoryName", $0] } ?? [])
        app.launch()
        XCTAssertTrue(app.textFields["emailField"].waitForExistence(timeout: 10))
        capture("auth-01-sign-in\(suffix)")
        mode(app, "Create account")
        replace(app.textFields["emailField"], with: email)
        replace(app.secureTextFields["passwordField"], with: "abc")
        capture("auth-02-sign-up-hint\(suffix)")
        replace(app.secureTextFields["passwordField"], with: password)
        app.buttons["authSubmit"].tap()
        _ = app.descendants(matching: .any)["authNotice"].waitForExistence(timeout: 5)
        capture("auth-03-confirm-code\(suffix)")
        enterCode(app)
        XCTAssertTrue(app.textFields["profileName"].waitForExistence(timeout: 10))
        capture("auth-04-profile\(suffix)")
        replace(app.textFields["profileName"], with: "Sam")
        app.navigationBars.buttons["Continue"].tap()
        XCTAssertTrue(app.buttons["settingsButton"].waitForExistence(timeout: 10))
        openSettings(app)
        capture("settings-01\(suffix)")
        for page in 2...5 { app.swipeUp(); capture("settings-0\(page)\(suffix)") }
        let delete = app.buttons["deleteAccount"]
        scrollTo(delete, in: app)
        delete.tap()
        _ = app.buttons["confirmDeleteAccount"].waitForExistence(timeout: 5)
        capture("settings-delete\(suffix)")
    }

    func testScreenshotsDefaultSize() throws { try screenshots(contentSize: nil, suffix: "") }
    func testScreenshotsLargestText() throws { try screenshots(contentSize: "UICTContentSizeCategoryAccessibilityXXXL", suffix: "-ax5") }
}

private extension XCUIElement {
    /// Waits until the element disappears (XCUIElement.waitForNonExistence needs Xcode 16).
    func waitUntilGone(timeout: TimeInterval) -> Bool {
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: self)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }
}
