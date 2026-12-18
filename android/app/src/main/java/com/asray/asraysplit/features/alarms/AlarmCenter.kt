package com.asray.asraysplit.features.alarms

import com.asray.asraysplit.core.model.AlarmDraft
import com.asray.asraysplit.core.model.AlarmPlanner
import com.asray.asraysplit.core.model.AlarmRules
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripAlarm
import com.asray.asraysplit.core.model.TripAlarmAck
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.core.support.Timestamp
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.AlarmService
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import java.io.File
import java.time.Instant
import java.util.UUID

/**
 * Keeps this phone's alarms in step with the server and on the phone's clock (port of iOS `AlarmCenter`).
 * The server is the source of truth; a small cache keeps alarms ringing offline and after a restart, and changes
 * made offline wait in `pending` and are sent (idempotently) when the phone is back.
 */
class AlarmCenter(
    private val service: AlarmService,
    val scheduler: AlarmScheduling,
    private val cacheFile: File?,
    private val now: () -> Instant = { Instant.now() },
) {
    @Serializable
    sealed interface Change {
        val tripId: TripID
        @Serializable data class Save(val draft: AlarmDraft, val expectedRevision: Int) : Change { override val tripId get() = draft.tripId }
        @Serializable data class Delete(val id: Id, override val tripId: Id) : Change
        @Serializable data class Ack(val id: Id, override val tripId: Id, val muted: Boolean?, val acknowledged: Boolean?, val occurrence: Timestamp?) : Change
    }

    @Serializable
    private data class Cache(val alarms: Map<String, List<TripAlarm>> = emptyMap(), val pending: List<Change> = emptyList())

    data class State(val alarms: Map<TripID, List<TripAlarm>> = emptyMap(), val pending: List<Change> = emptyList(), val problems: Map<TripID, String> = emptyMap())

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state
    private val lock = Mutex()

    var currentUser: () -> UserID? = { null }
    var trips: () -> List<Trip> = { emptyList() }

    init { loadCache() }

    fun alarms(tripId: TripID): List<TripAlarm> = _state.value.alarms[tripId] ?: emptyList()

    // region Sync
    suspend fun refresh(tripId: TripID) {
        lock.withLock { flush(tripId) }
        try {
            var fresh = service.listAlarms(tripId)
            for (change in _state.value.pending.filter { it.tripId == tripId }) fresh = apply(change, fresh)
            update { s ->
                val problems = if (s.pending.none { it.tripId == tripId } && s.problems[tripId] == AppError.Offline.userMessage) s.problems - tripId else s.problems
                s.copy(alarms = s.alarms + (tripId to fresh), problems = problems)
            }
        } catch (t: Throwable) {
            val e = t.asAppError
            if (e is AppError.NotAuthorized && e.errorCode == "not_trip_member") update { it.copy(alarms = it.alarms - tripId) }
            else if (!e.isTransient) update { it.copy(problems = it.problems + (tripId to e.userMessage)) }
        }
        saveCache()
        reschedule()
    }

    suspend fun refreshAll() { (trips().map { it.id } + _state.value.alarms.keys).toSet().forEach { refresh(it) } }

    /** Re-plans rings for the current person across active trips and hands them to the scheduler. */
    fun reschedule() {
        val user = currentUser()
        val active = trips().filter { !it.isArchived }.map { it.id }.toSet()
        val all = _state.value.alarms.filterKeys { it in active }.values.flatten()
        scheduler.replace(AlarmPlanner.plan(all, user, now(), limit = scheduler.ringLimit))
    }

    suspend fun watch(tripId: TripID) { service.alarmChanges(tripId).collect { refresh(tripId) } }
    // endregion

    // region Changes
    /** Saves an alarm. Offline (or on a server hiccup) the change waits and the alarm is scheduled right away. Null = queued. */
    suspend fun save(draft: AlarmDraft, expectedRevision: Int): TripAlarm? {
        draft.problem?.let { throw AppError.Validation("invalid_alarm", it) }
        return try {
            service.saveAlarm(draft, expectedRevision).also { upsert(it); saveCache(); reschedule() }
        } catch (t: Throwable) {
            if (!t.asAppError.isTransient) throw t
            enqueue(Change.Save(draft, expectedRevision)); null
        }
    }

    suspend fun delete(alarm: TripAlarm) {
        try {
            service.deleteAlarm(alarm.id)
            update { it.copy(alarms = it.alarms + (alarm.tripId to alarms(alarm.tripId).filter { a -> a.id != alarm.id })) }
            saveCache(); reschedule()
        } catch (t: Throwable) {
            if (!t.asAppError.isTransient) throw t
            enqueue(Change.Delete(alarm.id, alarm.tripId))
        }
    }

    suspend fun setMuted(alarm: TripAlarm, muted: Boolean) = sendAck(Change.Ack(alarm.id, alarm.tripId, muted, null, null))

    /** "I'm up": stops this ring's follow-ups and tells the leader. */
    suspend fun acknowledge(alarmId: UUID, tripId: TripID, occurrence: Instant) {
        scheduler.stopFollowUps(alarmId, occurrence)
        runCatching { sendAck(Change.Ack(alarmId, tripId, null, true, occurrence)) }
    }

    fun snooze(alarmId: UUID, tripId: TripID, occurrence: Instant, minutes: Int = 5) {
        val alarm = alarms(tripId).firstOrNull { it.id == alarmId } ?: return
        scheduler.snooze(AlarmPlanner.Ring(alarmId, tripId, occurrence, alarm.label, alarm.note, alarm.sound), minutes)
    }

    /** The most recent ring in the last two hours that I haven't said "I'm up" to. */
    fun unacknowledgedRing(alarm: TripAlarm, user: UserID?): Instant? {
        if (!AlarmRules.rings(alarm, user)) return null
        val n = now()
        val recent = AlarmPlanner.rings(alarm, n.minusSeconds(7200), 7200).map { it.fireDate }.filter { !it.isAfter(n) }.lastOrNull() ?: return null
        val acked = alarm.ack(user)?.acknowledgedOccurrence
        if (acked != null && !acked.isBefore(recent)) return null
        return recent
    }

    /** Signing out: forget everything and take the alarms off the phone. */
    fun wipe() {
        _state.value = State()
        cacheFile?.delete()
        scheduler.cancelAll()
    }
    // endregion

    private suspend fun sendAck(change: Change.Ack) {
        try {
            upsert(service.setAlarmAck(change.id, change.muted, change.acknowledged, change.occurrence))
            saveCache(); reschedule()
        } catch (t: Throwable) {
            if (!t.asAppError.isTransient) throw t
            enqueue(change)
        }
    }

    private fun enqueue(change: Change) {
        update { s -> s.copy(pending = s.pending + change, alarms = s.alarms + (change.tripId to apply(change, s.alarms[change.tripId] ?: emptyList())),
            problems = s.problems + (change.tripId to AppError.Offline.userMessage)) }
        saveCache(); reschedule()
    }

    /** Sends waiting changes in order. Stops at the first network failure; drops (and reports) rejected ones. */
    private suspend fun flush(tripId: TripID) {
        val remaining = mutableListOf<Change>()
        var stopped = false
        for (change in _state.value.pending) {
            if (change.tripId != tripId || stopped) { remaining += change; continue }
            try {
                when (change) {
                    is Change.Save -> upsert(service.saveAlarm(change.draft, change.expectedRevision))
                    is Change.Delete -> { service.deleteAlarm(change.id); update { it.copy(alarms = it.alarms + (tripId to alarms(tripId).filter { a -> a.id != change.id })) } }
                    is Change.Ack -> upsert(service.setAlarmAck(change.id, change.muted, change.acknowledged, change.occurrence))
                }
            } catch (t: Throwable) {
                val e = t.asAppError
                if (e.isTransient) { stopped = true; remaining += change }
                else update { it.copy(problems = it.problems + (tripId to "An alarm change couldn’t be saved: ${e.userMessage}")) }
            }
        }
        update { s ->
            val problems = if (remaining.none { it.tripId == tripId } && s.problems[tripId] == AppError.Offline.userMessage) s.problems - tripId else s.problems
            s.copy(pending = remaining, problems = problems)
        }
    }

    /** Shows a waiting change locally so the screen and the phone's alarms reflect it immediately. */
    private fun apply(change: Change, list: List<TripAlarm>): List<TripAlarm> {
        val me = currentUser()
        return when (change) {
            is Change.Save -> {
                val d = change.draft
                val existing = list.firstOrNull { it.id == d.id }
                val group = d.kind == TripAlarm.Kind.GROUP
                list.filter { it.id != d.id } + TripAlarm(d.id, d.tripId, existing?.createdBy ?: me ?: UUID.randomUUID(), d.kind, d.label.trim(),
                    d.note.trim().ifEmpty { null }, d.alarmDate, d.alarmTime, d.repeatDays.sorted(), d.timezone, d.sound, group && d.targetAll,
                    if (!group) listOfNotNull(me) else if (d.targetAll) emptyList() else d.targetUserIds, d.enabled, maxOf(change.expectedRevision, 1),
                    existing?.createdAt, now(), existing?.acks ?: emptyList())
            }
            is Change.Delete -> list.filter { it.id != change.id }
            is Change.Ack -> list.map { alarm ->
                if (alarm.id != change.id || me == null) return@map alarm
                var ack = alarm.ack(me) ?: TripAlarmAck(me)
                change.muted?.let { ack = ack.copy(muted = it) }
                change.acknowledged?.let { ack = ack.copy(acknowledgedAt = if (it) now() else null, acknowledgedOccurrence = if (it) change.occurrence else null) }
                alarm.copy(acks = alarm.acks.filter { it.userId != me } + ack)
            }
        }
    }

    private fun upsert(alarm: TripAlarm) = update { s -> s.copy(alarms = s.alarms + (alarm.tripId to ((s.alarms[alarm.tripId] ?: emptyList()).filter { it.id != alarm.id } + alarm))) }

    private inline fun update(block: (State) -> State) { _state.value = block(_state.value) }

    private fun loadCache() {
        val file = cacheFile?.takeIf { it.exists() } ?: return
        val cache = runCatching { JsonCoding.json.decodeFromString(Cache.serializer(), file.readText()) }.getOrNull() ?: return
        _state.value = State(cache.alarms.mapKeys { UUID.fromString(it.key) }, cache.pending)
    }

    private fun saveCache() {
        val file = cacheFile ?: return
        runCatching {
            file.parentFile?.mkdirs()
            val s = _state.value
            val tmp = File(file.parentFile, file.name + ".tmp")
            tmp.writeText(JsonCoding.json.encodeToString(Cache.serializer(), Cache(s.alarms.mapKeys { it.key.toString() }, s.pending)))
            tmp.renameTo(file)
        }
    }
}
