import Foundation
import Observation

/// Keeps every phone's alarms in step with the server and on the phone's clock.
///
/// - The server is the source of truth; a small on-disk cache lets alarms keep ringing offline and after a
///   restart, and changes made offline wait in `pending` and are sent (idempotently) when the phone is back.
/// - After every change it re-plans the rings for the signed-in person across their trips and hands them to
///   the scheduler (system alarms on iOS 26+, alarm notifications before that).
@MainActor
@Observable
final class AlarmCenter {
    enum Change: Codable, Equatable, Sendable {
        case save(AlarmDraft, expectedRevision: Int)
        case delete(id: UUID, tripID: TripID)
        case ack(id: UUID, tripID: TripID, muted: Bool?, acknowledged: Bool?, occurrence: Date?)

        var tripID: TripID {
            switch self {
            case .save(let draft, _): draft.tripID
            case .delete(_, let tripID), .ack(_, let tripID, _, _, _): tripID
            }
        }
    }

    private struct Cache: Codable {
        var alarms: [TripID: [TripAlarm]]
        var pending: [Change]
    }

    private(set) var alarms: [TripID: [TripAlarm]] = [:]
    private(set) var pending: [Change] = []
    /// A sync problem worth showing on the trip's alarm screen (e.g. a queued change was rejected).
    private(set) var problems: [TripID: String] = [:]
    private(set) var lastSynced: [TripID: Date] = [:]

    private let service: any AlarmService
    let scheduler: any AlarmScheduling
    private let cacheURL: URL?
    private let now: () -> Date
    /// The signed-in person, and the trips whose alarms should ring (active, not archived).
    var currentUser: () -> UserID? = { nil }
    var trips: () -> [Trip] = { [] }

    init(service: any AlarmService, scheduler: any AlarmScheduling, cacheURL: URL?, now: @escaping () -> Date = { Date() }) {
        self.service = service
        self.scheduler = scheduler
        self.cacheURL = cacheURL
        self.now = now
        loadCache()
    }

    static func defaultCacheURL() -> URL {
        URL.applicationSupportDirectory.appending(path: "Alarms", directoryHint: .isDirectory).appending(path: "alarms.json")
    }

    var loudness: AlarmLoudness { scheduler.loudness }

    func alarms(for tripID: TripID) -> [TripAlarm] { alarms[tripID] ?? [] }
    func hasPendingChanges(_ alarmID: UUID) -> Bool {
        pending.contains {
            switch $0 {
            case .save(let draft, _): draft.id == alarmID
            case .delete(let id, _), .ack(let id, _, _, _, _): id == alarmID
            }
        }
    }

    // MARK: Sync

    /// Sends waiting changes, re-reads the trip's alarms and reschedules. Offline keeps the cache.
    func refresh(tripID: TripID) async {
        await flush(tripID: tripID)
        do {
            var fresh = try await service.listAlarms(tripID: tripID)
            for change in pending where change.tripID == tripID { apply(change, to: &fresh) }
            alarms[tripID] = fresh
            lastSynced[tripID] = now()
            if !pending.contains(where: { $0.tripID == tripID }), problems[tripID] == AppError.offline.message { problems[tripID] = nil }
        } catch {
            let appError = error.asAppError
            if appError == .notAuthorized(code: "not_trip_member") { alarms[tripID] = nil }
            else if !appError.isTransient { problems[tripID] = appError.message }
        }
        saveCache()
        await reschedule()
    }

    func refreshAll() async {
        let ids = Set(trips().map(\.id)).union(alarms.keys)
        for id in ids { await refresh(tripID: id) }
    }

    /// Re-plans rings for the current person and hands them to the scheduler.
    func reschedule() async {
        let user = currentUser()
        let active = Set(trips().filter { !$0.isArchived }.map(\.id))
        let all = alarms.filter { active.contains($0.key) }.values.flatMap { $0 }
        let rings = AlarmPlanner.plan(all, for: user, after: now(), limit: scheduler.ringLimit)
        await scheduler.replace(with: rings)
    }

