package com.asray.asraysplit.features

import com.asray.asraysplit.core.model.AlarmDraft
import com.asray.asraysplit.core.model.AlarmPlanner
import com.asray.asraysplit.core.model.AlarmSound
import com.asray.asraysplit.core.model.TripAlarm
import com.asray.asraysplit.core.model.TripAlarmAck
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.data.AlarmService
import com.asray.asraysplit.data.demo.DemoData
import com.asray.asraysplit.data.demo.InMemoryBackend
import com.asray.asraysplit.features.alarms.AlarmCenter
import com.asray.asraysplit.features.alarms.AlarmReadiness
import com.asray.asraysplit.features.alarms.AlarmScheduling
import kotlinx.coroutines.test.runTest
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.util.Locale
import java.util.UUID

class RecordingAlarmScheduler : AlarmScheduling {
    var rings: List<AlarmPlanner.Ring> = emptyList()
    val stopped = mutableListOf<Pair<UUID, Instant>>()
    override val ringLimit = 20
    override fun readiness() = AlarmReadiness(true, true, true)
    override fun replace(rings: List<AlarmPlanner.Ring>) { this.rings = rings }
    override fun stopFollowUps(alarmId: UUID, occurrence: Instant) { stopped += alarmId to occurrence }
    override fun snooze(ring: AlarmPlanner.Ring, minutes: Int) {}
    override fun cancelAll() { rings = emptyList() }
}

class AlarmPlannerTest {
    private fun alarm(time: String, date: String? = null, repeats: List<Int> = emptyList(), tz: String, kind: TripAlarm.Kind = TripAlarm.Kind.PERSONAL,
                      owner: UserID = UUID.randomUUID(), targets: List<UserID>? = null, targetAll: Boolean = false) =
        TripAlarm(UUID.randomUUID(), UUID.randomUUID(), owner, kind, "Shuttle", null, date, time, repeats, tz, AlarmSound.BEACON, targetAll, targets ?: listOf(owner))

    private fun utc(s: String) = Instant.parse(s)

    @Test fun oneOffRingsAtTheTripsWallClock() {
        val a = alarm("05:30", "2026-12-20", tz = "Asia/Tokyo")
        assertEquals(listOf(utc("2026-12-19T20:30:00Z")), AlarmPlanner.rings(a, utc("2026-12-17T00:00:00Z")).map { it.fireDate })
        assertTrue("past alarms don't ring", AlarmPlanner.rings(a, utc("2026-12-19T20:30:00Z")).isEmpty())
    }

    @Test fun repeatsKeepWallClockTimeAcrossDST() {
        val a = alarm("07:00", repeats = (1..7).toList(), tz = "America/New_York")
        assertEquals(listOf("2027-03-13T12:00:00Z", "2027-03-14T11:00:00Z", "2027-03-15T11:00:00Z", "2027-03-16T11:00:00Z").map(::utc),
            AlarmPlanner.rings(a, utc("2027-03-12T13:00:00Z"), 4 * 86_400).map { it.fireDate })
    }

    @Test fun skippedDSTHourStillRingsThatMorning() {
        val fire = AlarmPlanner.rings(alarm("02:30", "2027-03-14", tz = "America/New_York"), utc("2027-03-13T00:00:00Z")).first().fireDate
        assertTrue(!fire.isBefore(utc("2027-03-14T07:00:00Z")) && !fire.isAfter(utc("2027-03-14T07:30:00Z")))
    }

    @Test fun repeatedDSTHourRingsOnce() {
        assertEquals(listOf(utc("2027-11-07T05:30:00Z")), AlarmPlanner.rings(alarm("01:30", repeats = listOf(7), tz = "America/New_York"), utc("2027-11-06T12:00:00Z"), 2 * 86_400).map { it.fireDate })
    }

    @Test fun weekdayRepeatsUseISOWeekdays() {
        val a = alarm("06:00", repeats = listOf(1, 2, 3, 4, 5), tz = "Europe/London")
        assertEquals(listOf(utc("2026-12-21T06:00:00Z"), utc("2026-12-22T06:00:00Z")), AlarmPlanner.rings(a, utc("2026-12-18T12:00:00Z"), (4.5 * 86_400).toLong()).map { it.fireDate })
        assertEquals("Weekdays", AlarmPlanner.scheduleText(a, Locale.US))
    }

