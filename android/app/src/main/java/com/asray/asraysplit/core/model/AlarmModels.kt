package com.asray.asraysplit.core.model

import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.Timestamp
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import java.time.DayOfWeek
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZonedDateTime
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.time.format.TextStyle
import java.util.Locale
import java.util.UUID

/**
 * A trip alarm (port of iOS `TripAlarm`). `group` alarms are set by the trip owner/admins for everyone or chosen
 * people; `personal` alarms belong to one member and only ring for them. Times are wall-clock times in [timezone].
 */
@Serializable
data class TripAlarm(
    val id: Id,
    @SerialName("trip_id") val tripId: Id,
    @SerialName("created_by") val createdBy: Id,
    val kind: Kind,
    val label: String,
    val note: String? = null,
    /** `yyyy-MM-dd` for a one-off alarm; null when it repeats. */
    @SerialName("alarm_date") val alarmDate: String? = null,
    /** `HH:mm`, 24-hour. */
    @SerialName("alarm_time") val alarmTime: String,
    /** ISO weekdays, 1 = Monday … 7 = Sunday. Empty for a one-off alarm. */
    @SerialName("repeat_days") val repeatDays: List<Int> = emptyList(),
    val timezone: String,
    val sound: AlarmSound = AlarmSound.BEACON,
    @SerialName("target_all") val targetAll: Boolean = false,
    @SerialName("target_user_ids") val targetUserIds: List<Id> = emptyList(),
    val enabled: Boolean = true,
    val revision: Int = 1,
    @SerialName("created_at") val createdAt: Timestamp? = null,
    @SerialName("updated_at") val updatedAt: Timestamp? = null,
    val acks: List<TripAlarmAck> = emptyList(),
) {
    @Serializable
    enum class Kind { @SerialName("group") GROUP, @SerialName("personal") PERSONAL; val rawValue get() = name.lowercase() }

    val repeats get() = repeatDays.isNotEmpty()
    fun ack(user: UserID?): TripAlarmAck? = acks.firstOrNull { it.userId == user }
}

@Serializable
data class TripAlarmAck(
    @SerialName("user_id") val userId: Id,
    val muted: Boolean = false,
    @SerialName("acknowledged_at") val acknowledgedAt: Timestamp? = null,
    /** The scheduled time of the ring that was stopped. */
    @SerialName("acknowledged_occurrence") val acknowledgedOccurrence: Timestamp? = null,
)

@Serializable
enum class AlarmSound(val title: String) {
    @SerialName("beacon") BEACON("Beacon"), @SerialName("siren") SIREN("Siren"), @SerialName("chime") CHIME("Chime");
    val rawValue get() = name.lowercase()
}

/** What the editor sends. [id] doubles as the idempotency key for creates. */
@Serializable
data class AlarmDraft(
    val id: Id = UUID.randomUUID(),
    val tripId: Id,
    val kind: TripAlarm.Kind,
    val label: String = "",
    val note: String = "",
    val alarmDate: String? = null,
    val alarmTime: String = "07:00",
    val repeatDays: List<Int> = emptyList(),
    val timezone: String,
    val sound: AlarmSound = AlarmSound.BEACON,
    val targetAll: Boolean = true,
    val targetUserIds: List<Id> = emptyList(),
    val enabled: Boolean = true,
) {
    constructor(a: TripAlarm) : this(a.id, a.tripId, a.kind, a.label, a.note ?: "", a.alarmDate, a.alarmTime, a.repeatDays, a.timezone, a.sound,
        a.targetAll, a.targetUserIds, a.enabled)

    /** The problem to show before saving, or null when it can be saved. */
    val problem: String?
        get() {
            val trimmed = label.trim()
            if (trimmed.isEmpty()) return "Give the alarm a name."
            if (trimmed.length > 120) return "Keep the name under 120 characters."
            if (note.length > 500) return "Keep the note under 500 characters."
            if ((alarmDate == null) == repeatDays.isEmpty()) return "Pick a date, or the days it repeats on."
            if (kind == TripAlarm.Kind.GROUP && !targetAll && targetUserIds.isEmpty()) return "Choose who this alarm is for."
            return null
        }

    /** Wire format for `save_trip_alarm`. */
    val payload: JsonObject
        get() {
            val note = note.trim()
            return JsonObject(mapOf(
                "id" to JsonPrimitive(id.toString().lowercase()),
                "kind" to JsonPrimitive(kind.rawValue),
                "label" to JsonPrimitive(label.trim()),
                "alarm_time" to JsonPrimitive(alarmTime),
                "repeat_days" to JsonArray(repeatDays.sorted().map { JsonPrimitive(it) }),
                "timezone" to JsonPrimitive(timezone),
                "sound" to JsonPrimitive(sound.rawValue),
                "target_all" to JsonPrimitive(kind == TripAlarm.Kind.GROUP && targetAll),
                "target_user_ids" to JsonArray((if (kind == TripAlarm.Kind.GROUP && !targetAll) targetUserIds else emptyList()).map { JsonPrimitive(it.toString().lowercase()) }),
                "enabled" to JsonPrimitive(enabled),
                "note" to (if (note.isEmpty()) JsonNull else JsonPrimitive(note)),
                "alarm_date" to (alarmDate?.let { JsonPrimitive(it) } ?: JsonNull),
            ))
        }
}

/** Who may do what (mirrors `save_trip_alarm`, `delete_trip_alarm`, `set_trip_alarm_ack`). */
object AlarmRules {
    fun canCreateGroupAlarms(trip: Trip) = trip.canManage(TripRole.ADMIN) && !trip.isArchived

