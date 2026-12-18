import XCTest
@testable import AsraySplit

@MainActor
final class GoogleSignInTests: XCTestCase {
    func testAuthorizationRequestUsesPKCEAndHashedNonce() throws {
        var n = 0
        let request = GoogleSignIn.authorizationRequest(clientIDPrefix: "123-abc") { n += 1; return "value\(n)" }
        let items = Dictionary(uniqueKeysWithValues: URLComponents(url: request.url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(request.url.host, "accounts.google.com")
        XCTAssertEqual(items["client_id"], "123-abc.apps.googleusercontent.com")
        XCTAssertEqual(items["redirect_uri"], "com.googleusercontent.apps.123-abc:/oauth2redirect")
        XCTAssertEqual(request.scheme, "com.googleusercontent.apps.123-abc")
        XCTAssertEqual(items["code_challenge_method"], "S256")
        XCTAssertEqual(items["code_challenge"], GoogleSignIn.base64URL(Data(SHA256Helper.hash("value1"))))
        XCTAssertEqual(items["state"], "value2")
        XCTAssertEqual(items["nonce"], GoogleSignIn.sha256Hex("value3"), "Google signs the hash; Supabase gets the raw nonce")
        XCTAssertEqual(request.rawNonce, "value3")
        XCTAssertEqual(items["scope"], "openid email profile")
    }

    func testCallbackParsing() throws {
        let ok = URL(string: "com.googleusercontent.apps.x:/oauth2redirect?state=s1&code=4%2F0Ab")!
        XCTAssertEqual(try GoogleSignIn.code(from: ok, expectedState: "s1"), "4/0Ab")
        XCTAssertThrowsError(try GoogleSignIn.code(from: ok, expectedState: "other"), "state must match")
        let denied = URL(string: "com.googleusercontent.apps.x:/oauth2redirect?error=access_denied&state=s1")!
        XCTAssertThrowsError(try GoogleSignIn.code(from: denied, expectedState: "s1")) { XCTAssertEqual($0 as? GoogleSignIn.Failure, .cancelled) }
    }

    func testTokenRequestIsFormEncodedWithoutSecret() throws {
        let request = GoogleSignIn.authorizationRequest(clientIDPrefix: "123-abc") { "v+/=" }
        let token = GoogleSignIn.tokenRequest(code: "4/0Ab", request: request)
        let body = String(data: token.httpBody!, encoding: .utf8)!
        XCTAssertEqual(token.url?.absoluteString, "https://oauth2.googleapis.com/token")
        XCTAssertTrue(body.contains("grant_type=authorization_code"))
        XCTAssertTrue(body.contains("code_verifier=v%2B/%3D") || body.contains("code_verifier=v%2B%2F%3D"))
        XCTAssertFalse(body.contains("client_secret"), "installed apps use PKCE, never a secret")
    }

    func testConfiguredFromInfoPlist() {
        XCTAssertTrue(GoogleSignIn.isConfigured, "GOOGLE_IOS_CLIENT_ID flows into Info.plist")
    }
}

import CryptoKit
private enum SHA256Helper { static func hash(_ s: String) -> Data { Data(SHA256.hash(data: Data(s.utf8))) } }
