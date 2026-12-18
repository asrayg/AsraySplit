import AuthenticationServices
import CryptoKit
import SwiftUI

@MainActor
struct SignInView: View {
    @Environment(AppModel.self) private var app
    @State private var nonce = ""
    @State private var googleBusy = false
    @State private var google = GoogleSignIn()

    /// Real accounts: Supabase, or the in-memory accounts used by the sign-in UI tests.
    private var supportsAccounts: Bool { app.env.backend.kind == .supabase || app.env.demoBackend?.accountsEnabled == true }

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 60)
                VStack(spacing: 14) {
                    AppMark(size: 72)
                    Text("AsraySplit").font(.title.bold())
                }
                .padding(.bottom, 12)
                VStack(spacing: 12) {
                    if app.env.backend.kind == .supabase {
                        SignInWithAppleButton(.continue) { request in
                            nonce = Self.randomNonce()
                            request.requestedScopes = [.fullName, .email]
                            request.nonce = Self.sha256(nonce)
                        } onCompletion: { result in
                            Task { await handleApple(result) }
                        }
                        .signInWithAppleButtonStyle(.whiteOutline)
                        .frame(height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

                        if GoogleSignIn.isConfigured {
                            Button { Task { await continueWithGoogle() } } label: {
                                HStack(spacing: 8) {
                                    if googleBusy { ProgressView().controlSize(.small) } else {
                                        Image("GoogleG").resizable().scaledToFit().frame(width: 17, height: 17)
                                    }
                                    Text("Continue with Google").font(.system(size: 19, weight: .medium))
                                }
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .foregroundStyle(Color.primary)
                                .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .disabled(googleBusy)
                            .accessibilityIdentifier("continueWithGoogle")
                        }

                        Text("or").font(.footnote).foregroundStyle(.secondary).padding(.vertical, 2)
                    }
                    if supportsAccounts { EmailPasswordForm() }
                    if app.env.demoBackend != nil, !supportsAccounts {
                        Button {
                            Task { await app.enterDemoMode() }
                        } label: {
                            Text("Explore the demo trip")
                        }
                        .buttonStyle(app.env.backend.kind == .demo ? AnyButtonStyle(PrimaryButtonStyle()) : AnyButtonStyle(SecondaryButtonStyle()))
                        .accessibilityIdentifier("demoButton")
                        Text("Demo data stays on this iPhone and is never uploaded.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                LegalLinks()
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color.canvas.ignoresSafeArea())
    }

    private func continueWithGoogle() async {
        googleBusy = true
        defer { googleBusy = false }
        do {
            let tokens = try await google.signIn()
            try await app.env.backend.auth.signInWithGoogle(idToken: tokens.idToken, accessToken: tokens.accessToken, nonce: tokens.rawNonce)
        } catch GoogleSignIn.Failure.cancelled {
            // Closed the sheet: nothing to report.
        } catch let failure as GoogleSignIn.Failure {
            app.presentedError = .unexpected(String(localized: "Google sign-in didn’t finish. Try again, or use another way to sign in."))
            _ = failure
        } catch {
            app.report(error)
        }
    }

    private func handleApple(_ result: Result<ASAuthorization, Error>) async {
        switch result {
        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = credential.identityToken, let token = String(data: tokenData, encoding: .utf8) else {
                app.presentedError = .unexpected(String(localized: "Apple didn’t return a sign-in token."))
                return
            }
            do { try await app.env.backend.auth.signInWithApple(idToken: token, nonce: nonce, fullName: credential.fullName) }
            catch { app.report(error) }
        case .failure(let error):
            if (error as? ASAuthorizationError)?.code != .canceled { app.report(error) }
        }
    }

    static func randomNonce(length: Int = 32) -> String {
        let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        var generator = SystemRandomNumberGenerator()
        return String((0..<length).map { _ in charset.randomElement(using: &generator)! })
    }

    static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// "Who are you?" — crew build only. Tapping a name creates an anonymous Supabase account on this iPhone and
/// names it; row-level security still scopes data to trip members.
@MainActor
struct CrewSignInView: View {
    @Environment(AppModel.self) private var app
    @State private var working: CrewMember?

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                Spacer(minLength: 40)
                AppMark(size: 88)
                VStack(spacing: 10) {
                    Text("Who are you?").font(.largeTitle.bold())
                }
                Group {
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)], spacing: 14) {
                        ForEach(CrewMember.all) { member in
                            Button { Task { await pick(member) } } label: {
                                VStack(spacing: 8) {
                                    if working == member { ProgressView().frame(height: 44) }
                                    else { Text(member.emoji).font(.system(size: 40)) }
                                    Text(member.name).font(.headline)
                                }
                                .frame(maxWidth: .infinity, minHeight: 110)
                                .background(Color.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(working != nil)
                            .accessibilityIdentifier("crew-\(member.name)")
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
        .background(Color.canvas.ignoresSafeArea())
    }

    private func pick(_ member: CrewMember) async {
        working = member
        await app.signIn(as: member)
        working = nil
    }
}

struct AnyButtonStyle: ButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: ButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

@MainActor
struct LegalLinks: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 16) {
            Link("Privacy", destination: app.env.config.privacyURL)
            Link("Terms", destination: app.env.config.termsURL)
            Link("Support", destination: app.env.config.supportURL)
        }
        .font(.footnote)
    }
}

@MainActor
struct ProfileSetupView: View {
    @Environment(AppModel.self) private var app
    @State private var name = ""
    @State private var emoji = "🧳"
    @State private var currency: CurrencyCode = CurrencyCode(Locale.current.currency?.identifier ?? "USD") ?? .usd
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your name", text: $name).textContentType(.name).accessibilityIdentifier("profileName")
                } header: { Text("What should friends call you?") } footer: { Text("Shown to people in trips you join.") }
                Section("Avatar") {
                    AvatarPicker(selection: Binding(get: { emoji }, set: { emoji = $0 ?? emoji }))
                }
                Section("Home currency") {
                    CurrencyPicker(selection: $currency)
                }
            }
            .screenBackground()
            .navigationTitle("Welcome")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continue") {
                        Task { saving = true; await app.completeProfile(name: name.trimmingCharacters(in: .whitespaces), emoji: emoji, currency: currency); saving = false }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || saving)
                }
            }
            .onAppear { if name.isEmpty { name = app.profile?.displayName ?? "" } }
        }
    }
}

@MainActor
struct CurrencyPicker: View {
    @Binding var selection: CurrencyCode
    var title: LocalizedStringKey = "Currency"

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(Array(Set(CurrencyCode.common + [selection])).sorted(), id: \.self) { code in
                Text("\(code.rawValue) – \(code.localizedName())").tag(code)
            }
        }
    }
}