    /// Follows server changes for a trip while the caller's task runs.
    func watch(tripID: TripID) async {
        for await _ in service.alarmChanges(tripID: tripID) {
            await refresh(tripID: tripID)
        }
    }

    // MARK: Changes

    /// Saves an alarm. Offline (or on a server hiccup) the change waits and the alarm is scheduled right away.
    @discardableResult
    func save(_ draft: AlarmDraft, expectedRevision: Int) async throws -> TripAlarm? {
        if let problem = draft.problem { throw AppError.validation(code: "invalid_alarm", message: problem) }
        do {
            let saved = try await service.saveAlarm(draft, expectedRevision: expectedRevision)
            upsert(saved)
            saveCache()
            await reschedule()
            return saved
        } catch let error where error.asAppError.isTransient {
            enqueue(.save(draft, expectedRevision: expectedRevision))
            return nil
        }
    }

    func delete(_ alarm: TripAlarm) async throws {
        do {
            try await service.deleteAlarm(id: alarm.id)
            remove(alarm.id, tripID: alarm.tripId)
            saveCache()
            await reschedule()
        } catch let error where error.asAppError.isTransient {
            enqueue(.delete(id: alarm.id, tripID: alarm.tripId))
        }
    }

    /// Mute or unmute an alarm on my phone only.
    func setMuted(_ alarm: TripAlarm, muted: Bool) async throws {
        try await sendAck(.ack(id: alarm.id, tripID: alarm.tripId, muted: muted, acknowledged: nil, occurrence: nil))
    }

    /// "I'm up": stops this ring's follow-ups and tells the leader.
    func acknowledge(alarmID: UUID, tripID: TripID, occurrence: Date) async {
        await scheduler.stopFollowUps(alarmID: alarmID, occurrence: occurrence)
        try? await sendAck(.ack(id: alarmID, tripID: tripID, muted: nil, acknowledged: true, occurrence: occurrence))
    }

    func snooze(alarmID: UUID, tripID: TripID, occurrence: Date, minutes: Int = 5) async {
        guard let alarm = alarms(for: tripID).first(where: { $0.id == alarmID }) else { return }
        let ring = AlarmPlanner.Ring(alarmID: alarmID, tripID: tripID, fireDate: occurrence, label: alarm.label, note: alarm.note, sound: alarm.sound)
        await scheduler.snooze(ring, minutes: minutes)
    }

    /// The most recent ring in the last two hours that I haven't said "I'm up" to.
    func unacknowledgedRing(_ alarm: TripAlarm, user: UserID?) -> Date? {
        guard AlarmRules.rings(alarm, for: user) else { return nil }
        let window = now().addingTimeInterval(-2 * 3600)
        let recent = AlarmPlanner.rings(of: alarm, after: window, horizon: 2 * 3600).map(\.fireDate).filter { $0 <= now() }.last
        guard let recent else { return nil }
        if let acked = alarm.ack(for: user)?.acknowledgedOccurrence, acked >= recent { return nil }
        return recent
    }

    /// Signing out: forget everything and take the alarms off the phone.
    func wipe() async {
        alarms = [:]
        pending = []
        problems = [:]
        lastSynced = [:]
        if let cacheURL { try? FileManager.default.removeItem(at: cacheURL) }
        await scheduler.cancelAll()
    }

    private func sendAck(_ change: Change) async throws {
        guard case .ack(let id, _, let muted, let acknowledged, let occurrence) = change else { return }
        do {
            let saved = try await service.setAlarmAck(id: id, muted: muted, acknowledged: acknowledged, occurrence: occurrence)
            upsert(saved)
            saveCache()
            await reschedule()
        } catch let error where error.asAppError.isTransient {
            enqueue(change)
        }
    }

    private func enqueue(_ change: Change) {
        pending.append(change)
        var list = alarms[change.tripID] ?? []
        apply(change, to: &list)
        alarms[change.tripID] = list
        problems[change.tripID] = AppError.offline.message
        saveCache()
        Task { await reschedule() }
    }

