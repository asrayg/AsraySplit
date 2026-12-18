import CryptoKit
import Foundation

/// Client-side adapter that talks to an `InMemoryServer` as one signed-in user. Two adapters over the
/// same server behave like two devices/users of one Supabase project.
final class InMemoryBackend: AlarmService, AuthService, TripService, LedgerService, ReceiptService, AccountService, ExchangeRateService, RealtimeService, ChatService, PhotoService, LocationService, ItineraryService, @unchecked Sendable {
    let server: InMemoryServer
    private let lock = NSLock()
    private var state: AuthState
    private var continuations: [UUID: AsyncStream<AuthState>.Continuation] = [:]
    private let displayName: String

    /// Email + password accounts that behave like Supabase Auth (confirmation, wrong password, reset links).
    /// Off by default, so the demo button and previews are unchanged; UI tests turn it on with `-uiTestingAuth`.
    var accountsEnabled = false
    private struct Account { let userID: UserID; var passwordHash: String; var confirmed: Bool; var resetPending: Bool }
    private var accounts: [String: Account] = [:]

    init(server: InMemoryServer, userID: UserID?, displayName: String = "You") {
        self.server = server
        self.displayName = displayName
        state = userID.map { .signedIn($0, email: nil) } ?? .signedOut
        if let userID { Task { await server.ensureProfile(userID, name: displayName) } }
    }

    var backend: Backend {
        Backend(kind: .demo, auth: self, trips: self, ledger: self, receipts: self, account: self, rates: self, realtime: self, chat: self, photos: self, locations: self, itinerary: self, alarms: self)
    }

    private func user() throws -> UserID {
        lock.lock(); defer { lock.unlock() }
        guard let id = state.userID else { throw AppError.notAuthenticated }
        return id
    }

    private func setState(_ newState: AuthState) {
        lock.lock()
        state = newState
        let targets = Array(continuations.values)
        lock.unlock()
        targets.forEach { $0.yield(newState) }
    }

    // MARK: AuthService

    func currentState() async -> AuthState { lock.lock(); defer { lock.unlock() }; return state }