    @Test fun planOnlyIncludesThatPersonsAlarmsAndSkipsMutedAndAcknowledged() {
        val me = UUID.randomUUID(); val leader = UUID.randomUUID(); val friend = UUID.randomUUID()
        val now = utc("2026-12-17T00:00:00Z")
        val mine = alarm("06:00", "2026-12-18", tz = "UTC", owner = me)
        val friends = alarm("05:00", "2026-12-18", tz = "UTC", owner = friend)
        val everyone = alarm("07:00", "2026-12-18", tz = "UTC", kind = TripAlarm.Kind.GROUP, owner = leader, targets = emptyList(), targetAll = true)
        val friendOnly = alarm("08:00", "2026-12-18", tz = "UTC", kind = TripAlarm.Kind.GROUP, owner = leader, targets = listOf(friend))
        val muted = alarm("09:00", "2026-12-18", tz = "UTC", kind = TripAlarm.Kind.GROUP, owner = leader, targets = listOf(me)).copy(acks = listOf(TripAlarmAck(me, muted = true)))
        val acked = alarm("10:00", "2026-12-18", tz = "UTC", kind = TripAlarm.Kind.GROUP, owner = leader, targets = listOf(me))
            .copy(acks = listOf(TripAlarmAck(me, false, now, utc("2026-12-18T10:00:00Z"))))
        val off = alarm("11:00", "2026-12-18", tz = "UTC", owner = me).copy(enabled = false)
        assertEquals(listOf(mine.id, everyone.id), AlarmPlanner.plan(listOf(mine, friends, everyone, friendOnly, muted, acked, off), me, now, limit = 10).map { it.alarmId })
        assertEquals(listOf(friends.id, friendOnly.id), AlarmPlanner.plan(listOf(friendOnly, friends), friend, now, limit = 10).map { it.alarmId })
        assertEquals(1, AlarmPlanner.plan(listOf(mine, everyone), me, now, limit = 1).size)
    }

    @Test fun draftValidationAndPayload() {
        var d = AlarmDraft(tripId = UUID.randomUUID(), kind = TripAlarm.Kind.GROUP, timezone = "Asia/Tokyo", alarmDate = "2026-12-20")
        assertNotNull(d.problem)
        d = d.copy(label = "  Airport shuttle  ", targetAll = false)
        assertEquals("Choose who this alarm is for.", d.problem)
        val target = UUID.randomUUID()
        d = d.copy(targetUserIds = listOf(target)); assertNull(d.problem)
        d = d.copy(repeatDays = listOf(1)); assertNotNull(d.problem)
        d = d.copy(alarmDate = null)
        assertEquals(JsonPrimitive("Airport shuttle"), d.payload["label"])
        assertEquals(JsonNull, d.payload["alarm_date"])
        assertEquals(JsonArray(listOf(JsonPrimitive(target.toString()))), d.payload["target_user_ids"])
        val personal = AlarmDraft(tripId = UUID.randomUUID(), kind = TripAlarm.Kind.PERSONAL, timezone = "UTC", alarmDate = "2026-12-20", label = "Wake", targetAll = true, targetUserIds = listOf(target))
        assertEquals(JsonPrimitive(false), personal.payload["target_all"])
        assertEquals(JsonArray(emptyList()), personal.payload["target_user_ids"])
    }

    @Test fun decodesServerJSON() {
        val json = """{"id":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a01","trip_id":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a02",
         "created_by":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a03","kind":"group","label":"Shuttle","note":null,
         "alarm_date":"2026-12-20","alarm_time":"05:30","repeat_days":[],"timezone":"Asia/Tokyo","sound":"siren",
         "target_all":false,"target_user_ids":["8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a04"],"enabled":true,"revision":2,
         "created_at":"2026-12-17T01:02:03.123456+00:00","updated_at":"2026-12-17T01:02:03+00:00",
         "acks":[{"user_id":"8d3b4a3e-7f39-4c55-8d55-1f1a3b6c9a04","muted":false,"acknowledged_at":null,"acknowledged_occurrence":null}]}"""
        val a = JsonCoding.json.decodeFromString(TripAlarm.serializer(), json)
        assertEquals(AlarmSound.SIREN, a.sound); assertEquals(1, a.acks.size); assertEquals(2, a.revision)
    }
}

