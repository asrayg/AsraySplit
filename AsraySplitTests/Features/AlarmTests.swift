import XCTest
@testable import AsraySplit

/// Records what would be put on the phone.
@MainActor
final class RecordingAlarmScheduler: AlarmScheduling {
    var rings: [AlarmPlanner.Ring] = []
    var stopped: [(UUID, Date)] = []
    var cancelledAll = 0
    var loudness: AlarmLoudness { .notification }
    var ringLimit: Int { 20 }
    func requestAuthorization() async -> Bool { true }
    func replace(with rings: [AlarmPlanner.Ring]) async { self.rings = rings }
    func cancelAll() async { rings = []; cancelledAll += 1 }
    func stopFollowUps(alarmID: UUID, occurrence: Date) async { stopped.append((alarmID, occurrence)) }
    func snooze(_ ring: AlarmPlanner.Ring, minutes: Int) async {}
}

final class AlarmPlannerTests: XCTestCase {
    private func alarm(_ time: String, date: String? = nil, repeats: [Int] = [], tz: String, kind: TripAlarm.Kind = .personal,
                       owner: UserID = UUID(), targets: [UserID]? = nil, targetAll: Bool = false) -> TripAlarm {
        TripAlarm(id: UUID(), tripId: UUID(), createdBy: owner, kind: kind, label: "Shuttle", note: nil, alarmDate: date, alarmTime: time,
                  repeatDays: repeats, timezone: tz, sound: .beacon, targetAll: targetAll, targetUserIds: targets ?? [owner],
                  enabled: true, revision: 1, createdAt: nil, updatedAt: nil)
    }

