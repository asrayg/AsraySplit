@testable import AsraySplit
import XCTest

/// The in-memory email accounts used by the sign-in UI tests behave like Supabase Auth.
final class InMemoryAuthTests: XCTestCase {
    private func backend() -> InMemoryBackend {
        let backend = InMemoryBackend(server: InMemoryServer(), userID: nil)
        backend.accountsEnabled = true
        return backend
    }

    private func code(_ work: () async throws -> Void) async -> String? {
        do { try await work(); return nil } catch let AppError.validation(code, _) { return code } catch { return "\(error)" }
    }

    func testSignUpConfirmSignIn() async throws {
        let auth = backend()
        let outcome = try await auth.signUp(email: " Sam@Example.com", password: "beach2026")
        XCTAssertEqual(outcome, .confirmEmail)
        let duplicate = await code { _ = try await auth.signUp(email: "sam@example.com", password: "beach2026") }
        XCTAssertEqual(duplicate, "email_exists")
        let weak = await code { _ = try await auth.signUp(email: "new@example.com", password: "short") }
        XCTAssertEqual(weak, "weak_password")
        let invalid = await code { _ = try await auth.signUp(email: "nope", password: "beach2026") }
        XCTAssertEqual(invalid, "invalid_email")

        let unconfirmed = await code { try await auth.signIn(email: "sam@example.com", password: "beach2026") }
        XCTAssertEqual(unconfirmed, "email_not_confirmed")
        let handled = try await auth.handleAuthCallback(URL(string: "asraysplit://auth-callback/confirm?email=sam@example.com")!)
        XCTAssertTrue(handled)
        let state = await auth.currentState()
        XCTAssertEqual(state.email, "sam@example.com")

        try await auth.signOut()
        let wrong = await code { try await auth.signIn(email: "sam@example.com", password: "nope12345") }
        XCTAssertEqual(wrong, "invalid_credentials")
        let unknown = await code { try await auth.signIn(email: "who@example.com", password: "beach2026") }
        XCTAssertEqual(unknown, "invalid_credentials", "unknown and wrong look the same")
        try await auth.signIn(email: "SAM@example.com", password: "beach2026")
    }

    func testResetLinkWorksOnceAndPasswordRules() async throws {
        let auth = backend()
        _ = try await auth.signUp(email: "sam@example.com", password: "beach2026")
        _ = try await auth.handleAuthCallback(URL(string: "asraysplit://auth-callback/confirm?email=sam@example.com")!)
        try await auth.signOut()

        let unrequested = await code { _ = try await auth.handleAuthCallback(URL(string: "asraysplit://auth-callback/reset?email=sam@example.com")!) }
        XCTAssertEqual(unrequested, "link_expired", "a reset link needs a reset request")
        try await auth.sendPasswordReset(to: "stranger@example.com") // no error: doesn't reveal accounts
        try await auth.sendPasswordReset(to: "sam@example.com")
        let opened = try await auth.handleAuthCallback(URL(string: "asraysplit://auth-callback/reset?email=sam@example.com")!)
        XCTAssertTrue(opened)
        let same = await code { try await auth.updatePassword("beach2026") }
        XCTAssertEqual(same, "same_password")
        let weak = await code { try await auth.updatePassword("abcdefgh") }
        XCTAssertEqual(weak, "weak_password")
        try await auth.updatePassword("sunset2027")
        let reused = await code { _ = try await auth.handleAuthCallback(URL(string: "asraysplit://auth-callback/reset?email=sam@example.com")!) }
        XCTAssertEqual(reused, "link_expired")

        try await auth.signOut()
        let old = await code { try await auth.signIn(email: "sam@example.com", password: "beach2026") }
        XCTAssertEqual(old, "invalid_credentials")
        try await auth.signIn(email: "sam@example.com", password: "sunset2027")
    }

    func testDeleteAccountRemovesLogin() async throws {
        let auth = backend()
        _ = try await auth.signUp(email: "sam@example.com", password: "beach2026")
        _ = try await auth.handleAuthCallback(URL(string: "asraysplit://auth-callback/confirm?email=sam@example.com")!)
        try await auth.deleteAccount(appleAuthorizationCode: nil)
        let state = await auth.currentState()
        XCTAssertNil(state.userID)
        let gone = await code { try await auth.signIn(email: "sam@example.com", password: "beach2026") }
        XCTAssertEqual(gone, "invalid_credentials")
        let again = try await auth.signUp(email: "sam@example.com", password: "beach2026")
        XCTAssertEqual(again, .confirmEmail, "the address can sign up again")
    }