    func stateChanges() -> AsyncStream<AuthState> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AuthState>.makeStream()
        lock.lock(); continuations[id] = continuation; let current = state; lock.unlock()
        continuation.yield(current)
        continuation.onTermination = { [weak self] _ in self?.lock.lock(); self?.continuations[id] = nil; self?.lock.unlock() }
        return stream
    }

    /// Demo sign-in: any credential signs in the local demo user.
    func signInWithApple(idToken: String, nonce: String, fullName: PersonNameComponents?) async throws { await signInDemo() }
    func signInWithGoogle(idToken: String, accessToken: String?, nonce: String) async throws { await signInDemo() }
    func sendMagicLink(to email: String) async throws { await signInDemo() }
    func signInAnonymously() async throws { await signInDemo() }
    func signUp(email: String, password: String) async throws -> SignUpOutcome {
        guard accountsEnabled else { await signInDemo(); return .signedIn }
        let key = Self.key(email)
        guard PasswordRules.isPlausibleEmail(key) else { throw AppError.validation(code: "invalid_email", message: nil) }
        guard PasswordRules.problem(password) == nil else { throw AppError.validation(code: "weak_password", message: nil) }
        let userID: UserID = try withAccounts { accounts in
            guard accounts[key] == nil else { throw AppError.validation(code: "email_exists", message: nil) }
            let id = UUID()
            accounts[key] = Account(userID: id, passwordHash: Self.hash(password), confirmed: false, resetPending: false)
            return id
        }
        await server.ensureProfile(userID, name: "")
        return .confirmEmail
    }

    func signIn(email: String, password: String) async throws {
        guard accountsEnabled else { await signInDemo(); return }
        let key = Self.key(email)
        guard let account = withAccounts({ $0[key] }), account.passwordHash == Self.hash(password) else {
            throw AppError.validation(code: "invalid_credentials", message: nil)
        }
        guard account.confirmed else { throw AppError.validation(code: "email_not_confirmed", message: nil) }
        setState(.signedIn(account.userID, email: key))
    }

    /// Like Supabase, an unknown address still "succeeds" so the form can't be used to find accounts.
    func sendPasswordReset(to email: String) async throws {
        guard accountsEnabled else { return }
        let key = Self.key(email)
        guard PasswordRules.isPlausibleEmail(key) else { throw AppError.validation(code: "invalid_email", message: nil) }
        withAccounts { $0[key]?.resetPending = true }
    }

    func updatePassword(_ newPassword: String) async throws {
        guard accountsEnabled else { return }
        guard case .signedIn(_, let email?) = await currentState() else { throw AppError.notAuthenticated }
        guard PasswordRules.problem(newPassword) == nil else { throw AppError.validation(code: "weak_password", message: nil) }
        try withAccounts { accounts in
            guard var account = accounts[email] else { throw AppError.notAuthenticated }
            guard account.passwordHash != Self.hash(newPassword) else { throw AppError.validation(code: "same_password", message: nil) }
            account.passwordHash = Self.hash(newPassword)
            accounts[email] = account
        }
    }

    /// `asraysplit://auth-callback/confirm?email=…` confirms a new account; `…/reset?email=…` opens a requested reset.
    /// Both sign the user in, like the links in Supabase's emails.
    func handleAuthCallback(_ url: URL) async throws -> Bool {
        guard accountsEnabled,
              let email = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "email" })?.value
        else { return false }
        let key = Self.key(email)
        let reset = url.path == "/reset"
        let userID: UserID = try withAccounts { accounts in
            guard var account = accounts[key], !reset || account.resetPending else {
                throw AppError.validation(code: "link_expired", message: nil)
            }
            if reset { account.resetPending = false } else { account.confirmed = true }
            accounts[key] = account
            return account.userID
        }
        setState(.signedIn(userID, email: key))
        return true
    }

    /// The code every in-memory confirmation and reset email "contains" (UI tests type it).
    static let testEmailCode = "12345678"

    /// Like Supabase: a confirmation code works until used; a reset code only after a reset was requested, once.
    func verifyEmailCode(_ code: String, email: String, purpose: EmailCodePurpose) async throws {
        guard accountsEnabled else { await signInDemo(); return }
        let key = Self.key(email)
        let userID: UserID = try withAccounts { accounts in
            guard var account = accounts[key], code == Self.testEmailCode,
                  purpose == .signUp ? !account.confirmed : account.resetPending else {
                throw AppError.validation(code: "otp_expired", message: nil)
            }
            if purpose == .signUp { account.confirmed = true } else { account.resetPending = false }
            accounts[key] = account
            return account.userID
        }
        setState(.signedIn(userID, email: key))
    }

    func resendConfirmation(to email: String) async throws {
        guard accountsEnabled else { return }
        guard PasswordRules.isPlausibleEmail(Self.key(email)) else { throw AppError.validation(code: "invalid_email", message: nil) }
    }

    func signOut() async throws { setState(.signedOut) }

    private func withAccounts<T>(_ body: (inout [String: Account]) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body(&accounts)
    }

    private static func key(_ email: String) -> String { email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private static func hash(_ password: String) -> String { SHA256.hash(data: Data(password.utf8)).map { String(format: "%02x", $0) }.joined() }

    func signInDemo(userID: UserID = DemoData.demoUserID) async {
        await server.ensureProfile(userID, name: displayName)
        setState(.signedIn(userID, email: nil))
    }

    // MARK: TripService

    func fetchTrips() async throws -> [Trip] { try await server.trips(for: user()) }
    func fetchTrip(_ id: TripID) async throws -> Trip { try await server.trip(id, for: user()) }
    func createTrip(_ draft: TripDraft) async throws -> Trip { try await server.createTrip(draft, by: user()) }
    func updateTrip(_ draft: TripDraft, expectedRevision: Int) async throws -> Trip { try await server.updateTrip(draft, expectedRevision: expectedRevision, by: user()) }
    func setArchived(_ tripID: TripID, archived: Bool) async throws -> Trip { try await server.setArchived(tripID, archived, by: user()) }
    func deleteTrip(_ tripID: TripID) async throws { try await server.deleteTrip(tripID, by: user()) }
    func addParticipant(tripID: TripID, participantID: ParticipantID, name: String) async throws -> Trip {
        try await server.addParticipant(tripID, id: participantID, name: name, by: user())
    }
    func renameParticipant(_ participantID: ParticipantID, name: String) async throws -> Trip { try await server.renameParticipant(participantID, name: name, by: user()) }
    func createInvite(tripID: TripID, role: TripRole, expiresInHours: Int, maxUses: Int, participantID: ParticipantID?) async throws -> TripInvite {
        try await server.createInvite(tripID, role: role, hours: expiresInHours, maxUses: maxUses, participantID: participantID, by: user())
    }
    func revokeInvite(_ inviteID: UUID) async throws { try await server.revokeInvite(inviteID, by: user()) }
    func previewInvite(secret: String) async throws -> InvitePreview { try await server.previewInvite(secret, for: user()) }
    func acceptInvite(secret: String, claimParticipantID: ParticipantID?) async throws -> Trip { try await server.acceptInvite(secret, claim: claimParticipantID, by: user()) }
    func setMemberRole(tripID: TripID, userID: UserID, role: TripRole) async throws -> Trip { try await server.setRole(tripID, member: userID, role: role, by: user()) }
    func removeMember(tripID: TripID, userID: UserID) async throws -> Trip { try await server.removeMember(tripID, member: userID, by: user()) }
    func transferOwnership(tripID: TripID, to userID: UserID) async throws -> Trip { try await server.transferOwnership(tripID, to: userID, by: user()) }
    func leaveTrip(_ tripID: TripID, acknowledgeUnsettled: Bool) async throws { try await server.leaveTrip(tripID, acknowledge: acknowledgeUnsettled, by: user()) }
    func setTripIcon(tripID: TripID, jpeg: Data?) async throws -> Trip { try await server.setTripIcon(tripID, jpeg: jpeg, by: user()) }
    func downloadTripIcon(path: String) async throws -> Data { try await server.tripIcon(path, for: user()) }

    // MARK: LedgerService

    func fetchExpenses(tripID: TripID, updatedAfter: Date?, afterID: ExpenseID?, limit: Int) async throws -> ExpensePage {
        try await server.expenses(tripID, updatedAfter: updatedAfter, afterID: afterID, limit: limit, for: user())
    }
    func createExpense(tripID: TripID, payload: Data) async throws -> Expense { try await server.createExpense(tripID, payload: payload, by: user()) }
    func updateExpense(id: ExpenseID, expectedRevision: Int, payload: Data) async throws -> Expense {
        try await server.updateExpense(id, expectedRevision: expectedRevision, payload: payload, by: user())
    }
    func deleteExpense(id: ExpenseID, expectedRevision: Int) async throws -> Expense {
        try await server.setExpenseDeleted(id, deleted: true, expectedRevision: expectedRevision, by: user())
    }
    func restoreExpense(id: ExpenseID, expectedRevision: Int) async throws -> Expense {
        try await server.setExpenseDeleted(id, deleted: false, expectedRevision: expectedRevision, by: user())
    }
    func fetchSettlements(tripID: TripID) async throws -> [Settlement] { try await server.settlements(tripID, for: user()) }
    func recordSettlement(tripID: TripID, payload: Data) async throws -> Settlement { try await server.recordSettlement(tripID, payload: payload, by: user()) }
    func deleteSettlement(id: UUID, expectedRevision: Int) async throws -> Settlement { try await server.deleteSettlement(id, expectedRevision: expectedRevision, by: user()) }
    func fetchBalances(tripID: TripID) async throws -> [ServerBalance] { try await server.balances(tripID, for: user()) }
    func fetchSuggestedSettlements(tripID: TripID) async throws -> [SuggestedTransfer] { try await server.suggestions(tripID, for: user()) }
    func fetchSummary(tripID: TripID) async throws -> TripSummary? { try await server.summary(tripID, for: user()) }
    func fetchActivity(tripID: TripID, beforeID: Int64?, limit: Int) async throws -> [ActivityEvent] {
        try await server.activity(tripID, beforeID: beforeID, limit: limit, for: user())
    }

    func requestPaymentReminder(tripID: TripID, debtor: ParticipantID) async throws -> ReminderResult {
        try await server.requestReminder(tripID, debtor: debtor, by: user())
    }

    /// Demo mode never calls an AI provider: plain "Maya paid Sam 40" lines are read deterministically.
    func parsePayments(tripID: TripID, text: String) async throws -> ParsedPayments {
        let trip = try await fetchTrip(tripID)
        let me = try trip.participant(forUser: user())?.id
        return DemoPaymentParser.parse(String(text.prefix(PaymentTextLimits.maxText)), trip: trip, me: me)
    }

    // MARK: ReceiptService

    func uploadReceipt(_ receipt: PreparedReceipt, tripID: TripID) async throws -> ReceiptRegistration {
        try await server.registerReceipt(receipt, tripID: tripID, by: user())
    }

    /// Demo mode never calls an AI provider; it reads the image on-device instead.
    func scanReceipt(id: UUID) async throws -> ReceiptScanResult {
        throw AppError.notConfigured
    }

    func fetchReceipts(tripID: TripID) async throws -> [Receipt] { try await server.receipts(tripID, for: user()) }
    func attachReceipt(_ receiptID: UUID, to expenseID: ExpenseID) async throws -> Expense { try await server.attachReceipt(receiptID, to: expenseID, by: user()) }
    func signedURL(for receipt: Receipt) async throws -> URL {
        let data = try await server.receiptBytes(receipt.id, for: user())
        let url = FileManager.default.temporaryDirectory.appending(path: "\(receipt.id.uuidString).\(receipt.objectPath.split(separator: ".").last ?? "jpg")")
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        return url
    }
    func downloadReceipt(_ receipt: Receipt) async throws -> Data { try await server.receiptBytes(receipt.id, for: user()) }
    func deleteReceipt(_ receipt: Receipt) async throws { try await server.deleteReceipt(receipt.id, by: user()) }

    // MARK: AccountService

    func fetchProfile() async throws -> Profile { try await server.profile(user()) }
    func updateProfile(displayName: String, avatarEmoji: String?, defaultCurrency: CurrencyCode) async throws -> Profile {
        try await server.updateProfile(user(), name: displayName, emoji: avatarEmoji, currency: defaultCurrency)
    }
    func fetchNotificationPreferences() async throws -> NotificationPreferences { try await server.preferences(user()) }
    func saveNotificationPreferences(_ preferences: NotificationPreferences) async throws { try await server.savePreferences(preferences, user()) }
    func setTripMuted(_ tripID: TripID, muted: Bool) async throws {}
    func registerDevice(token: String, environment: String, bundleID: String, appVersion: String?) async throws { try await server.registerDevice(token, user()) }
    func unregisterDevice(token: String) async throws { try await server.unregisterDevice(token, user()) }
    func exportData() async throws -> Data { try await server.export(for: user()) }
    func deleteAccount(appleAuthorizationCode: String?) async throws {
        let id = try user()
        try await server.deleteAccount(id)
        withAccounts { accounts in accounts = accounts.filter { $0.value.userID != id } }
        setState(.signedOut)
    }

    // MARK: ExchangeRateService

    /// Fixed illustrative rates for demo mode only (labelled "demo" in the UI).
    func rate(from: CurrencyCode, to: CurrencyCode, on date: Date) async throws -> ExchangeRateQuote {
        let usdPer: [String: Decimal] = ["USD": 1, "EUR": Decimal(string: "1.08")!, "GBP": Decimal(string: "1.27")!, "JPY": Decimal(string: "0.0067")!,
                                         "CAD": Decimal(string: "0.73")!, "AUD": Decimal(string: "0.66")!, "MXN": Decimal(string: "0.055")!, "INR": Decimal(string: "0.012")!]
        guard let fromUSD = usdPer[from.rawValue], let toUSD = usdPer[to.rawValue] else { throw AppError.validation(code: "exchange_rate_required", message: nil) }
        var rate = fromUSD / toUSD
        var rounded = Decimal()
        NSDecimalRound(&rounded, &rate, 6, .plain)
        return ExchangeRateQuote(base: from, quote: to, rate: rounded, provider: "demo", asOf: date)
    }

    // MARK: RealtimeService

    func changes(tripID: TripID) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task { [server] in
            for await _ in await server.subscribe(tripID) { continuation.yield(()) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

// MARK: ChatService and PhotoService (kept on the shared InMemoryServer, with the SQL's membership rules)

extension InMemoryBackend {
    func listMessages(tripID: TripID) async throws -> [ChatMessage] { try await server.listMessages(tripID, for: user()) }
    func postMessage(_ message: ChatMessage) async throws -> ChatMessage { try await server.postMessage(message, by: user()) }
    func messageChanges(tripID: TripID) -> AsyncStream<Void> { AsyncStream { _ in } }
    func editMessage(id: UUID, body: String) async throws -> ChatMessage { try await server.changeMessage(id, body: body, by: user()) }
    func deleteMessage(id: UUID) async throws -> ChatMessage { try await server.changeMessage(id, body: nil, by: user()) }
    func setReaction(messageID: UUID, emoji: String, on: Bool) async throws { try await server.setReaction(messageID, emoji: emoji, on: on, by: user()) }
}

extension InMemoryBackend {
    func listPhotos(tripID: TripID) async throws -> [TripPhoto] { try await server.listPhotos(tripID, for: user()) }
    func uploadPhoto(_ photo: TripPhoto, data: Data) async throws -> TripPhoto { try await server.uploadPhoto(photo, data: data, by: user()) }
    func downloadPhoto(_ photo: TripPhoto) async throws -> Data { try await server.photoData(photo, for: user()) }
}

extension InMemoryBackend: TripAppIconService {
    func setTripAppIcon(tripID: TripID, icon: String?) async throws -> Trip { try await server.setTripAppIcon(tripID, icon: icon, by: user()) }
}

extension InMemoryBackend: PhotoFolderService {
    func listPhotoFolders(tripID: TripID) async throws -> [PhotoFolder] { try await server.photoFolders(tripID, for: user()) }
    func savePhotoFolder(tripID: TripID, id: UUID, name: String) async throws -> PhotoFolder {
        try await server.savePhotoFolder(tripID, id: id, name: name, by: user())
    }
    func deletePhotoFolder(id: UUID) async throws { try await server.deletePhotoFolder(id, by: user()) }
    func movePhotos(tripID: TripID, photoIDs: [UUID], to folderID: UUID?) async throws -> [TripPhoto] {
        try await server.movePhotos(tripID, photoIDs: photoIDs, to: folderID, by: user())
    }
}

extension InMemoryBackend {
    /// Demo: create the crew trip locally if it doesn't exist yet.
    func joinCrewTrip(name: String, code: String) async throws -> Trip {
        if let trip = try? await fetchTrip(CrewMember.tripID) { return trip }
        var draft = TripDraft()
        draft.id = CrewMember.tripID
        draft.name = "Puerto Rico Thanksgiving"
        draft.emoji = "🇵🇷"
        draft.baseCurrency = .usd
        draft.guestNames = CrewMember.all.map(\.name).filter { $0 != name }
        return try await createTrip(draft)
    }
}

// MARK: LocationService (demo: in memory)

private actor DemoLocations {
    static let shared = DemoLocations()
    var byTrip: [TripID: [UserID: MemberLocation]] = [:]
    func put(_ location: MemberLocation) { byTrip[location.tripId, default: [:]][location.userId] = location }
    func remove(_ trip: TripID, _ user: UserID) { byTrip[trip]?[user] = nil }
    func list(_ trip: TripID) -> [MemberLocation] { Array((byTrip[trip] ?? [:]).values) }
}

extension InMemoryBackend {
    func updateMyLocation(tripID: TripID, latitude: Double, longitude: Double, accuracy: Double?, recordedAt: Date) async throws {
        let me = try user()
        await DemoLocations.shared.put(MemberLocation(tripId: tripID, userId: me, displayName: "You", latitude: latitude, longitude: longitude,
                                                      accuracyM: accuracy, recordedAt: recordedAt))
    }
    func stopSharingLocation(tripID: TripID) async throws { await DemoLocations.shared.remove(tripID, try user()) }
    func listMemberLocations(tripID: TripID) async throws -> [MemberLocation] { await DemoLocations.shared.list(tripID) }
    func locationChanges(tripID: TripID) -> AsyncStream<Void> { AsyncStream { _ in } }
}

// MARK: ItineraryService

extension InMemoryBackend {
    func fetchItinerary(tripID: TripID) async throws -> TripItinerary { try await server.itinerary(tripID, for: user()) }
    func saveItinerary(_ save: ItinerarySave, expectedRevision: Int) async throws -> TripItinerary {
        try await server.saveItinerary(save, expectedRevision: expectedRevision, by: user())
    }
    /// The demo has no cloud AI; the on-device and basic readers still work.
    func parseItinerary(tripID: TripID, text: String) async throws -> [ItineraryDay] { throw AppError.notConfigured }
}

// MARK: AlarmService

extension InMemoryBackend {
    func listAlarms(tripID: TripID) async throws -> [TripAlarm] { try await server.alarms(tripID, for: user()) }
    func saveAlarm(_ draft: AlarmDraft, expectedRevision: Int) async throws -> TripAlarm {
        try await server.saveAlarm(draft, expectedRevision: expectedRevision, by: user())
    }
    func deleteAlarm(id: UUID) async throws { try await server.deleteAlarm(id, by: user()) }
    func setAlarmAck(id: UUID, muted: Bool?, acknowledged: Bool?, occurrence: Date?) async throws -> TripAlarm {
        try await server.setAlarmAck(id, muted: muted, acknowledged: acknowledged, occurrence: occurrence, by: user())
    }
    func alarmChanges(tripID: TripID) -> AsyncStream<Void> { changes(tripID: tripID) }
}