    private func utc(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    func testOneOffRingsAtTheTripsWallClockNotThePhones() {
        // 5:30 in Tokyo on Dec 20 is 20:30 UTC on Dec 19, whatever zone the phone is in.
        let a = alarm("05:30", date: "2026-12-20", tz: "Asia/Tokyo")
        let rings = AlarmPlanner.rings(of: a, after: utc("2026-12-17T00:00:00Z"))
        XCTAssertEqual(rings.map(\.fireDate), [utc("2026-12-19T20:30:00Z")])
        XCTAssertTrue(AlarmPlanner.rings(of: a, after: utc("2026-12-19T20:30:00Z")).isEmpty, "past alarms don't ring")
    }

    func testRepeatsKeepWallClockTimeAcrossDST() {
        // US DST starts Sun 14 Mar 2027. A 7:00 every-day alarm stays 7:00 local: 12:00Z before, 11:00Z after.
        let a = alarm("07:00", repeats: Array(1...7), tz: "America/New_York")
        let rings = AlarmPlanner.rings(of: a, after: utc("2027-03-12T13:00:00Z"), horizon: 4 * 86_400)
        XCTAssertEqual(rings.map(\.fireDate), [utc("2027-03-13T12:00:00Z"), utc("2027-03-14T11:00:00Z"),
                                              utc("2027-03-15T11:00:00Z"), utc("2027-03-16T11:00:00Z")])
    }

    func testSkippedDSTHourStillRingsThatMorning() {
        // 02:30 doesn't exist on 14 Mar 2027 in New York; the alarm rings at the next real time that day, never skipped.
        let a = alarm("02:30", date: "2027-03-14", tz: "America/New_York")
        let fire = try? XCTUnwrap(AlarmPlanner.rings(of: a, after: utc("2027-03-13T00:00:00Z")).first?.fireDate)
        XCTAssertNotNil(fire)
        if let fire {
            XCTAssertGreaterThanOrEqual(fire, utc("2027-03-14T07:00:00Z"))
            XCTAssertLessThanOrEqual(fire, utc("2027-03-14T07:30:00Z"))
        }
    }

    func testRepeatedDSTHourRingsOnce() {
        // 01:30 happens twice on 7 Nov 2027 in New York; ring the first one only.
        let a = alarm("01:30", repeats: [7], tz: "America/New_York")
        let rings = AlarmPlanner.rings(of: a, after: utc("2027-11-06T12:00:00Z"), horizon: 2 * 86_400)
        XCTAssertEqual(rings.map(\.fireDate), [utc("2027-11-07T05:30:00Z")])
    }

    func testWeekdayRepeatsUseISOWeekdays() {
        // Fri 18 Dec 2026 noon in London: weekday alarms next ring Mon 21, Tue 22.
        let a = alarm("06:00", repeats: [1, 2, 3, 4, 5], tz: "Europe/London")
        let rings = AlarmPlanner.rings(of: a, after: utc("2026-12-18T12:00:00Z"), horizon: 4.5 * 86_400)
        XCTAssertEqual(rings.map(\.fireDate), [utc("2026-12-21T06:00:00Z"), utc("2026-12-22T06:00:00Z")])
        XCTAssertEqual(AlarmPlanner.scheduleText(a, locale: Locale(identifier: "en_US")), "Weekdays")
    }

    func testPlanOnlyIncludesAlarmsForThatPersonAndSkipsMutedAndAcknowledged() {
        let me = UUID(), leader = UUID(), friend = UUID()
        let now = utc("2026-12-17T00:00:00Z")
        let mine = alarm("06:00", date: "2026-12-18", tz: "UTC", owner: me)
        let friendsPersonal = alarm("05:00", date: "2026-12-18", tz: "UTC", owner: friend)
        let forEveryone = alarm("07:00", date: "2026-12-18", tz: "UTC", kind: .group, owner: leader, targets: [], targetAll: true)
        let forFriendOnly = alarm("08:00", date: "2026-12-18", tz: "UTC", kind: .group, owner: leader, targets: [friend])
        var muted = alarm("09:00", date: "2026-12-18", tz: "UTC", kind: .group, owner: leader, targets: [me])
        muted.acks = [TripAlarmAck(userId: me, muted: true)]
        var acknowledged = alarm("10:00", date: "2026-12-18", tz: "UTC", kind: .group, owner: leader, targets: [me])
        acknowledged.acks = [TripAlarmAck(userId: me, muted: false, acknowledgedAt: now, acknowledgedOccurrence: utc("2026-12-18T10:00:00Z"))]
        var off = alarm("11:00", date: "2026-12-18", tz: "UTC", owner: me)
        off.enabled = false

        let plan = AlarmPlanner.plan([mine, friendsPersonal, forEveryone, forFriendOnly, muted, acknowledged, off], for: me, after: now, limit: 10)
        XCTAssertEqual(plan.map(\.alarmID), [mine.id, forEveryone.id])
        XCTAssertEqual(AlarmPlanner.plan([forFriendOnly, friendsPersonal], for: friend, after: now, limit: 10).map(\.alarmID),
                       [friendsPersonal.id, forFriendOnly.id])
        XCTAssertEqual(AlarmPlanner.plan([mine, forEveryone], for: me, after: now, limit: 1).count, 1, "respects the scheduler's budget")
    }

    func testDraftValidationAndPayload() {
        var draft = AlarmDraft(tripID: UUID(), kind: .group, timezone: "Asia/Tokyo", date: "2026-12-20")
        XCTAssertNotNil(draft.problem, "needs a name")
        draft.label = "  Airport shuttle  "
        draft.targetAll = false
        XCTAssertEqual(draft.problem, String(localized: "Choose who this alarm is for."))
        let target = UUID()
        draft.targetUserIds = [target]
        XCTAssertNil(draft.problem)
        draft.repeatDays = [1]
        XCTAssertNotNil(draft.problem, "a date and repeat days can't both be set")
        draft.alarmDate = nil
        let payload = draft.payload
        XCTAssertEqual(payload["label"], .string("Airport shuttle"))
        XCTAssertEqual(payload["alarm_date"], .null)
        XCTAssertEqual(payload["target_user_ids"], .array([.string(target.uuidString.lowercased())]))

        var personal = AlarmDraft(tripID: UUID(), kind: .personal, timezone: "UTC", date: "2026-12-20")
        personal.label = "Wake"
        personal.targetAll = true
        personal.targetUserIds = [target]
        XCTAssertEqual(personal.payload["target_all"], .bool(false), "personal alarms never target others")
        XCTAssertEqual(personal.payload["target_user_ids"], .array([]))
    }

    func testDecodesServerJSON() throws {
        let json = """
        {"id":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a01","trip_id":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a02",
         "created_by":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a03","kind":"group","label":"Shuttle","note":null,
         "alarm_date":"2026-12-20","alarm_time":"05:30","repeat_days":[],"timezone":"Asia/Tokyo","sound":"siren",
         "target_all":false,"target_user_ids":["8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a04"],"enabled":true,"revision":2,
         "created_at":"2026-12-17T01:02:03.123456+00:00","updated_at":"2026-12-17T01:02:03+00:00",
         "acks":[{"user_id":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a04","muted":false,"acknowledged_at":null,"acknowledged_occurrence":null}]}
        """
        let alarm = try JSONCoding.decoder.decode(TripAlarm.self, from: Data(json.utf8))
        XCTAssertEqual(alarm.sound, .siren)
        XCTAssertEqual(alarm.acks.count, 1)
        XCTAssertEqual(alarm.revision, 2)
    }
}

@MainActor
final class AlarmServerTests: XCTestCase {
    private struct Crew {
        let server: InMemoryServer
        let owner: Device
        let ben: Device
        let cleo: Device
        let trip: Trip
    }