    fun canEdit(alarm: TripAlarm, trip: Trip, me: UserID?): Boolean {
        if (trip.isArchived) return false
        return when (alarm.kind) {
            TripAlarm.Kind.PERSONAL -> alarm.createdBy == me
            TripAlarm.Kind.GROUP -> trip.canManage(TripRole.ADMIN)
        }
    }

    fun targets(alarm: TripAlarm, user: UserID?): Boolean {
        user ?: return false
        return when (alarm.kind) {
            TripAlarm.Kind.PERSONAL -> alarm.createdBy == user
            TripAlarm.Kind.GROUP -> alarm.targetAll || user in alarm.targetUserIds
        }
    }

    /** Whether this alarm should ring on [user]'s phone. */
    fun rings(alarm: TripAlarm, user: UserID?) = alarm.enabled && targets(alarm, user) && alarm.ack(user)?.muted != true

    fun targetMembers(alarm: TripAlarm, trip: Trip): List<TripMember> = when (alarm.kind) {
        TripAlarm.Kind.PERSONAL -> trip.activeMembers.filter { it.userId == alarm.createdBy }
        TripAlarm.Kind.GROUP -> trip.activeMembers.filter { alarm.targetAll || it.userId in alarm.targetUserIds }
    }
}

/** Turns alarms into concrete ring times. Pure, so it's unit-tested across time zones and DST. */
object AlarmPlanner {
    @Serializable
    data class Ring(val alarmId: Id, val tripId: Id, val fireDate: Timestamp, val label: String, val note: String?, val sound: AlarmSound)

    private const val DAY = 86_400L

    fun zone(timezone: String): ZoneId = runCatching { ZoneId.of(timezone) }.getOrDefault(ZoneId.systemDefault())

    fun time(text: String): Pair<Int, Int>? {
        val parts = text.split(":").mapNotNull { it.toIntOrNull() }
        if (parts.size < 2 || parts[0] !in 0..23 || parts[1] !in 0..59) return null
        return parts[0] to parts[1]
    }

    /** Wall-clock time on a day in the alarm's zone. A time skipped by DST rings at the first valid minute after it; a repeated hour rings the first time. */
    fun date(day: LocalDate, hour: Int, minute: Int, zone: ZoneId): Instant =
        ZonedDateTime.ofLocal(day.atTime(hour, minute), zone, null).withEarlierOffsetAtOverlap().toInstant()

    /** Upcoming rings of one alarm after [now], within [horizonSeconds] (one-offs: at most one). */
    fun rings(alarm: TripAlarm, after: Instant, horizonSeconds: Long = 8 * DAY): List<Ring> {
        val (hour, minute) = time(alarm.alarmTime) ?: return emptyList()
        val zone = zone(alarm.timezone)
        fun ring(at: Instant) = Ring(alarm.id, alarm.tripId, at, alarm.label, alarm.note, alarm.sound)
        alarm.alarmDate?.let { text ->
            val day = runCatching { LocalDate.parse(text) }.getOrNull() ?: return emptyList()
            val fire = date(day, hour, minute, zone)
            return if (fire.isAfter(after) && !fire.isAfter(after.plusSeconds(maxOf(horizonSeconds, 400 * DAY)))) listOf(ring(fire)) else emptyList()
        }
        val out = mutableListOf<Ring>()
        val today = after.atZone(zone).toLocalDate()
        for (offset in 0..(horizonSeconds / DAY + 1)) {
            val day = today.plusDays(offset)
            if (day.dayOfWeek.value !in alarm.repeatDays) continue
            val fire = date(day, hour, minute, zone)
            if (fire.isAfter(after) && !fire.isAfter(after.plusSeconds(horizonSeconds))) out += ring(fire)
        }
        return out
    }

    /** Every ring for [user] across alarms, soonest first, skipping muted alarms and rings already acknowledged. */
    fun plan(alarms: List<TripAlarm>, user: UserID?, after: Instant, horizonSeconds: Long = 8 * DAY, limit: Int): List<Ring> =
        alarms.filter { AlarmRules.rings(it, user) }
            .flatMap { alarm ->
                val acked = alarm.ack(user)?.acknowledgedOccurrence
                rings(alarm, after, if (alarm.repeats) horizonSeconds else 400 * DAY).filter { it.fireDate != acked }
            }
            .sortedBy { it.fireDate }
            .take(limit)

    /** "5:30 AM" (the alarm's wall-clock time). */
    fun timeText(alarm: TripAlarm, locale: Locale = Locale.getDefault()): String {
        val (h, m) = time(alarm.alarmTime) ?: return alarm.alarmTime
        return LocalTime.of(h, m).format(DateTimeFormatter.ofLocalizedTime(FormatStyle.SHORT).withLocale(locale))
    }

    /** "Sun, Dec 20", "Every day", "Weekdays", "Mon, Wed, Fri". */
    fun scheduleText(alarm: TripAlarm, locale: Locale = Locale.getDefault()): String {
        alarm.alarmDate?.let { text -> runCatching { LocalDate.parse(text) }.getOrNull()?.let { return it.format(DateTimeFormatter.ofPattern("EEE, MMM d", locale)) } }
        val days = alarm.repeatDays.toSet()
        if (days.size == 7) return "Every day"
        if (days == setOf(1, 2, 3, 4, 5)) return "Weekdays"
        if (days == setOf(6, 7)) return "Weekends"
        return alarm.repeatDays.sorted().joinToString(", ") { weekdaySymbol(it, locale) }
    }

    fun weekdaySymbol(iso: Int, locale: Locale = Locale.getDefault()): String = DayOfWeek.of(iso).getDisplayName(TextStyle.SHORT, locale)

    /** The follow-up rings after the first one ("Still asleep?"), like iOS: 1, 2 and 3 minutes later. */
    val followUps: List<Duration> = listOf(Duration.ofMinutes(1), Duration.ofMinutes(2), Duration.ofMinutes(3))
}
