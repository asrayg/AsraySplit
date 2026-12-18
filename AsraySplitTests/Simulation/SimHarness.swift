import Foundation
import UIKit
@testable import AsraySplit

// Two (or three) simulated phones sharing one in-memory server. Each phone runs the same client stack the app
// wires in `AppEnvironment` (TripStore → SyncEngine → Outbox → LocalStore, plus ChatStore and TripPhotoStore),
// with its own cache, clock skew, airplane-mode switch and scripted network faults.

/// Deterministic, seedable RNG (SplitMix64) so every scenario replays exactly.
struct SimRNG: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func chance(_ p: Double) -> Bool { Double.random(in: 0..<1, using: &self) < p }
    mutating func int(_ range: ClosedRange<Int>) -> Int { Int.random(in: range, using: &self) }
    mutating func pick<T>(_ items: [T]) -> T? { items.isEmpty ? nil : items[Int.random(in: 0..<items.count, using: &self)] }
}

/// Simulated wall clock shared by the server; phones read it with their own skew.
final class SimClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_797_000_000) // Dec 2026
    /// Time moves on a little every time anyone looks, like a real clock between two taps.
    var now: Date { lock.lock(); defer { lock.unlock() }; value = value.addingTimeInterval(0.01); return value }
    func advance(_ seconds: TimeInterval) { lock.lock(); value = value.addingTimeInterval(seconds); lock.unlock() }
}

/// What goes wrong with the next request from a phone.
enum SimFault: String, CaseIterable, Sendable {
    /// The request never reaches the server (dead zone).
    case unreachable
    /// The server commits, then the response is lost; the client must retry with the same idempotency key.
    case lostResponse
    /// A 503 before anything is committed.
    case serverError
}

/// One phone's connection to the shared server: its own airplane mode and scripted faults. Wraps the
/// demo backend for that phone's user so every service the stores use goes through the same gate.
final class PhoneLink: TripService, LedgerService, ChatService, PhotoService, ItineraryService, RealtimeService, @unchecked Sendable {
    let inner: InMemoryBackend
    private let lock = NSLock()
    private var online = true
    private var faults: [SimFault] = []
    private(set) var faultsFired: [SimFault] = []

    init(inner: InMemoryBackend) { self.inner = inner }

    func setOnline(_ value: Bool) { lock.lock(); online = value; lock.unlock() }
    func queue(_ fault: SimFault) { lock.lock(); faults.append(fault); lock.unlock() }
    func clearFaults() { lock.lock(); faults.removeAll(); lock.unlock() }

    private func admit() throws -> SimFault? {
        lock.lock(); defer { lock.unlock() }
        guard online else { throw AppError.offline }
        guard !faults.isEmpty else { return nil }
        let fault = faults.removeFirst()
        faultsFired.append(fault)
        return fault
    }

    private func call<T>(_ body: () async throws -> T) async throws -> T {
        switch try admit() {
        case .unreachable: throw AppError.offline
        case .serverError: throw AppError.server(message: "503")
        case .lostResponse:
            _ = try await body()
            throw AppError.offline
        case nil:
            return try await body()
        }
    }

