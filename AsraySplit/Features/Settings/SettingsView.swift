import AuthenticationServices
import SwiftUI

@MainActor
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @Environment(TripStore.self) private var store
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var emoji: String?
    @State private var currency: CurrencyCode = .usd
    @State private var preferences = NotificationPreferences()
    @State private var loadedPreferences = false
    @AppStorage(PlanReminders.enabledKey) private var planReminders = true
    @State private var exportURL: URL?
    @State private var exporting = false
    @State private var confirmSignOut = false
    @State private var changingPassword = false
    @State private var unsynced = 0
    @State private var confirmDelete = false
    @State private var deleteText = ""
    @State private var deleting = false
    @State private var error: AppError?

    var body: some View {
        NavigationStack {
            Form {
                Section("Profile") {
                    TextField("Display name", text: $name)
                        .textContentType(.name)
                        .submitLabel(.done)
                        .onSubmit(saveProfile)
                        .accessibilityIdentifier("displayNameField")
                    AvatarPicker(selection: $emoji)
                    CurrencyPicker(selection: $currency, title: "Default currency")
                        .accessibilityIdentifier("currencyPicker")
                    if app.isDemo { Label("Demo mode · data stays on this iPhone", systemImage: "theatermasks").foregroundStyle(.secondary) }
                }

                if UIApplication.shared.supportsAlternateIcons {
                    Section {
                        NavigationLink { AppIconPicker() } label: { Label("App icon", systemImage: "app.badge") }
                            .accessibilityIdentifier("appIconLink")
                    }
                }

                Section {
                    NavigationLink { SyncIssuesView() } label: {
                        LabeledContent("Sync") {
                            if !store.isOnline { Text("Offline") }
                            else if !store.problemOperations.isEmpty { Text("\(store.problemOperations.count) issue(s)").foregroundStyle(Color.warning) }
                            else if !store.operations.isEmpty { Text("\(store.operations.count) pending") }
                            else { Text("Up to date") }
                        }
                    }
                    LabeledContent("Photos waiting for Wi-Fi", value: "\(app.env.photos.pendingUpload.count)")
                    LabeledContent("Messages waiting to send", value: "\(app.env.chat.unsent.count)")
                } footer: { Text("Changes save on this iPhone first and sync automatically.") }

                Section {
                    Toggle("Push notifications", isOn: $preferences.pushEnabled)
                    if preferences.pushEnabled {
                        Toggle("Expenses added or changed", isOn: $preferences.expenseChanges)
                        Toggle("Payments recorded", isOn: $preferences.settlements)
                        Toggle("People joining or leaving", isOn: $preferences.membership)
                        Toggle("Receipt scans finished", isOn: $preferences.receiptScans)
                        Toggle("Plan changes", isOn: $preferences.planUpdates)
                        Toggle("Show amounts on lock screen", isOn: $preferences.showDetailsOnLockScreen)
                    }
                    Toggle("Daily “log today’s spending” reminder", isOn: $preferences.dailyReminder)
                    Toggle("Plan reminders (today’s plan, up next)", isOn: $planReminders)
                        .onChange(of: planReminders) { _, on in
                            Task {
                                if on, app.env.notifications.authorization == .notDetermined { await app.env.notifications.requestPermission() }
                                await app.refreshAllPlanReminders()
                            }
                        }
                    Toggle("Email me settle-up reminders", isOn: $preferences.emailReminders)
                    if app.env.notifications.authorization == .denied {
                        Button("Notifications are off in Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } }
                            .font(.footnote)
                    }
                } header: { Text("Notifications") } footer: {
                    Text("Amounts and places stay hidden on the lock screen unless you turn that on. To mute one trip, use its settings.")
                }
                .onChange(of: preferences) { _, value in
                    guard loadedPreferences else { return }
                    Task {
                        if value.pushEnabled || value.dailyReminder, app.env.notifications.authorization == .notDetermined { await app.env.notifications.requestPermission() }
                        try? await app.env.backend.account.saveNotificationPreferences(value)
                        await app.env.notifications.scheduleDailyReminders(for: store.activeTrips, enabled: value.dailyReminder)
                    }
                }

                Section {
                    Toggle("Filter previews", isOn: Binding(get: { app.env.photos.filterPreviewsEnabled },
                                                            set: { app.env.photos.setFilterPreviews($0) }))
                        .disabled(!app.env.photos.filtersAvailable)
                } header: { Text("Photos") } footer: {
                    Text("Shows a suggested filter for each trip photo. Made on this iPhone; nothing is uploaded.")
                }

                Section("Your data") {
                    if let exportURL {
                        ShareLink(item: exportURL) { Label("Share data export", systemImage: "square.and.arrow.up") }
                            .accessibilityIdentifier("shareExport")
                    } else {
                        Button { Task { await export() } } label: {
                            HStack { Label("Export my data", systemImage: "arrow.down.doc"); if exporting { Spacer(); ProgressView() } }
                        }
                        .accessibilityIdentifier("exportData")
                    }
                    Link(destination: app.env.config.privacyURL) { Label("Privacy policy", systemImage: "hand.raised") }
                    Link(destination: app.env.config.termsURL) { Label("Terms of service", systemImage: "doc.plaintext") }
                    Link(destination: app.env.config.supportURL) { Label("Help & support", systemImage: "questionmark.circle") }
                    NavigationLink { ScanPrivacyView() } label: { Label("How receipt scanning works", systemImage: "sparkles") }
                        .accessibilityIdentifier("scanPrivacyLink")
                }

                if !BuildFlavor.isCrew {
                Section {
                    if let email = app.authState.email, !app.isDemo {
                        LabeledContent("Signed in as", value: email)
                        Button("Change password") { changingPassword = true }
                            .accessibilityIdentifier("changePassword")
                    }
                    Button("Sign out") { Task { unsynced = await store.unsyncedCount(); confirmSignOut = true } }
                        .accessibilityIdentifier("signOut")
                    Button("Delete account", role: .destructive) { deleteText = ""; confirmDelete = true }
                        .accessibilityIdentifier("deleteAccount")
                }
                }

                Section {
                    Text("AsraySplit \(Bundle.main.appVersion ?? "")").font(.footnote).foregroundStyle(.secondary)
                    if app.eggs.isEnabled && app.eggs.foundCount > 0 { Text("🥚 \(app.eggs.foundCount)/\(Egg.allCases.count)").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .screenBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("settingsDone") } }
            .task { await load() }
            // Swiping the sheet down keeps edits too, not only Done.
            .onDisappear(perform: saveProfile)
            .sheet(isPresented: $changingPassword) { NewPasswordView() }
            .confirmationDialog("Sign out?", isPresented: $confirmSignOut, titleVisibility: .visible) {
                Button(unsynced > 0 ? "Sign out and discard \(unsynced) change(s)" : "Sign out", role: .destructive) {
                    Task { dismiss(); await app.signOut() }
                }
            } message: {
                Text(unsynced > 0 ? "\(unsynced) change(s) haven’t synced yet and will be lost. Connect to the internet first to keep them." : "Trip data cached on this iPhone will be removed.")
            }
            .sheet(isPresented: $confirmDelete) { deleteSheet }
            .errorAlert($error)
        }
    }

    private var deleteSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("This permanently deletes your account. It can’t be undone.").font(.headline)
                    Text("Your profile, devices, uploaded receipts and photos, and trips only you belong to are deleted. In shared trips, your name becomes “Former traveler”.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    TextField("Type DELETE to confirm", text: $deleteText)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("deleteConfirmField")
                }
                Section {
                    if app.env.backend.kind == .supabase {
                        SignInWithAppleButton(.continue) { request in request.requestedScopes = [] } onCompletion: { result in
                            let code = (try? result.get()).flatMap { ($0.credential as? ASAuthorizationAppleIDCredential)?.authorizationCode }.flatMap { String(data: $0, encoding: .utf8) }
                            Task { await deleteAccount(appleCode: code) }
                        }
                        .frame(height: 48)
                        .disabled(deleteText != "DELETE" || deleting)
                        Button("I didn’t use Sign in with Apple — delete", role: .destructive) { Task { await deleteAccount(appleCode: nil) } }
                            .disabled(deleteText != "DELETE" || deleting)
                    } else {
                        Button(app.isDemo ? "Delete demo account" : "Delete account", role: .destructive) { Task { await deleteAccount(appleCode: nil) } }
                            .disabled(deleteText != "DELETE" || deleting)
                            .accessibilityIdentifier("confirmDeleteAccount")
                    }
                } footer: {
                    if app.env.backend.kind == .supabase { Text("If you use Sign in with Apple, confirm with Apple so the app’s access to your Apple ID is revoked.") }
                }
                if deleting { ProgressView("Deleting…") }
            }
            .errorAlert($error)
            .navigationTitle("Delete account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { confirmDelete = false } } }
        }
    }

    private func load() async {
        name = app.profile?.displayName ?? ""
        emoji = app.profile?.avatarEmoji
        currency = app.profile?.defaultCurrency ?? .usd
        if let remote = try? await app.env.backend.account.fetchNotificationPreferences() { preferences = remote }
        loadedPreferences = true
    }

    private func saveProfile() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let profile = app.profile,
              trimmed != profile.displayName || currency != profile.defaultCurrency || emoji != profile.avatarEmoji else { return }
        Task { await app.completeProfile(name: trimmed, emoji: emoji, currency: currency) }
    }

    private func export() async {
        exporting = true
        defer { exporting = false }
        do {
            let data = try await app.env.backend.account.exportData()
            let url = FileManager.default.temporaryDirectory.appending(path: "asray-split-export.json")
            try data.write(to: url, options: [.atomic, .completeFileProtection])
            exportURL = url
        } catch let failure { error = failure.asAppError }
    }

    private func deleteAccount(appleCode: String?) async {
        deleting = true
        defer { deleting = false }
        do {
            try await app.deleteAccount(appleAuthorizationCode: appleCode)
            confirmDelete = false
            dismiss()
        } catch let failure { error = failure.asAppError }
    }
}

