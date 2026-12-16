import Auth
import Foundation
import XCTest
@testable import AsraySplit

final class PasswordAuthTests: XCTestCase {
    func testPasswordRules() {
        XCTAssertNotNil(PasswordRules.problem(""))
        XCTAssertNotNil(PasswordRules.problem("abc123"), "too short")
        XCTAssertNotNil(PasswordRules.problem("abcdefghij"), "no digits")
        XCTAssertNotNil(PasswordRules.problem("1234567890"), "no letters")
        XCTAssertNil(PasswordRules.problem("beach2026"))
    }

    func testEmailPlausibility() {
        XCTAssertTrue(PasswordRules.isPlausibleEmail("sam@example.com"))
        XCTAssertFalse(PasswordRules.isPlausibleEmail("sam@example"))
        XCTAssertFalse(PasswordRules.isPlausibleEmail("@example.com"))
        XCTAssertFalse(PasswordRules.isPlausibleEmail("sam example@x.com"))
        XCTAssertFalse(PasswordRules.isPlausibleEmail("a@b@c.com"))
    }

    private func apiError(_ code: String) -> AuthError {
        .api(message: "server text", errorCode: ErrorCode(rawValue: code), underlyingData: Data(),
             underlyingResponse: HTTPURLResponse(url: URL(string: "https://x.test")!, statusCode: 400, httpVersion: nil, headerFields: nil)!)
    }

    func testAuthErrorsBecomeReadableMessages() {
        XCTAssertEqual(SupabaseBackend.mapAuth(apiError("invalid_credentials")), .validation(code: "invalid_credentials", message: nil))
        XCTAssertEqual(SupabaseBackend.mapAuth(apiError("email_not_confirmed")), .validation(code: "email_not_confirmed", message: nil))
        XCTAssertEqual(SupabaseBackend.mapAuth(apiError("user_already_exists")), .validation(code: "email_exists", message: nil))
        XCTAssertEqual(SupabaseBackend.mapAuth(apiError("over_email_send_rate_limit")), .rateLimited(message: nil))
        XCTAssertEqual(SupabaseBackend.mapAuth(.weakPassword(message: "weak", reasons: ["length"])), .validation(code: "weak_password", message: nil))
        XCTAssertEqual(SupabaseBackend.mapAuth(.sessionMissing), .notAuthenticated)
        XCTAssertTrue(AppError.validation(code: "invalid_credentials", message: nil).message.contains("don’t match"))
    }

    func testDemoBackendSignsInWithPassword() async throws {
        let backend = InMemoryBackend(server: InMemoryServer(), userID: nil)
        let outcome = try await backend.signUp(email: "a@b.co", password: "beach2026")
        XCTAssertEqual(outcome, .signedIn)
        let state = await backend.currentState()
        XCTAssertNotNil(state.userID)
    }
}