    // TripService
    func fetchTrips() async throws -> [Trip] { try await call { try await inner.fetchTrips() } }
    func fetchTrip(_ id: TripID) async throws -> Trip { try await call { try await inner.fetchTrip(id) } }
    func createTrip(_ draft: TripDraft) async throws -> Trip { try await call { try await inner.createTrip(draft) } }
    func updateTrip(_ draft: TripDraft, expectedRevision: Int) async throws -> Trip { try await call { try await inner.updateTrip(draft, expectedRevision: expectedRevision) } }
    func setArchived(_ tripID: TripID, archived: Bool) async throws -> Trip { try await call { try await inner.setArchived(tripID, archived: archived) } }
    func deleteTrip(_ tripID: TripID) async throws { try await call { try await inner.deleteTrip(tripID) } }
    func addParticipant(tripID: TripID, participantID: ParticipantID, name: String) async throws -> Trip {
        try await call { try await inner.addParticipant(tripID: tripID, participantID: participantID, name: name) }
    }
    func renameParticipant(_ participantID: ParticipantID, name: String) async throws -> Trip { try await call { try await inner.renameParticipant(participantID, name: name) } }
    func createInvite(tripID: TripID, role: TripRole, expiresInHours: Int, maxUses: Int, participantID: ParticipantID?) async throws -> TripInvite {
        try await call { try await inner.createInvite(tripID: tripID, role: role, expiresInHours: expiresInHours, maxUses: maxUses, participantID: participantID) }
    }
    func revokeInvite(_ inviteID: UUID) async throws { try await call { try await inner.revokeInvite(inviteID) } }
    func previewInvite(secret: String) async throws -> InvitePreview { try await call { try await inner.previewInvite(secret: secret) } }
    func acceptInvite(secret: String, claimParticipantID: ParticipantID?) async throws -> Trip {
        try await call { try await inner.acceptInvite(secret: secret, claimParticipantID: claimParticipantID) }
    }
    func setMemberRole(tripID: TripID, userID: UserID, role: TripRole) async throws -> Trip { try await call { try await inner.setMemberRole(tripID: tripID, userID: userID, role: role) } }
    func removeMember(tripID: TripID, userID: UserID) async throws -> Trip { try await call { try await inner.removeMember(tripID: tripID, userID: userID) } }
    func transferOwnership(tripID: TripID, to userID: UserID) async throws -> Trip { try await call { try await inner.transferOwnership(tripID: tripID, to: userID) } }
    func leaveTrip(_ tripID: TripID, acknowledgeUnsettled: Bool) async throws { try await call { try await inner.leaveTrip(tripID, acknowledgeUnsettled: acknowledgeUnsettled) } }
    func setTripIcon(tripID: TripID, jpeg: Data?) async throws -> Trip { try await call { try await inner.setTripIcon(tripID: tripID, jpeg: jpeg) } }
    func downloadTripIcon(path: String) async throws -> Data { try await call { try await inner.downloadTripIcon(path: path) } }
    func joinCrewTrip(name: String, code: String) async throws -> Trip { try await call { try await inner.joinCrewTrip(name: name, code: code) } }

    // LedgerService
    func fetchExpenses(tripID: TripID, updatedAfter: Date?, afterID: ExpenseID?, limit: Int) async throws -> ExpensePage {
        try await call { try await inner.fetchExpenses(tripID: tripID, updatedAfter: updatedAfter, afterID: afterID, limit: limit) }
    }
    func createExpense(tripID: TripID, payload: Data) async throws -> Expense { try await call { try await inner.createExpense(tripID: tripID, payload: payload) } }
    func updateExpense(id: ExpenseID, expectedRevision: Int, payload: Data) async throws -> Expense {
        try await call { try await inner.updateExpense(id: id, expectedRevision: expectedRevision, payload: payload) }
    }
    func deleteExpense(id: ExpenseID, expectedRevision: Int) async throws -> Expense { try await call { try await inner.deleteExpense(id: id, expectedRevision: expectedRevision) } }
    func restoreExpense(id: ExpenseID, expectedRevision: Int) async throws -> Expense { try await call { try await inner.restoreExpense(id: id, expectedRevision: expectedRevision) } }
    func fetchSettlements(tripID: TripID) async throws -> [Settlement] { try await call { try await inner.fetchSettlements(tripID: tripID) } }
    func recordSettlement(tripID: TripID, payload: Data) async throws -> Settlement { try await call { try await inner.recordSettlement(tripID: tripID, payload: payload) } }
    func deleteSettlement(id: UUID, expectedRevision: Int) async throws -> Settlement { try await call { try await inner.deleteSettlement(id: id, expectedRevision: expectedRevision) } }
    func fetchBalances(tripID: TripID) async throws -> [ServerBalance] { try await call { try await inner.fetchBalances(tripID: tripID) } }
    func fetchSuggestedSettlements(tripID: TripID) async throws -> [SuggestedTransfer] { try await call { try await inner.fetchSuggestedSettlements(tripID: tripID) } }
    func fetchSummary(tripID: TripID) async throws -> TripSummary? { try await call { try await inner.fetchSummary(tripID: tripID) } }
    func fetchActivity(tripID: TripID, beforeID: Int64?, limit: Int) async throws -> [ActivityEvent] {
        try await call { try await inner.fetchActivity(tripID: tripID, beforeID: beforeID, limit: limit) }
    }
    func requestPaymentReminder(tripID: TripID, debtor: ParticipantID) async throws -> ReminderResult {
        try await call { try await inner.requestPaymentReminder(tripID: tripID, debtor: debtor) }
    }
    func parsePayments(tripID: TripID, text: String) async throws -> ParsedPayments {
        try await call { try await inner.parsePayments(tripID: tripID, text: text) }
    }

    // ChatService
    func listMessages(tripID: TripID) async throws -> [ChatMessage] { try await call { try await inner.listMessages(tripID: tripID) } }
    func postMessage(_ message: ChatMessage) async throws -> ChatMessage { try await call { try await inner.postMessage(message) } }
    func editMessage(id: UUID, body: String) async throws -> ChatMessage { try await call { try await inner.editMessage(id: id, body: body) } }
    func deleteMessage(id: UUID) async throws -> ChatMessage { try await call { try await inner.deleteMessage(id: id) } }
    func setReaction(messageID: UUID, emoji: String, on: Bool) async throws { try await call { try await inner.setReaction(messageID: messageID, emoji: emoji, on: on) } }
    func messageChanges(tripID: TripID) -> AsyncStream<Void> { AsyncStream { _ in } }