@MainActor
struct ScanPrivacyView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Receipt scanning").font(.title.bold())
                Text("When you scan a receipt, the photo is resized on your iPhone and its location and camera metadata are removed. It’s uploaded to private storage that only members of that trip can access, using links that expire within minutes.")
                Text("Your iPhone reads the receipt itself. Apple’s on-device text recognition finds the words, and on iPhones with Apple Intelligence, Apple’s on-device model sorts them into items, tax and tip. No AI service outside your iPhone sees the receipt.")
                Text("If your iPhone can’t sort the items and a trip member’s iPhone nearby can, the recognized text (not the photo) is sent directly to that phone over Bluetooth or Wi-Fi, and only the result comes back.")
                Text("Results are suggestions. Nothing is saved until you review and confirm every amount, and you can always type items manually.")
                Text("You can delete a receipt image at any time from the expense or the trip’s Receipts screen. Deleting your account deletes the images you uploaded.")
            }
            .padding(20)
        }
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle("Scanning & privacy")
    }
}

/// The profile's avatar: a few travel emoji, shown on the trip list and to other travelers.
@MainActor
struct AvatarPicker: View {
    @Binding var selection: String?
    static let choices = ["🧳", "🌴", "🏔️", "🚲", "🎒", "🌮", "🎧", "⛵️"]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(Self.choices, id: \.self) { value in
                    Button(value) { selection = value }
                        .font(.title2)
                        .padding(6)
                        .background(selection == value ? Color.brand.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityLabel(Text("Avatar \(value)"))
                        .accessibilityAddTraits(selection == value ? .isSelected : [])
                        .accessibilityValue(selection == value ? Text("Selected") : Text(""))
                }
            }
        }
        .buttonStyle(.plain)
    }
}