    func testDemoModeUnchangedWhenAccountsAreOff() async throws {
        let auth = InMemoryBackend(server: InMemoryServer(), userID: nil)
        let outcome = try await auth.signUp(email: "x@example.com", password: "anything")
        XCTAssertEqual(outcome, .signedIn)
        let state = await auth.currentState()
        XCTAssertEqual(state.userID, DemoData.demoUserID)
    }

    func testNewErrorCodesHaveHumanMessages() {
        for code in ["link_expired", "invalid_credentials", "email_not_confirmed", "email_exists", "weak_password", "same_password", "invalid_email"] {
            let message = AppError.validation(code: code, message: nil).message
            XCTAssertFalse(message.contains("_"), "\(code) → \(message)")
            XCTAssertFalse(message.isEmpty)
        }
    }

    func testSettingsLinksPointAtTheWebsite() {
        let config = AppConfig.load()
        for (url, path) in [(config.privacyURL, "/privacy"), (config.termsURL, "/terms"), (config.supportURL, "/support")] {
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.path, path)
            XCTAssertEqual(url.host, config.inviteHost)
        }
    }

    // MARK: Emailed codes (work on any device, unlike the PKCE link)

    func testConfirmationCodeConfirmsOnceAndSignsIn() async throws {
        let auth = backend()
        _ = try await auth.signUp(email: "kai@example.com", password: "harbor2028")
        let wrong = await code { try await auth.verifyEmailCode("00000000", email: "kai@example.com", purpose: .signUp) }
        XCTAssertEqual(wrong, "otp_expired")
        try await auth.verifyEmailCode(InMemoryBackend.testEmailCode, email: " Kai@Example.com ", purpose: .signUp)
        let state = await auth.currentState()
        XCTAssertEqual(state.email, "kai@example.com")
        try await auth.signOut()
        let again = await code { try await auth.verifyEmailCode(InMemoryBackend.testEmailCode, email: "kai@example.com", purpose: .signUp) }
        XCTAssertEqual(again, "otp_expired", "a confirmation code is single-use")
        try await auth.signIn(email: "kai@example.com", password: "harbor2028")
    }

    func testResetCodeNeedsARequestAndWorksOnce() async throws {
        let auth = backend()
        _ = try await auth.signUp(email: "kai@example.com", password: "harbor2028")
        try await auth.verifyEmailCode(InMemoryBackend.testEmailCode, email: "kai@example.com", purpose: .signUp)
        try await auth.signOut()

        let unrequested = await code { try await auth.verifyEmailCode(InMemoryBackend.testEmailCode, email: "kai@example.com", purpose: .passwordReset) }
        XCTAssertEqual(unrequested, "otp_expired")
        try await auth.sendPasswordReset(to: "kai@example.com")
        try await auth.verifyEmailCode(InMemoryBackend.testEmailCode, email: "kai@example.com", purpose: .passwordReset)
        try await auth.updatePassword("lantern2029")
        try await auth.signOut()
        let reused = await code { try await auth.verifyEmailCode(InMemoryBackend.testEmailCode, email: "kai@example.com", purpose: .passwordReset) }
        XCTAssertEqual(reused, "otp_expired")
        try await auth.signIn(email: "kai@example.com", password: "lantern2029")
    }

    func testResendNeedsAPlausibleAddress() async {
        let auth = backend()
        let bad = await code { try await auth.resendConfirmation(to: "nope") }
        XCTAssertEqual(bad, "invalid_email")
    }

    // MARK: Join box

    func testJoinBoxAcceptsCodesAndPastedInviteLinks() {
        let host = "asraysplit.asraygopa.com"
        XCTAssertEqual(TripsHomeView.inviteSecret(from: "ABCD-EFGH", inviteHost: host), "ABCD-EFGH")
        XCTAssertEqual(TripsHomeView.inviteSecret(from: "https://asraysplit.asraygopa.com/join/AbCdEfGh12345678", inviteHost: host), "AbCdEfGh12345678")
        XCTAssertEqual(TripsHomeView.inviteSecret(from: "asraysplit://join/AbCdEfGh12345678", inviteHost: host), "AbCdEfGh12345678")
        XCTAssertNil(TripsHomeView.inviteSecret(from: "https://example.com/join/AbCdEfGh12345678", inviteHost: host))
        XCTAssertNil(TripsHomeView.inviteSecret(from: "hello", inviteHost: host))
    }

}
