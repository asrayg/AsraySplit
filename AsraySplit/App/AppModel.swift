import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

enum Route: Hashable {
    case trip(TripID)
    case expense(TripID, ExpenseID)
    case balances(TripID)
    case tripSettings(TripID)
    case activity(TripID)
    case receipts(TripID)
    case chat(TripID)
    case photos(TripID)
    case map(TripID)
    case itinerary(TripID)
    case alarms(TripID)
}

enum AppTab: String, Hashable { case money, chat, photos, plan, map }

enum SheetRoute: Identifiable, Equatable {
    case join(secret: String)
    case createTrip
    case addExpense(TripID)
    /// New expense with the description, merchant and category filled in (e.g. "Split a bill here" on the map).
    case addExpensePrefilled(TripID, ExpensePrefill)
    case scanReceipt(TripID?)
    /// Opens the review for a scan job already started (e.g. an item shared from another app).
    case reviewScan(TripID, jobID: UUID)
    case settleUp(TripID, SuggestedTransfer?)
    /// "Record several payments" from typed or dictated notes.
    case batchPayments(TripID)

    var id: String {
        switch self {
        case .join(let secret): "join-\(secret)"
        case .createTrip: "create-trip"
        case .addExpense(let trip): "add-\(trip)"
        case .addExpensePrefilled(let trip, let prefill): "add-\(trip)-\(prefill.title)"
        case .scanReceipt(let trip): "scan-\(trip?.uuidString ?? "")"
        case .reviewScan(let trip, let job): "review-\(trip)-\(job)"
        case .settleUp(let trip, let transfer): "settle-\(trip)-\(transfer?.id ?? "")"
        case .batchPayments(let trip): "batch-payments-\(trip)"
        }
    }
}

struct Toast: Equatable, Identifiable {
    enum Style { case info, success, warning }
    let id = UUID()
    var message: String
    var style: Style = .info
    var undo: (@MainActor () async -> Void)?

    static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
}