    // PhotoService
    func listPhotos(tripID: TripID) async throws -> [TripPhoto] { try await call { try await inner.listPhotos(tripID: tripID) } }
    func uploadPhoto(_ photo: TripPhoto, data: Data) async throws -> TripPhoto { try await call { try await inner.uploadPhoto(photo, data: data) } }
    func downloadPhoto(_ photo: TripPhoto) async throws -> Data { try await call { try await inner.downloadPhoto(photo) } }

    // ItineraryService
    func fetchItinerary(tripID: TripID) async throws -> TripItinerary { try await call { try await inner.fetchItinerary(tripID: tripID) } }
    func saveItinerary(_ save: ItinerarySave, expectedRevision: Int) async throws -> TripItinerary {
        try await call { try await inner.saveItinerary(save, expectedRevision: expectedRevision) }
    }
    func parseItinerary(tripID: TripID, text: String) async throws -> [ItineraryDay] {
        try await call { try await inner.parseItinerary(tripID: tripID, text: text) }
    }

    // RealtimeService: scripted runs sync explicitly, so no push channel.
    func changes(tripID: TripID) -> AsyncStream<Void> { AsyncStream { _ in } }
}

/// One simulated iPhone.
@MainActor
final class SimPhone {
    let name: String
    let userID: UserID
    let link: PhoneLink
    let network = ManualNetworkStatus()
    let clock: SimClock
    let skew: TimeInterval
    private let scope = UUID().uuidString
    private let directory: URL
    private(set) var store: TripStore
    private(set) var chat: ChatStore
    private(set) var photos: TripPhotoStore
    let defaults: UserDefaults
    private let defaultsSuite: String

    var now: Date { clock.now.addingTimeInterval(skew) }

    init(name: String, server: InMemoryServer, clock: SimClock, skew: TimeInterval) async {
        self.name = name
        self.clock = clock
        self.skew = skew
        userID = UUID()
        await server.ensureProfile(userID, name: name)
        link = PhoneLink(inner: InMemoryBackend(server: server, userID: userID, displayName: name))
        directory = FileManager.default.temporaryDirectory.appending(path: "sim-\(scope)")
        defaultsSuite = "sim-\(scope)"
        defaults = UserDefaults(suiteName: defaultsSuite)!
        (store, chat, photos) = (TripStore(local: LocalStore.ephemeral(), backend: Self.backend(link), network: network), ChatStore(service: link, nearby: nil, cacheURL: nil), TripPhotoStore(service: link, nearby: nil, directory: directory, defaults: defaults, filterManifest: nil, filterRenderer: { nil }))
        boot()
    }

    static func backend(_ link: PhoneLink) -> Backend {
        Backend(kind: .demo, auth: link.inner, trips: link, ledger: link, receipts: link.inner, account: link.inner, rates: link.inner,
                realtime: link, chat: link, photos: link, locations: link.inner, itinerary: link)
    }

    /// Builds the client from what's persisted on "disk" (SwiftData scope, chat cache, photo folder) — a cold launch.
    private func boot() {
        let clock = clock, skew = skew
        let now: @Sendable () -> Date = { clock.now.addingTimeInterval(skew) }
        store = TripStore(local: LocalStore(modelContainer: LocalStore.ephemeralContainer, scope: scope), backend: Self.backend(link), network: network, now: now)
        store.currentUserID = userID
        store.drainsAfterWrites = false
        chat = ChatStore(service: link, nearby: nil, cacheURL: directory.appending(path: "chat.json"), defaults: defaults, now: now)
        chat.userID = userID
        chat.displayName = name
        photos = TripPhotoStore(service: link, nearby: nil, directory: directory.appending(path: "photos"), defaults: defaults,
                                filterManifest: nil, filterRenderer: { nil })
        photos.userID = userID
        photos.displayName = name
    }

    /// Kill the app and relaunch it.
    func restart() async {
        store.stop()
        boot()
        await store.reload()
    }

    func setOnline(_ online: Bool) {
        link.setOnline(online)
        network.set(online: online)
    }

    func tearDown() async {
        store.stop()
        await store.wipeLocalData()
        chat.wipe()
        photos.wipe()
        try? FileManager.default.removeItem(at: directory)
        UserDefaults.standard.removePersistentDomain(forName: defaultsSuite)
    }
}