/** AlarmCenter against the demo server (the demo user owns Lisbon Escape). */
class AlarmCenterTest {
    private class Flaky(val inner: AlarmService) : AlarmService by inner {
        var online = true
        private fun check() { if (!online) throw AppError.Offline }
        override suspend fun listAlarms(tripId: UUID) = run { check(); inner.listAlarms(tripId) }
        override suspend fun saveAlarm(draft: AlarmDraft, expectedRevision: Int) = run { check(); inner.saveAlarm(draft, expectedRevision) }
        override suspend fun deleteAlarm(id: UUID) { check(); inner.deleteAlarm(id) }
        override suspend fun setAlarmAck(id: UUID, muted: Boolean?, acknowledged: Boolean?, occurrence: Instant?) = run { check(); inner.setAlarmAck(id, muted, acknowledged, occurrence) }
    }

    private suspend fun setUp(): Triple<AlarmCenter, RecordingAlarmScheduler, Pair<Flaky, UUID>> {
        val demo = InMemoryBackend(); DemoData.seed(demo.server)
        val trip = demo.fetchTrips().first()
        val service = Flaky(demo)
        val scheduler = RecordingAlarmScheduler()
        val center = AlarmCenter(service, scheduler, null) { Instant.parse("2026-12-17T12:00:00Z") }
        center.currentUser = { DemoData.DEMO_USER_ID }
        center.trips = { listOf(trip) }
        return Triple(center, scheduler, service to trip.id)
    }

    @Test fun offlineChangesRingNowAndSyncLater() = runTest {
        val (center, scheduler, pair) = setUp(); val (service, tripId) = pair
        service.online = false
        val draft = AlarmDraft(tripId = tripId, kind = TripAlarm.Kind.PERSONAL, timezone = "Europe/Lisbon", alarmDate = "2026-12-19", label = "Sunrise")
        assertNull(center.save(draft, 0))
        assertEquals(1, center.state.value.pending.size)
        assertEquals(listOf(draft.id), scheduler.rings.map { it.alarmId })
        service.online = true
        center.refresh(tripId)
        assertTrue(center.state.value.pending.isEmpty())
        assertEquals(listOf(draft.id), service.listAlarms(tripId).map { it.id })
        assertNull(center.state.value.problems[tripId])
    }

    @Test fun groupAlarmImUpStopsFollowUpsAndMuteTakesItOff() = runTest {
        val (center, scheduler, pair) = setUp(); val (_, tripId) = pair
        val saved = center.save(AlarmDraft(tripId = tripId, kind = TripAlarm.Kind.GROUP, timezone = "Europe/Lisbon", alarmDate = "2026-12-18", label = "Ferry"), 0)!!
        val ring = scheduler.rings.first()
        center.acknowledge(saved.id, tripId, ring.fireDate)
        assertEquals(saved.id, scheduler.stopped.first().first)
        assertTrue("an acknowledged ring isn't rescheduled", scheduler.rings.isEmpty())
        assertNotNull(center.alarms(tripId).first().ack(DemoData.DEMO_USER_ID)?.acknowledgedAt)
        center.setMuted(center.alarms(tripId).first(), true)
        assertTrue(scheduler.rings.isEmpty())
    }

    @Test fun deleteAndWipe() = runTest {
        val (center, scheduler, pair) = setUp(); val (_, tripId) = pair
        val saved = center.save(AlarmDraft(tripId = tripId, kind = TripAlarm.Kind.PERSONAL, timezone = "UTC", alarmDate = "2026-12-19", label = "Run"), 0)!!
        assertTrue(scheduler.rings.isNotEmpty())
        center.delete(saved)
        assertTrue(scheduler.rings.isEmpty())
        center.save(AlarmDraft(tripId = tripId, kind = TripAlarm.Kind.PERSONAL, timezone = "UTC", alarmDate = "2026-12-19", label = "Run"), 0)
        center.wipe()
        assertTrue(scheduler.rings.isEmpty() && center.state.value.alarms.isEmpty())
    }
}