/// Session, routing and app-level side effects. Feature state lives in feature models.
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable { case launching, signedOut, needsProfile, ready }

    private(set) var phase: Phase = .launching
    private(set) var profile: Profile?
    private(set) var authState: AuthState = .unknown
    var path: [Route] = []
    var tab: AppTab = .money
    /// App Store build: the trip whose tabs are showing; nil shows the trip list.
    var openTripID: TripID?
    var sheet: SheetRoute?
    var toast: Toast?
    var presentedError: AppError?
    /// Set after a password-reset link signs the user in; RootView asks for a new password.
    var needsNewPassword = false
    private(set) var isDemo = false

    let env: AppEnvironment
    let eggs = EasterEggs()
    /// Trip alarms on this phone (group alarms from leaders + my own).
    let alarms: AlarmCenter
    var store: TripStore { env.store }
    private var authTask: Task<Void, Never>?
    /// A link that arrived before the app was ready (signed out, still loading). An invite is also saved, so it
    /// survives creating an account, confirming the email and the app being closed in between.
    private var pendingLink: DeepLink? {
        didSet {
            if case .join(let secret) = pendingLink {
                UserDefaults.standard.set(["secret": secret, "at": Date().timeIntervalSince1970], forKey: Self.pendingInviteKey)
            } else if pendingLink == nil {
                UserDefaults.standard.removeObject(forKey: Self.pendingInviteKey)
            }
        }
    }
    static let pendingInviteKey = "pendingInvite"

    /// A saved invite from an earlier launch, if it's less than a week old.
    private static func savedInvite() -> DeepLink? {
        guard let saved = UserDefaults.standard.dictionary(forKey: pendingInviteKey),
              let secret = saved["secret"] as? String, let at = saved["at"] as? TimeInterval,
              Date().timeIntervalSince1970 - at < 7 * 86_400, DeepLink.isValidSecret(secret) else { return nil }
        return .join(secret: secret)
    }
    /// Set while a crew sign-in is in flight so the profile is filled without the setup form.
    private var pendingCrew: CrewMember?

    init(env: AppEnvironment) {
        self.env = env
        // Demo and UI-test alarms never touch the real cache.
        let ephemeral = env.backend.kind == .demo || ProcessInfo.processInfo.arguments.contains("-uiTesting")
        alarms = AlarmCenter(service: env.backend.alarms, scheduler: AlarmSchedulerFactory.make(),
                             cacheURL: ephemeral ? nil : AlarmCenter.defaultCacheURL())
        alarms.currentUser = { [store = env.store] in store.currentUserID }
        alarms.trips = { [store = env.store] in store.activeTrips }
    }

    func start() {
        guard authTask == nil else { return }
        eggs.toast = { [weak self] message in self?.show(Toast(message: message, style: .success)) }
        // UI tests start in the demo, except the sign-in tests (`-uiTestingAuth`), which start signed out.
        if ProcessInfo.processInfo.arguments.contains("-uiTesting"), !ProcessInfo.processInfo.arguments.contains("-uiTestingAuth") {
            Task { await enterDemoMode(seeded: !ProcessInfo.processInfo.arguments.contains("-emptyDemo")) }
        }
        let stream = env.backend.auth.stateChanges()
        authTask = Task { [weak self] in
            for await state in stream {
                await self?.apply(state)
            }
        }
        env.notifications.onOpen = { [weak self] link in self?.open(link) }
        env.notifications.onOpenKind = { [weak self] kind in
            switch kind {
            case "chat_message", "announcement", "chat_reaction": self?.tab = .chat
            case "photos_added", "photos_expiring": self?.tab = .photos
            case "itinerary_updated", "plan_reminder": self?.tab = .plan
            default: self?.tab = .money
            }
        }
        env.notifications.onAlarm = { [weak self] event in self?.handleAlarmNotification(event) }
        env.notifications.onToken = { [weak self] token in
            guard let self else { return }
            Task { try? await self.env.backend.account.registerDevice(token: token, environment: self.env.config.apnsEnvironment,
                                                                      bundleID: Bundle.main.bundleIdentifier ?? "", appVersion: Bundle.main.appVersion) }
        }
    }

    private func apply(_ state: AuthState) async {
        let previous = authState.userID
        authState = state
        switch state {
        case .unknown:
            phase = .launching
        case .signedOut:
            if previous != nil { await env.store.wipeLocalData(); env.chat.wipe(); env.photos.wipe() }
            env.nearby.stop()
            profile = nil
            env.store.currentUserID = nil
            phase = .signedOut
        case .signedIn(let userID, _):
            guard previous != userID else { return }
            if let previous, previous != userID { await env.store.wipeLocalData() }
            env.store.currentUserID = userID
            profile = try? await env.store.local.value(Profile.self, forKey: "profile")
            do {
                let fresh = try await env.backend.account.fetchProfile()
                profile = fresh
                try? await env.store.local.setValue(fresh, forKey: "profile")
            } catch {
                Log.auth.error("Profile fetch failed: \(error.asAppError.title, privacy: .public)")
            }
            phase = (profile?.onboardedAt == nil && !isDemo) ? .needsProfile : .ready
            if phase == .needsProfile, let crew = pendingCrew {
                pendingCrew = nil
                await completeProfile(name: crew.name, emoji: crew.emoji, currency: .usd)
            }
            await env.store.start()
            Task { await alarms.refreshAll() }
            await env.notifications.refreshAuthorization()
            if BuildFlavor.isCrew {
                await env.notifications.scheduleWakeReminders(enabled: UserDefaults.standard.object(forKey: "trip.wakeReminders") as? Bool ?? true)
            }
            if let preferences = try? await env.backend.account.fetchNotificationPreferences() {
                await env.notifications.scheduleDailyReminders(for: env.store.activeTrips, enabled: preferences.dailyReminder)
            }
            Task { await refreshAllPlanReminders() }
            // On the trip list, follow the icon of the trip happening today (an open trip's view handles its own).
            if openTripID == nil { Task { await TripAppIconFollower.apply(trips: store.allTrips) } }
            if let link = pendingLink ?? Self.savedInvite() { pendingLink = nil; open(link) }
            processSharedInbox()
        }
    }

    // MARK: Demo mode

    func enterDemoMode(seeded: Bool = true) async {
        guard let demo = env.demoBackend else {
            presentedError = .notConfigured
            return
        }
        isDemo = true
        if seeded { await DemoData.seed(demo.server) }
        await demo.signInDemo()
    }

    // MARK: Crew trip (crew build only)

    private(set) var crewJoinError: String?

    /// Links this account to its person on the built-in Puerto Rico trip, then syncs. Idempotent.
    func joinCrewTrip() async {
        guard BuildFlavor.isCrew, phase == .ready, let name = UserDefaults.standard.string(forKey: Self.crewNameKey) ?? profile?.displayName else { return }
        crewJoinError = nil
        do {
            _ = try await env.backend.trips.joinCrewTrip(name: name, code: env.config.crewJoinCode)
            await store.syncNow()
        } catch {
            // Offline with a cached trip is fine; only surface the error when there's nothing to show.
            if store.trip(CrewMember.tripID) == nil { crewJoinError = error.asAppError.message }
        }
    }

    // MARK: Nearby phones

    /// Starts Bluetooth/peer Wi-Fi once signed in. Phones with Apple Intelligence offer to read receipts for others.
    func startNearby() {
        guard phase == .ready, let userID = authState.userID else { return }
        let name = profile?.displayName ?? "Phone"
        env.chat.userID = userID
        env.chat.displayName = name
        env.photos.userID = userID
        env.photos.displayName = name
        env.photos.knownTrips = { [weak self] in Set(self?.store.trips.map(\.trip.id) ?? []) }
        env.photos.scheduleOvernightSync()
        if BuildFlavor.isCrew { env.location.tripID = CrewMember.tripID }
        guard !ProcessInfo.processInfo.arguments.contains("-uiTesting") else { return }
        eggs.appOpened()
        env.location.resume()
        // Crew: ask at once. Public: ask only once the person is in a trip, so the prompt has context.
        if BuildFlavor.isCrew || !store.trips.isEmpty { requestNotificationsIfNeeded() }
        if OnDeviceReceiptAI.isAvailable {
            env.nearby.parseHandler = { lines, currency in await OnDeviceReceiptAI.structure(lines: lines, currency: currency) }
        }
        if env.nearby.isRunning { env.nearby.stop() }   // restart so peers see the current name
        env.nearby.start(displayName: name)
    }

    /// Asks once for notification permission (splits, payments, chat, photos); registers the device for push.
    func requestNotificationsIfNeeded() {
        guard !ProcessInfo.processInfo.arguments.contains("-uiTesting") else { return }
        Task { if env.notifications.authorization == .notDetermined { _ = await env.notifications.requestPermission() } }
    }

    // MARK: Crew sign-in

    static let crewNameKey = "crew.name"

    func signIn(as crew: CrewMember) async {
        UserDefaults.standard.set(crew.name, forKey: Self.crewNameKey)
        pendingCrew = crew
        do { try await env.backend.auth.signInAnonymously() } catch {
            pendingCrew = nil
            presentedError = error.asAppError
        }
    }

    // MARK: Profile

    func completeProfile(name: String, emoji: String?, currency: CurrencyCode) async {
        do {
            let updated = try await env.backend.account.updateProfile(displayName: name, avatarEmoji: emoji, defaultCurrency: currency)
            profile = updated
            try? await env.store.local.setValue(updated, forKey: "profile")
            phase = .ready
        } catch {
            presentedError = error.asAppError
        }
    }

    // MARK: Links

    func handle(url: URL) {
        if url.scheme == "asraysplit", url.host == "auth-callback" {
            Task {
                do {
                    let handled = try await env.backend.auth.handleAuthCallback(url)
                    if handled, url.path == "/reset" { needsNewPassword = true }
                } catch { presentedError = error.asAppError }
            }
            return
        }
        guard let link = DeepLink.parse(url, inviteHost: env.config.inviteHost) else {
            show(Toast(message: String(localized: "That link isn’t supported."), style: .warning))
            return
        }
        open(link)
    }

    func open(_ link: DeepLink) {
        guard phase == .ready else { pendingLink = link; return }
        switch link {
        case .join(let secret):
            if !BuildFlavor.isCrew { sheet = .join(secret: secret) }
        case .trip(let trip):
            openTrip(trip)
        case .expense(let trip, let expense):
            openTrip(trip, path: [.expense(trip, expense)])
        case .balances(let trip):
            openTrip(trip, path: [.balances(trip)])
        case .authCallback(let url):
            handle(url: url)
        }
    }

    /// Shows a trip's tabs (the crew build's tabs are always its one trip) on the Money tab, with `path` pushed.
    func openTrip(_ trip: TripID, path: [Route] = [], tab: AppTab = .money) {
        if !BuildFlavor.isCrew { openTripID = trip }
        self.tab = tab
        self.path = path
    }

    /// Back to the trip list.
    func closeTrip() {
        openTripID = nil
        path = []
        tab = .money
    }

    /// Navigation from the trip list: pushing a trip opens its tabs instead of a page on the list's stack.
    var tripListPath: [Route] {
        get { openTripID == nil ? path : [] }
        set {
            if case .trip(let trip)? = newValue.first { openTrip(trip, path: Array(newValue.dropFirst())) } else { path = newValue }
        }
    }

    // MARK: Alarms

    /// A tapped alarm notification or push: "I'm up", snooze, or open the trip's alarms.
    func handleAlarmNotification(_ event: NotificationCoordinator.AlarmEvent) {
        switch event.action {
        case .imUp:
            if let occurrence = event.occurrence { Task { await alarms.acknowledge(alarmID: event.alarmID, tripID: event.tripID, occurrence: occurrence) } }
        case .snooze:
            if let occurrence = event.occurrence { Task { await alarms.snooze(alarmID: event.alarmID, tripID: event.tripID, occurrence: occurrence) } }
        case .open:
            // Opening a ringing alarm counts as being awake.
            if let occurrence = event.occurrence { Task { await alarms.acknowledge(alarmID: event.alarmID, tripID: event.tripID, occurrence: occurrence) } }
            openTrip(event.tripID, path: [.alarms(event.tripID)], tab: BuildFlavor.isCrew ? .money : .plan)
            Task { await alarms.refresh(tripID: event.tripID) }
        }
    }

    // MARK: Shared items (Share Extension)

    /// Imports the oldest item shared from another app (receipt photo, PDF or Uber/Lyft receipt text)
    /// and opens its review. Called when the app becomes active.
    func processSharedInbox(inbox: SharedInbox? = SharedInbox.shared()) {
        guard phase == .ready, sheet == nil, let inbox, let item = inbox.items().first else { return }
        guard let trip = env.store.trip(item.tripId) ?? env.store.activeTrips.first else {
            show(Toast(message: String(localized: "Create a trip first, then share the receipt again."), style: .warning))
            return
        }
        defer { inbox.remove(item) }
        do {
            let jobID: UUID
            if let data = inbox.data(for: item) {
                jobID = try env.scanner.start(fileData: data, contentType: item.contentType.flatMap { UTType($0) }, trip: trip)
            } else if let text = item.text {
                jobID = try env.scanner.start(text: text, trip: trip)
            } else {
                return
            }
            sheet = .reviewScan(trip.id, jobID: jobID)
        } catch {
            show(Toast(message: (error as? LocalizedError)?.errorDescription ?? String(localized: "That shared item couldn’t be read."), style: .warning))
        }
    }

    // MARK: Feedback

    func show(_ toast: Toast) { self.toast = toast }
    func report(_ error: Error) {
        let appError = error.asAppError
        guard appError != .cancelled else { return }
        if appError == .offline { show(Toast(message: appError.message, style: .warning)) } else { presentedError = appError }
    }

    // MARK: Account

    /// Signs out after the caller has confirmed losing `unsyncedCount` pending changes.
    func signOut() async {
        env.location.stopSharing()
        if let token = env.notifications.deviceToken { try? await env.backend.account.unregisterDevice(token: token) }
        await alarms.wipe()
        env.notifications.cancelAllLocal()
        do { try await env.backend.auth.signOut() } catch { Log.auth.error("Sign out failed; clearing local session anyway") }
        await env.store.wipeLocalData()
        isDemo = false
        openTripID = nil
        path = []
        await apply(.signedOut)
    }

    func deleteAccount(appleAuthorizationCode: String?) async throws {
        try await env.backend.account.deleteAccount(appleAuthorizationCode: appleAuthorizationCode)
        env.location.stopSharing()
        await alarms.wipe()
        env.notifications.cancelAllLocal()
        await env.store.wipeLocalData()
        isDemo = false
        openTripID = nil
        path = []
        await apply(.signedOut)
    }
}

extension Bundle {
    var appVersion: String? {
        guard let version = infoDictionary?["CFBundleShortVersionString"] as? String else { return nil }
        return "\(version) (\(infoDictionary?["CFBundleVersion"] as? String ?? "0"))"
    }
}