    /// Sends waiting changes in order. Stops at the first network failure; drops (and reports) rejected ones.
    private func flush(tripID: TripID) async {
        var remaining: [Change] = []
        var stopped = false
        for change in pending {
            guard change.tripID == tripID, !stopped else { remaining.append(change); continue }
            do {
                switch change {
                case .save(let draft, let revision): upsert(try await service.saveAlarm(draft, expectedRevision: revision))
                case .delete(let id, let tripID): try await service.deleteAlarm(id: id); remove(id, tripID: tripID)
                case .ack(let id, _, let muted, let acknowledged, let occurrence):
                    upsert(try await service.setAlarmAck(id: id, muted: muted, acknowledged: acknowledged, occurrence: occurrence))
                }
            } catch {
                let appError = error.asAppError
                if appError.isTransient {
                    stopped = true
                    remaining.append(change)
                } else {
                    problems[tripID] = String(localized: "An alarm change couldn’t be saved: \(appError.message)")
                }
            }
        }
        pending = remaining
        if !pending.contains(where: { $0.tripID == tripID }), problems[tripID] == AppError.offline.message { problems[tripID] = nil }
    }

    /// Shows a waiting change locally so the screen and the phone's alarms reflect it immediately.
    private func apply(_ change: Change, to list: inout [TripAlarm]) {
        let me = currentUser()
        switch change {
        case .save(let draft, let revision):
            let existing = list.first { $0.id == draft.id }
            let trimmed = draft.note.trimmingCharacters(in: .whitespacesAndNewlines)
            let alarm = TripAlarm(id: draft.id, tripId: draft.tripID, createdBy: existing?.createdBy ?? me ?? UUID(), kind: draft.kind,
                                  label: draft.label.trimmingCharacters(in: .whitespacesAndNewlines), note: trimmed.isEmpty ? nil : trimmed,
                                  alarmDate: draft.alarmDate, alarmTime: draft.alarmTime, repeatDays: draft.repeatDays.sorted(),
                                  timezone: draft.timezone, sound: draft.sound,
                                  targetAll: draft.kind == .group && draft.targetAll,
                                  targetUserIds: draft.kind == .personal ? [me].compactMap { $0 } : (draft.targetAll ? [] : draft.targetUserIds),
                                  enabled: draft.enabled, revision: max(revision, 1), createdAt: existing?.createdAt, updatedAt: now(),
                                  acks: existing?.acks ?? [])
            list.removeAll { $0.id == draft.id }
            list.append(alarm)
        case .delete(let id, _):
            list.removeAll { $0.id == id }
        case .ack(let id, _, let muted, let acknowledged, let occurrence):
            guard let index = list.firstIndex(where: { $0.id == id }), let me else { return }
            var ack = list[index].ack(for: me) ?? TripAlarmAck(userId: me, muted: false)
            if let muted { ack.muted = muted }
            if let acknowledged {
                ack.acknowledgedAt = acknowledged ? now() : nil
                ack.acknowledgedOccurrence = acknowledged ? occurrence : nil
            }
            list[index].acks.removeAll { $0.userId == me }
            list[index].acks.append(ack)
        }
    }

    private func upsert(_ alarm: TripAlarm) {
        var list = alarms[alarm.tripId] ?? []
        list.removeAll { $0.id == alarm.id }
        list.append(alarm)
        alarms[alarm.tripId] = list
    }

    private func remove(_ id: UUID, tripID: TripID) {
        alarms[tripID]?.removeAll { $0.id == id }
    }

    // MARK: Cache

    private func loadCache() {
        guard let cacheURL, let data = try? Data(contentsOf: cacheURL),
              let cache = try? JSONCoding.decoder.decode(Cache.self, from: data) else { return }
        alarms = cache.alarms
        pending = cache.pending
    }

    private func saveCache() {
        guard let cacheURL else { return }
        do {
            try FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONCoding.encoder.encode(Cache(alarms: alarms, pending: pending))
            try data.write(to: cacheURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            Log.app.error("Alarm cache write failed")
        }
    }
}