    private func crew() async throws -> Crew {
        let server = InMemoryServer()
        let owner = try await Device(server: server, name: "Ana")
        let ben = try await Device(server: server, name: "Ben")
        let cleo = try await Device(server: server, name: "Cleo")
        var draft = TripDraft(); draft.name = "Kyoto"; draft.timezone = "Asia/Tokyo"
        let trip = try await owner.store.createTrip(draft)
        for device in [ben, cleo] {
            let invite = try await owner.backend.createInvite(tripID: trip.id, role: .member, expiresInHours: 24, maxUses: 1, participantID: nil)
            _ = try await device.store.acceptInvite(secret: invite.code, claim: nil)
        }
        return Crew(server: server, owner: owner, ben: ben, cleo: cleo, trip: try await owner.backend.fetchTrip(trip.id))
    }

    private func draft(_ trip: Trip, _ kind: TripAlarm.Kind, targets: [UserID]? = nil) -> AlarmDraft {
        var d = AlarmDraft(tripID: trip.id, kind: kind, timezone: trip.timezone, date: "2027-01-05")
        d.label = kind == .group ? "Airport shuttle 5:30!" : "Wake up"
        d.alarmTime = "05:30"
        if let targets { d.targetAll = false; d.targetUserIds = targets }
        return d
    }

    func testMembersCanOnlyMakePersonalAlarmsAndTheyStayPrivate() async throws {
        let c = try await crew()
        do {
            _ = try await c.ben.backend.saveAlarm(draft(c.trip, .group), expectedRevision: 0)
            XCTFail("members can't set group alarms")
        } catch AppError.notAuthorized(let code) { XCTAssertEqual(code, "admin_required") }

        var sneaky = draft(c.trip, .personal)
        sneaky.targetUserIds = [c.cleo.userID]
        let mine = try await c.ben.backend.saveAlarm(sneaky, expectedRevision: 0)
        XCTAssertEqual(mine.targetUserIds, [c.ben.userID], "personal alarms are only ever for their creator")
        let bensList = try await c.ben.backend.listAlarms(tripID: c.trip.id)
        XCTAssertEqual(bensList.map(\.id), [mine.id])
        let ownersList = try await c.owner.backend.listAlarms(tripID: c.trip.id)
        XCTAssertTrue(ownersList.isEmpty, "not even the owner sees someone's personal alarm")
        do {
            try await c.owner.backend.deleteAlarm(id: mine.id)
            XCTFail("owners can't delete someone's personal alarm")
        } catch AppError.notFound {}
    }

    func testLeaderAlarmForOnePersonIsSeenByThemNotOthers() async throws {
        let c = try await crew()
        let alarm = try await c.owner.backend.saveAlarm(draft(c.trip, .group, targets: [c.ben.userID]), expectedRevision: 0)
        let bensList = try await c.ben.backend.listAlarms(tripID: c.trip.id)
        let cleosList = try await c.cleo.backend.listAlarms(tripID: c.trip.id)
        XCTAssertEqual(bensList.map(\.id), [alarm.id])
        XCTAssertTrue(cleosList.isEmpty)
        do {
            _ = try await c.cleo.backend.setAlarmAck(id: alarm.id, muted: true, acknowledged: nil, occurrence: nil)
            XCTFail("non-targets can't touch it")
        } catch AppError.notFound {}
        do {
            try await c.ben.backend.deleteAlarm(id: alarm.id)
            XCTFail("targets can't delete the leader's alarm")
        } catch AppError.notAuthorized(let code) { XCTAssertEqual(code, "admin_required") }
    }

