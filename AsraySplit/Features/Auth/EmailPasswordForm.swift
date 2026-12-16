import SwiftUI

/// Email + password sign-in and sign-up. Fields carry `textContentType` so iOS offers saved passwords,
/// strong-password suggestions and "Save password?" (webcredentials for the invite host, see the AASA file).
@MainActor
struct EmailPasswordForm: View {
    enum Mode: String, CaseIterable, Identifiable {
        case signIn, signUp
        var id: Self { self }
        var title: LocalizedStringKey { self == .signIn ? "Sign in" : "Create account" }
    }

    enum Notice: Equatable {
        case confirmEmail(String), resetSent(String), linkSent(String)
    }

    @Environment(AppModel.self) private var app
    @State private var mode: Mode = .signIn
    @State private var email = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var notice: Notice?
    @FocusState private var focus: Field?
    private enum Field { case email, password }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailLooksValid: Bool { PasswordRules.isPlausibleEmail(trimmedEmail) }
    private var canSubmit: Bool {
        guard emailLooksValid, !isWorking else { return false }
        return mode == .signIn ? !password.isEmpty : PasswordRules.problem(password) == nil
    }

    var body: some View {
        VStack(spacing: 12) {
            Picker("Account", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("authMode")
            .onChange(of: mode) { notice = nil }

            TextField("Email address", text: $email)
                .textContentType(.username)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.next)
                .focused($focus, equals: .email)
                .onSubmit { focus = .password }
                .fieldStyle()
                .accessibilityIdentifier("emailField")

            SecureField(mode == .signIn ? "Password" : "Create a password", text: $password)
                .textContentType(mode == .signIn ? .password : .newPassword)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit { if canSubmit { Task { await submit() } } }
                .fieldStyle()
                .accessibilityIdentifier("passwordField")

            if mode == .signUp {
                Text(PasswordRules.problem(password) ?? String(localized: "Looks good."))
                    .font(.footnote)
                    .foregroundStyle(password.isEmpty || PasswordRules.problem(password) == nil ? Color.secondary : Color.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button { Task { await submit() } } label: {
                if isWorking { ProgressView() } else { Text(mode.title) }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSubmit)
            .accessibilityIdentifier("authSubmit")

            if let notice { NoticeLabel(notice: notice) }

            if mode == .signIn {
                HStack {
                    Button("Forgot password?") { Task { await resetPassword() } }
                    Spacer()
                    Button("Email me a link") { Task { await sendLink() } }
                }
                .font(.footnote)
                .disabled(isWorking)
            }
        }
    }

    private func submit() async {
        isWorking = true
        defer { isWorking = false }
        notice = nil
        do {
            switch mode {
            case .signIn:
                try await app.env.backend.auth.signIn(email: trimmedEmail, password: password)
            case .signUp:
                if try await app.env.backend.auth.signUp(email: trimmedEmail, password: password) == .confirmEmail {
                    notice = .confirmEmail(trimmedEmail)
                    mode = .signIn
                }
            }
        } catch {
            app.report(error)
        }
    }

    private func resetPassword() async {
        guard emailLooksValid else {
            app.presentedError = .validation(code: "invalid_email", message: nil)
            focus = .email
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await app.env.backend.auth.sendPasswordReset(to: trimmedEmail)
            notice = .resetSent(trimmedEmail)
        } catch { app.report(error) }
    }

    private func sendLink() async {
        guard emailLooksValid else {
            app.presentedError = .validation(code: "invalid_email", message: nil)
            focus = .email
            return
        }
        isWorking = true
        defer { isWorking = false }
        do {
            try await app.env.backend.auth.sendMagicLink(to: trimmedEmail)
            notice = .linkSent(trimmedEmail)
        } catch { app.report(error) }
    }
}

private struct NoticeLabel: View {
    let notice: EmailPasswordForm.Notice

    var body: some View {
        Label {
            switch notice {
            case .confirmEmail(let email): Text("Almost done! Tap the confirmation link we sent to \(email), then sign in.")
            case .resetSent(let email): Text("Check \(email) for a link to choose a new password.")
            case .linkSent(let email): Text("Check \(email) for a sign-in link.")
            }
        } icon: { Image(systemName: "envelope.badge") }
        .font(.subheadline)
        .foregroundStyle(Color.brand)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("authNotice")
    }
}

/// Shown after a password-reset link signs the user in, and from Settings → Change password.
@MainActor
struct NewPasswordView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var saving = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // A hidden username field lets iOS attach the new password to the right saved login.
                    if let email = app.authState.email {
                        TextField("Email", text: .constant(email)).textContentType(.username).disabled(true)
                    }
                    SecureField("New password", text: $password)
                        .textContentType(.newPassword)
                        .accessibilityIdentifier("newPasswordField")
                } footer: {
                    Text(PasswordRules.problem(password) ?? String(localized: "Looks good."))
                }
            }
            .screenBackground()
            .navigationTitle("New password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(PasswordRules.problem(password) != nil || saving)
                }
            }
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            try await app.env.backend.auth.updatePassword(password)
            app.show(Toast(message: String(localized: "Password updated"), style: .success))
            dismiss()
        } catch { app.report(error) }
    }
}

/// Client-side checks that mirror the project's Auth password policy (8+ characters, letters and digits).
enum PasswordRules {
    static let minimumLength = 8

    /// A short explanation of what's missing, or nil when the password is acceptable.
    static func problem(_ password: String) -> String? {
        if password.count < minimumLength { return String(localized: "Use at least \(minimumLength) characters.") }
        if !password.contains(where: \.isLetter) || !password.contains(where: \.isNumber) {
            return String(localized: "Include both letters and numbers.")
        }
        return nil
    }

    static func isPlausibleEmail(_ email: String) -> Bool {
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && !parts[0].isEmpty && parts[1].contains(".") && !email.contains(" ")
    }
}

private extension View {
    func fieldStyle() -> some View {
        padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
    }
}
