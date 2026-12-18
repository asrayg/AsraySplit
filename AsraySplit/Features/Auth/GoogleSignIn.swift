import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// "Continue with Google" without Google's SDK: the standard OAuth 2.0 + PKCE flow for installed apps
/// (https://developers.google.com/identity/protocols/oauth2/native-app) in the system sign-in sheet, then the
/// ID token goes to Supabase (`signInWithIdToken`). The nonce Google signs into the token is the SHA-256 of the
/// raw nonce Supabase checks, the same as Sign in with Apple.
@MainActor
final class GoogleSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    struct Tokens: Equatable, Sendable { let idToken: String; let accessToken: String?; let rawNonce: String }

    enum Failure: Error, Equatable, Sendable { case notConfigured, cancelled, badResponse(String) }

    /// "<id>" from Info.plist (set in Config/Base.xcconfig); nil if missing.
    static var clientIDPrefix: String? {
        (Bundle.main.object(forInfoDictionaryKey: "GoogleClientID") as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
    }
    static var isConfigured: Bool { clientIDPrefix != nil }

    private var session: ASWebAuthenticationSession?

    func signIn() async throws -> Tokens {
        guard let prefix = Self.clientIDPrefix else { throw Failure.notConfigured }
        let request = Self.authorizationRequest(clientIDPrefix: prefix)
        let callback: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: request.url, callbackURLScheme: request.scheme) { url, error in
                if let url { continuation.resume(returning: url); return }
                if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                    continuation.resume(throwing: Failure.cancelled)
                } else {
                    continuation.resume(throwing: error ?? Failure.badResponse("no callback"))
                }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { continuation.resume(throwing: Failure.badResponse("couldn’t start")) }
        }
        session = nil
        let code = try Self.code(from: callback, expectedState: request.state)
        return try await Self.exchange(code: code, request: request)
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    // MARK: Pure helpers (tested)

    struct AuthorizationRequest: Sendable {
        let url: URL
        let clientID: String
        let scheme: String
        let redirectURI: String
        let state: String
        let codeVerifier: String
        let rawNonce: String
    }

    nonisolated static func authorizationRequest(clientIDPrefix: String, random: () -> String = { randomString(43) }) -> AuthorizationRequest {
        let clientID = "\(clientIDPrefix).apps.googleusercontent.com"
        let scheme = "com.googleusercontent.apps.\(clientIDPrefix)"
        let redirectURI = "\(scheme):/oauth2redirect"
        let verifier = random(), state = random(), rawNonce = random()
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "openid email profile"),
            URLQueryItem(name: "code_challenge", value: base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "nonce", value: sha256Hex(rawNonce)),
            URLQueryItem(name: "prompt", value: "select_account"),
        ]
        return AuthorizationRequest(url: components.url!, clientID: clientID, scheme: scheme, redirectURI: redirectURI,
                                    state: state, codeVerifier: verifier, rawNonce: rawNonce)
    }

    nonisolated static func code(from callback: URL, expectedState: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        if let error = value("error") { throw error == "access_denied" ? Failure.cancelled : Failure.badResponse(error) }
        guard value("state") == expectedState else { throw Failure.badResponse("state mismatch") }
        guard let code = value("code"), !code.isEmpty else { throw Failure.badResponse("no code") }
        return code
    }

    nonisolated static func tokenRequest(code: String, request: AuthorizationRequest) -> URLRequest {
        var token = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        token.httpMethod = "POST"
        token.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "client_id", value: request.clientID),
            URLQueryItem(name: "redirect_uri", value: request.redirectURI),
            URLQueryItem(name: "code_verifier", value: request.codeVerifier),
            URLQueryItem(name: "grant_type", value: "authorization_code"),
        ]
        token.httpBody = Data((body.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        return token
    }

    nonisolated private static func exchange(code: String, request: AuthorizationRequest) async throws -> Tokens {
        let (data, response) = try await URLSession.shared.data(for: tokenRequest(code: code, request: request))
        struct Body: Decodable { let id_token: String?; let access_token: String?; let error: String? }
        let body = try? JSONDecoder().decode(Body.self, from: data)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let idToken = body?.id_token else {
            throw Failure.badResponse(body?.error ?? "token exchange failed")
        }
        return Tokens(idToken: idToken, accessToken: body?.access_token, rawNonce: request.rawNonce)
    }

    nonisolated static func randomString(_ length: Int) -> String {
        let charset = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in charset.randomElement(using: &generator)! })
    }

    nonisolated static func sha256Hex(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