    func testTargetsMuteAndAcknowledgeTheirOwnInstanceAndLeaderSeesIt() async throws {
        let c = try await crew()
        let alarm = try await c.owner.backend.saveAlarm(draft(c.trip, .group), expectedRevision: 0)
        let occurrence = Date(timeIntervalSince1970: 1_800_000_000)
        let bens = try await c.ben.backend.setAlarmAck(id: alarm.id, muted: nil, acknowledged: true, occurrence: occurrence)
        XCTAssertEqual(bens.acks.map(\.userId), [c.ben.userID], "people only see their own state")
        _ = try await c.cleo.backend.setAlarmAck(id: alarm.id, muted: true, acknowledged: nil, occurrence: nil)
        let leaderView = try await c.owner.backend.listAlarms(tripID: c.trip.id).first
        XCTAssertEqual(leaderView?.acks.count, 2, "the leader sees everyone's state")
        XCTAssertEqual(leaderView?.ack(for: c.ben.userID)?.acknowledgedOccurrence, occurrence)
        XCTAssertEqual(leaderView?.ack(for: c.cleo.userID)?.muted, true)

        // Changing the alarm asks for everyone's attention again.
        var edit = AlarmDraft(try XCTUnwrap(leaderView))
        edit.alarmTime = "05:00"
        let changed = try await c.owner.backend.saveAlarm(edit, expectedRevision: alarm.revision)
        XCTAssertEqual(changed.revision, alarm.revision + 1)
        XCTAssertTrue(changed.acks.allSatisfy { !$0.muted && $0.acknowledgedAt == nil })
    }

    func testIdempotencyAndRevisionConflicts() async throws {
        let c = try await crew()
        let d = draft(c.trip, .personal)
        let first = try await c.ben.backend.saveAlarm(d, expectedRevision: 0)
        let replay = try await c.ben.backend.saveAlarm(d, expectedRevision: 0)
        XCTAssertEqual(first, replay, "a retried create returns the same alarm")
        var different = d
        different.label = "Something else"
        do {
            _ = try await c.ben.backend.saveAlarm(different, expectedRevision: 0)
            XCTFail("an id can't be reused for a different alarm")
        } catch AppError.conflict(let code, _) { XCTAssertEqual(code, "idempotency_key_reused") }
        _ = try await c.ben.backend.saveAlarm(different, expectedRevision: 1)
        do {
            different.label = "Stale"
            _ = try await c.ben.backend.saveAlarm(different, expectedRevision: 1)
            XCTFail("stale revision")
        } catch AppError.conflict(let code, let current) {
            XCTAssertEqual(code, "revision_conflict")
            XCTAssertEqual(current, 2)
        }
        try await c.ben.backend.deleteAlarm(id: d.id)
        try await c.ben.backend.deleteAlarm(id: d.id) // deleting twice is fine
    }

    func testTargetsMustBeTripMembers() async throws {
        let c = try await crew()
        do {
            _ = try await c.owner.backend.saveAlarm(draft(c.trip, .group, targets: [UUID()]), expectedRevision: 0)
            XCTFail("strangers can't be targeted")
        } catch AppError.validation(let code, _) { XCTAssertEqual(code, "invalid_alarm") }
    }
}

@MainActor
final class AlarmCenterTests: XCTestCase {
    private func setUp(now: Date) async throws -> (leader: Device, ben: Device, trip: Trip, center: AlarmCenter, scheduler: RecordingAlarmScheduler) {
        let server = InMemoryServer()
        let leader = try await Device(server: server, name: "Ana")
        let ben = try await Device(server: server, name: "Ben")
        var draft = TripDraft(); draft.name = "Lisbon"; draft.timezone = "Europe/Lisbon"
        let trip = try await leader.store.createTrip(draft)
        let invite = try await leader.backend.createInvite(tripID: trip.id, role: .member, expiresInHours: 24, maxUses: 1, participantID: nil)
        _ = try await ben.store.acceptInvite(secret: invite.code, claim: nil)
        let scheduler = RecordingAlarmScheduler()
        let center = AlarmCenter(service: ben.backend.backend.alarms, scheduler: scheduler, cacheURL: nil, now: { now })
        let fresh = try await ben.backend.fetchTrip(trip.id)
        center.currentUser = { ben.userID }
        center.trips = { [fresh] }
        return (leader, ben, fresh, center, scheduler)
    }

    func testLeaderAlarmReachesTargetsPhoneAndDeleteCancelsIt() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let s = try await setUp(now: now)
        var draft = AlarmDraft(tripID: s.trip.id, kind: .group, timezone: "Europe/Lisbon", date: "2026-12-18")
        draft.label = "Tram 28"
        draft.alarmTime = "06:15"
        draft.targetAll = false
        draft.targetUserIds = [s.ben.userID]
        let alarm = try await s.leader.backend.saveAlarm(draft, expectedRevision: 0)

        await s.center.refresh(tripID: s.trip.id)
        XCTAssertEqual(s.scheduler.rings.map(\.alarmID), [alarm.id])
        XCTAssertEqual(s.scheduler.rings.first?.fireDate, ISO8601DateFormatter().date(from: "2026-12-18T06:15:00Z"))

