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

    /// After an email goes out, the form asks for the code from it (works on any device, unlike the link).
    enum Step: Equatable {
        case confirm(email: String), reset(email: String)
        var email: String { switch self { case .confirm(let email), .reset(let email): email } }
    }

    @Environment(AppModel.self) private var app
    @State private var mode: Mode = .signIn
    @State private var email = ""
    @State private var password = ""
    @State private var isWorking = false
    @State private var step: Step?
    @FocusState private var focus: Field?
    private enum Field { case email, password }

    private var trimmedEmail: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var emailLooksValid: Bool { PasswordRules.isPlausibleEmail(trimmedEmail) }
    private var canSubmit: Bool {
        guard emailLooksValid, !isWorking else { return false }
        return mode == .signIn ? !password.isEmpty : PasswordRules.problem(password) == nil
    }

    var body: some View {
        if let step {
            EmailCodeStep(step: step, onBack: { self.step = nil }, onSignedIn: { password = "" })
        } else {
            form
        }
    }

    private var form: some View {
        VStack(spacing: 12) {
            Picker("Account", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("authMode")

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
                .textContentType(mode == .signIn ? .password : PasswordRules.newPasswordContentType)
                .submitLabel(.go)
                .focused($focus, equals: .password)
                .onSubmit { if canSubmit { Task { await submit() } } }
                .fieldStyle()
                .accessibilityIdentifier("passwordField")

            if mode == .signUp, !password.isEmpty, let problem = PasswordRules.problem(password) {
                Text(problem)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button { Task { await submit() } } label: {
                if isWorking { ProgressView() } else { Text(mode.title) }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSubmit)
            .accessibilityIdentifier("authSubmit")

            if mode == .signIn {
                Button("Forgot password?") { Task { await resetPassword() } }
                    .font(.footnote)
                    .disabled(isWorking)
            }
        }
    }

    private func submit() async {
        isWorking = true
        defer { isWorking = false }
        do {
            switch mode {
            case .signIn:
                try await app.env.backend.auth.signIn(email: trimmedEmail, password: password)
            case .signUp:
                if try await app.env.backend.auth.signUp(email: trimmedEmail, password: password) == .confirmEmail {
                    mode = .signIn
                    step = .confirm(email: trimmedEmail)
                }
            }
        } catch {
            // Signed up earlier but never confirmed: send a fresh code and ask for it, instead of a dead end.
            if error.asAppError == .validation(code: "email_not_confirmed", message: nil) {
                try? await app.env.backend.auth.resendConfirmation(to: trimmedEmail)
                step = .confirm(email: trimmedEmail)
            } else {
                app.report(error)
            }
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
            step = .reset(email: trimmedEmail)
        } catch { app.report(error) }
    }
}

/// "Check your email": the 8-digit code from a confirmation or reset email. For a reset it also takes the new
/// password, so the whole reset happens on this screen.
@MainActor
private struct EmailCodeStep: View {
    let step: EmailPasswordForm.Step
    let onBack: () -> Void
    let onSignedIn: () -> Void

    @Environment(AppModel.self) private var app
    @State private var code = ""
    @State private var newPassword = ""
    @State private var isWorking = false
    @State private var resendAvailableAt = Date().addingTimeInterval(60)
    @State private var now = Date()
    @FocusState private var focus: Field?
    private enum Field { case code, password }

    private var isReset: Bool { if case .reset = step { true } else { false } }
    private var digits: String { code.filter(\.isNumber) }
    private var canSubmit: Bool {
        guard (6...10).contains(digits.count), !isWorking else { return false }
        return !isReset || PasswordRules.problem(newPassword) == nil
    }

    var body: some View {
        VStack(spacing: 12) {
            Label {
                Text(isReset ? "Enter the code we emailed to \(step.email), then choose a new password."
                             : "Enter the code we emailed to \(step.email) to finish creating your account.")
            } icon: { Image(systemName: "envelope.badge") }
                .font(.subheadline)
                .foregroundStyle(Color.brand)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("authNotice")

            TextField("8-digit code", text: $code)
                .textContentType(.oneTimeCode)
                .keyboardType(.numberPad)
                .font(.title3.monospacedDigit())
                .focused($focus, equals: .code)
                .padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                .accessibilityIdentifier("emailCodeField")
                .onChange(of: code) { _, new in if new.count > 12 { code = String(new.prefix(12)) } }

            if isReset {
                // A hidden username field lets iOS attach the new password to the right saved login.
                TextField("Email", text: .constant(step.email)).textContentType(.username).frame(height: 0).opacity(0)
                    .accessibilityHidden(true)
                SecureField("New password", text: $newPassword)
                    .textContentType(PasswordRules.newPasswordContentType)
                    .focused($focus, equals: .password)
                    .padding(14).background(Color.surface, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityIdentifier("newPasswordField")
                if !newPassword.isEmpty, let problem = PasswordRules.problem(newPassword) {
                    Text(problem).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            Button { Task { await submit() } } label: {
                if isWorking { ProgressView() } else { Text(isReset ? "Set new password" : "Confirm email") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(!canSubmit)
            .accessibilityIdentifier("emailCodeSubmit")

            HStack {
                Button("Back", action: onBack)
                Spacer()
                Button(resendTitle) { Task { await resend() } }
                    .disabled(now < resendAvailableAt || isWorking)
                    .accessibilityIdentifier("resendCode")
            }
            .font(.footnote)

            Text("Can’t find it? Check junk or spam. The email also has a link, which works if you open it on this iPhone.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { focus = .code }
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var resendTitle: String {
        let wait = Int(resendAvailableAt.timeIntervalSince(now).rounded(.up))
        return wait > 0 ? String(localized: "Send a new code in \(wait)s") : String(localized: "Send a new code")
    }

    private func submit() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let auth = app.env.backend.auth
            try await auth.verifyEmailCode(digits, email: step.email, purpose: isReset ? .passwordReset : .signUp)
            if isReset {
                // The code signed the user in; if the new password is refused they can set it later in Settings.
                do {
                    try await auth.updatePassword(newPassword)
                    app.show(Toast(message: String(localized: "Password updated"), style: .success))
                } catch { app.report(error) }
            }
            onSignedIn()
        } catch {
            app.report(error)
        }
    }

    private func resend() async {
        isWorking = true
        defer { isWorking = false }
        do {
            if isReset {
                try await app.env.backend.auth.sendPasswordReset(to: step.email)
            } else {
                try await app.env.backend.auth.resendConfirmation(to: step.email)
            }
            resendAvailableAt = Date().addingTimeInterval(60)
            code = ""
            app.show(Toast(message: String(localized: "New code sent"), style: .success))
        } catch {
            app.report(error)
        }
    }
}

/// Shown after a password-reset link signs the user in, and from Settings → Change password.
@MainActor
struct NewPasswordView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var saving = false
    @State private var error: AppError?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // A hidden username field lets iOS attach the new password to the right saved login.
                    if let email = app.authState.email {
                        TextField("Email", text: .constant(email)).textContentType(.username).disabled(true)
                    }
                    SecureField("New password", text: $password)
                        .textContentType(PasswordRules.newPasswordContentType)
                        .accessibilityIdentifier("newPasswordField")
                } footer: {
                    if !password.isEmpty, let problem = PasswordRules.problem(password) { Text(problem) }
                }
            }
            .screenBackground()
            .errorAlert($error)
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
        } catch let failure {
            if failure.asAppError != .cancelled { error = failure.asAppError }
        }
    }
}

/// Client-side checks that mirror the project's Auth password policy (8+ characters, letters and digits).
enum PasswordRules {
    static let minimumLength = 8

    /// `.newPassword` lets iOS suggest a strong password. UI tests (`-uiTestingAuth`) can't type through that
    /// suggestion, so they get a plain field; everyone else gets the suggestion.
    static let newPasswordContentType: UITextContentType? =
        ProcessInfo.processInfo.arguments.contains("-uiTestingAuth") ? nil : .newPassword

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