        try await s.leader.backend.deleteAlarm(id: alarm.id)
        await s.center.refresh(tripID: s.trip.id)
        XCTAssertTrue(s.scheduler.rings.isEmpty, "a deleted alarm comes off the phone")
    }

    func testOfflineChangesRingNowAndSyncLater() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let s = try await setUp(now: now)
        await s.ben.setOnline(false)
        var draft = AlarmDraft(tripID: s.trip.id, kind: .personal, timezone: "Europe/Lisbon", date: "2026-12-19")
        draft.label = "Sunrise"
        let saved = try await s.center.save(draft, expectedRevision: 0)
        XCTAssertNil(saved, "queued while offline")
        XCTAssertEqual(s.center.pending.count, 1)
        await Task.yield(); await s.center.reschedule()
        XCTAssertEqual(s.scheduler.rings.map(\.alarmID), [draft.id], "it rings even before it syncs")

        await s.ben.setOnline(true)
        await s.center.refresh(tripID: s.trip.id)
        XCTAssertTrue(s.center.pending.isEmpty)
        let server = try await s.ben.backend.listAlarms(tripID: s.trip.id)
        XCTAssertEqual(server.map(\.id), [draft.id])
        XCTAssertNil(s.center.problems[s.trip.id])
    }

    func testImUpStopsFollowUpsAndMutingTakesItOffThePhone() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let s = try await setUp(now: now)
        var draft = AlarmDraft(tripID: s.trip.id, kind: .group, timezone: "Europe/Lisbon", date: "2026-12-18")
        draft.label = "Ferry"
        let alarm = try await s.leader.backend.saveAlarm(draft, expectedRevision: 0)
        await s.center.refresh(tripID: s.trip.id)
        let ring = try XCTUnwrap(s.scheduler.rings.first)

        await s.center.acknowledge(alarmID: alarm.id, tripID: s.trip.id, occurrence: ring.fireDate)
        XCTAssertEqual(s.scheduler.stopped.first?.0, alarm.id)
        XCTAssertTrue(s.scheduler.rings.isEmpty, "an acknowledged ring isn't rescheduled")
        let leaderView = try await s.leader.backend.listAlarms(tripID: s.trip.id)
        XCTAssertNotNil(leaderView.first?.ack(for: s.ben.userID)?.acknowledgedAt, "the leader sees Ben is up")

        let current = try XCTUnwrap(s.center.alarms(for: s.trip.id).first)
        try await s.center.setMuted(current, muted: true)
        XCTAssertTrue(s.scheduler.rings.isEmpty)
    }

    func testWipeOnSignOut() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-12-17T12:00:00Z")!
        let s = try await setUp(now: now)
        var draft = AlarmDraft(tripID: s.trip.id, kind: .personal, timezone: "Europe/Lisbon", date: "2026-12-19")
        draft.label = "Run"
        _ = try await s.center.save(draft, expectedRevision: 0)
        XCTAssertFalse(s.scheduler.rings.isEmpty)
        await s.center.wipe()
        XCTAssertTrue(s.scheduler.rings.isEmpty)
        XCTAssertTrue(s.center.alarms.isEmpty)
    }

    func testNotificationRequestsAreTimeSensitiveWithFollowUps() {
        let ring = AlarmPlanner.Ring(alarmID: UUID(), tripID: UUID(), fireDate: Date(timeIntervalSince1970: 1_800_000_000),
                                     label: "Shuttle", note: nil, sound: .siren)
        let requests = NotificationAlarmScheduler.requests(for: ring)
        XCTAssertEqual(requests.count, 4)
        XCTAssertTrue(requests.allSatisfy { $0.content.interruptionLevel == .timeSensitive })
        XCTAssertTrue(requests.allSatisfy { $0.content.categoryIdentifier == NotificationAlarmScheduler.category })
        XCTAssertEqual(Set(requests.map(\.identifier)).count, 4)
        let event = NotificationCoordinator.AlarmEvent.parse(requests[0].content.userInfo, actionIdentifier: NotificationAlarmScheduler.imUpAction)
        XCTAssertEqual(event?.alarmID, ring.alarmID)
        XCTAssertEqual(event?.occurrence, ring.fireDate)
        XCTAssertEqual(event?.action, .imUp)
        XCTAssertNotNil(Bundle.main.url(forResource: "alarm-siren", withExtension: "caf"), "alarm sounds are bundled")
    }
}
