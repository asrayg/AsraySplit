package com.asray.asraysplit.features.widget

import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.model.ItineraryDay
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.Money
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.TextStyle
import java.time.temporal.ChronoUnit
import java.util.Locale

/**
 * What the home-screen widget is allowed to know, written by the app into app-private storage. It holds no tokens
 * and the widget never touches the network: it only reads this file and the downscaled trip photos next to it.
 *
 * Dates and plan times are stored raw (not as "Day 3" text) so the widget can roll "Day N" and the next plan item
 * over on its own while the app is closed. The balance is stored as finished text because it only changes when
 * the ledger does, and the app formats it with the app's money formatting (integer minor units).
 */
@Serializable
data class WidgetSnapshot(
    val version: Int = 1,
    /** Epoch milliseconds when the app wrote this. */
    val generatedAt: Long = 0,
    val trips: List<WidgetTrip> = emptyList(),
) {
    fun trip(id: String?): WidgetTrip? = id?.let { wanted -> trips.firstOrNull { it.id == wanted } }

    companion object { val EMPTY = WidgetSnapshot() }
}

@Serializable
data class WidgetTrip(
    /** Lowercase UUID. */
    val id: String,
    val name: String,
    val emoji: String = "✈️",
    val colorHex: String = "23C58A",
    /** `yyyy-MM-dd`, trip-local. */
    val startDate: String? = null,
    val endDate: String? = null,
    /** IANA zone the trip's dates and plan times are in. */
    val timezone: String = "UTC",
    /** Storage path the photo came from, so an unchanged photo isn't downloaded again. */
    val iconPath: String? = null,
    /** File name of the downscaled photo inside the widget folder; null shows [emoji]. */
    val photoFile: String? = null,
    val balance: WidgetBalance = WidgetBalance.NONE,
    val plan: List<WidgetPlanItem> = emptyList(),
) {
    val zone: ZoneId get() = runCatching { ZoneId.of(timezone) }.getOrDefault(ZoneOffset.UTC)
    val start: LocalDate? get() = startDate?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
    val end: LocalDate? get() = endDate?.let { runCatching { LocalDate.parse(it) }.getOrNull() }
}

@Serializable
data class WidgetBalance(val kind: Kind, val text: String) {
    @Serializable
    enum class Kind { OWE, OWED, SETTLED, NONE }

    companion object { val NONE = WidgetBalance(Kind.NONE, "") }
}

/** One dated plan stop. [minute] is minutes after trip-local midnight, parsed from the display [time]; null = no time. */
@Serializable
data class WidgetPlanItem(
    val date: String,
    val time: String? = null,
    val minute: Int? = null,
    val title: String,
    val place: String? = null,
)

/** Text the widget shows for one trip at one moment. */
data class WidgetContent(
    val tripId: String,
    val name: String,
    val emoji: String,
    val colorHex: String,
    val photoFile: String?,
    /** "Day 3 of 7", "In 5 days", "Tomorrow", "Trip ended"; null when the trip has no dates. */
    val dayLabel: String?,
    /** "Today · 8:00 PM", "Tomorrow · 9:30 AM", "Fri · 10:00 AM"; null when nothing is coming up. */
    val nextWhen: String?,
    val nextTitle: String?,
    val balance: WidgetBalance,
)

/** Pure widget logic: no Android, so every rule is unit-tested. */
object WidgetLogic {
    private const val NO_TIME = -1

    /** The trip's calendar day right now, in the trip's own time zone. */
    fun today(trip: WidgetTrip, now: Instant): LocalDate = now.atZone(trip.zone).toLocalDate()

    fun dayLabel(trip: WidgetTrip, now: Instant): String? {
        val start = trip.start ?: return null
        val end = trip.end ?: start
        val today = today(trip, now)
        return when {
            today.isBefore(start) -> when (val days = ChronoUnit.DAYS.between(today, start)) {
                1L -> "Tomorrow"
                else -> "In $days days"
            }
            today.isAfter(end) -> "Trip ended"
            else -> "Day ${ChronoUnit.DAYS.between(start, today) + 1} of ${ChronoUnit.DAYS.between(start, end) + 1}"
        }
    }

    /**
     * The first plan item that hasn't started yet, in plan order. Untimed items take the time of the item before them
     * on the same day (or midnight when they come first), so "Breakfast, then 9:30 museum" reads naturally.
     */
    fun nextItem(trip: WidgetTrip, now: Instant): WidgetPlanItem? {
        val local = now.atZone(trip.zone)
        val today = local.toLocalDate()
        val nowMinute = local.hour * 60 + local.minute
        val byDay = trip.plan.mapNotNull { item -> runCatching { LocalDate.parse(item.date) }.getOrNull()?.let { it to item } }
            .groupBy({ it.first }, { it.second }).toSortedMap()
        for ((date, items) in byDay) {
            if (date.isBefore(today)) continue
            if (date.isAfter(today)) return items.firstOrNull()
            var effective = 0
            for (item in items) {
                effective = item.minute ?: effective
                if (effective >= nowMinute) return item
            }
        }
        return null
    }

    fun whenLabel(item: WidgetPlanItem, today: LocalDate, locale: Locale = Locale.getDefault()): String {
        val date = runCatching { LocalDate.parse(item.date) }.getOrNull()
        val day = when {
            date == null -> null
            date == today -> "Today"
            date == today.plusDays(1) -> "Tomorrow"
            ChronoUnit.DAYS.between(today, date) in 2..6 -> date.dayOfWeek.getDisplayName(TextStyle.SHORT, locale)
            else -> "${date.month.getDisplayName(TextStyle.SHORT, locale)} ${date.dayOfMonth}"
        }
        return listOfNotNull(day, item.time).joinToString(" · ")
    }

    fun content(trip: WidgetTrip, now: Instant, locale: Locale = Locale.getDefault()): WidgetContent {
        val next = nextItem(trip, now)
        return WidgetContent(
            tripId = trip.id, name = trip.name, emoji = trip.emoji, colorHex = trip.colorHex, photoFile = trip.photoFile,
            dayLabel = dayLabel(trip, now), nextWhen = next?.let { whenLabel(it, today(trip, now), locale) }, nextTitle = next?.title,
            balance = trip.balance,
        )
    }

    /**
     * The trip a widget shows when the user hasn't picked one (or their pick is gone): the trip happening now
     * (earliest start wins), else the next one to start, else the most recently ended, else the first.
     */
    fun defaultTrip(trips: List<WidgetTrip>, now: Instant): WidgetTrip? {
        if (trips.isEmpty()) return null
        fun state(t: WidgetTrip): Int {
            val start = t.start ?: return 3
            val today = today(t, now)
            return when {
                today.isBefore(start) -> 1
                today.isAfter(t.end ?: start) -> 2
                else -> 0
            }
        }
        val grouped = trips.groupBy(::state)
        grouped[0]?.minByOrNull { it.start!! }?.let { return it }
        grouped[1]?.minByOrNull { it.start!! }?.let { return it }
        grouped[2]?.maxByOrNull { it.end ?: it.start!! }?.let { return it }
        return trips.first()
    }

    /** The trip a widget shows: the user's pick if it still exists, otherwise [defaultTrip]. */
    fun resolve(snapshot: WidgetSnapshot, pickedTripId: String?, now: Instant): WidgetTrip? =
        snapshot.trip(pickedTripId) ?: defaultTrip(snapshot.trips, now)

    /**
     * When the widget's text next changes on its own: the next plan item starting (so it moves on to the one after)
     * or the next trip-local midnight (so "Day N" rolls over), across every trip in the snapshot.
     */
    fun nextBoundary(snapshot: WidgetSnapshot, now: Instant): Instant? = snapshot.trips.mapNotNull { trip ->
        val zone = trip.zone
        val midnight = today(trip, now).plusDays(1).atStartOfDay(zone).toInstant()
        val item = nextItem(trip, now)
        val itemStart = item?.minute?.let { m ->
            runCatching { LocalDate.parse(item.date).atTime(LocalTime.of(m / 60, m % 60)).atZone(zone).toInstant() }.getOrNull()
        }?.plusSeconds(60)?.takeIf { it.isAfter(now) }
        listOfNotNull(midnight, itemStart).minOrNull()
    }.minOrNull()

    /**
     * Minutes after midnight for a plan time as the itinerary stores it ("9:30 AM", "14:30", "9:00 AM–11:00 AM",
     * "Morning"). Ranges use their start. Returns null for text that isn't a time.
     */
    fun minuteOf(time: String?): Int? {
        val text = time?.trim()?.lowercase()?.takeIf { it.isNotEmpty() } ?: return null
        partsOfDay.entries.firstOrNull { text.startsWith(it.key) }?.let { return it.value }
        val m = clock.find(text) ?: return null
        val hour = m.groupValues[1].toIntOrNull() ?: return null
        val minute = m.groupValues[2].ifEmpty { "0" }.toIntOrNull() ?: return null
        if (minute !in 0..59) return null
        val meridiem = m.groupValues[3].replace(".", "").firstOrNull()
        val h24 = when (meridiem) {
            'a' -> if (hour in 1..12) hour % 12 else return null
            'p' -> if (hour in 1..12) hour % 12 + 12 else return null
            else -> if (hour in 0..23 && m.groupValues[2].isNotEmpty()) hour else return null
        }
        return h24 * 60 + minute
    }

    private val clock = Regex("""^(\d{1,2})(?:[:.h](\d{2}))?\s*(a\.?m\.?|p\.?m\.?|am|pm|a|p)?""")
    private val partsOfDay = linkedMapOf(
        "breakfast" to 8 * 60, "morning" to 9 * 60, "midday" to 12 * 60, "noon" to 12 * 60, "lunch" to 12 * 60 + 30,
        "afternoon" to 14 * 60, "evening" to 18 * 60, "dinner" to 19 * 60, "tonight" to 20 * 60, "late night" to 22 * 60,
        "night" to 21 * 60, "midnight" to 23 * 60 + 59,
    )

    /** Every dated plan item, in order, with its parsed start minute. Undated sections can't be placed on a day. */
    fun planItems(days: List<ItineraryDay>): List<WidgetPlanItem> = days.flatMap { day ->
        val date = day.day?.toString() ?: return@flatMap emptyList()
        day.items.map { WidgetPlanItem(date = date, time = it.time, minute = minuteOf(it.time), title = it.title, place = it.place) }
    }

    /**
     * "You owe Sam €42.10" when one person settles your debt, "You owe €60.00" when it's split across several,
     * "You’re owed €18.00", or "All settled". Uses the server-authoritative net and suggested transfers.
     */
    fun balance(trip: Trip, me: ParticipantID?, netMinor: Long, suggestions: List<SuggestedTransfer>, locale: Locale = Locale.getDefault()): WidgetBalance {
        if (me == null) return WidgetBalance.NONE
        fun money(minor: Long) = Money(minor, trip.baseCurrency).formatted(locale)
        return when {
            netMinor < 0 -> {
                val mine = suggestions.filter { it.from == me && it.amountMinor > 0 }
                val text = if (mine.size == 1 && mine[0].amountMinor == -netMinor) "You owe ${firstName(trip.nameOf(mine[0].to))} ${money(-netMinor)}"
                else "You owe ${money(-netMinor)}"
                WidgetBalance(WidgetBalance.Kind.OWE, text)
            }
            netMinor > 0 -> WidgetBalance(WidgetBalance.Kind.OWED, "You’re owed ${money(netMinor)}")
            else -> WidgetBalance(WidgetBalance.Kind.SETTLED, "All settled")
        }
    }

    private fun firstName(name: String) = name.trim().split(Regex("\\s+")).firstOrNull()?.takeIf { it.isNotEmpty() } ?: name

    /** Builds the widget's view of one trip from the app's own models. */
    fun trip(trip: Trip, me: ParticipantID?, netMinor: Long, suggestions: List<SuggestedTransfer>, plan: List<WidgetPlanItem>,
             photoFile: String?, photoPath: String? = trip.iconPath, locale: Locale = Locale.getDefault()) = WidgetTrip(
        id = trip.id.toString().lowercase(), name = trip.name, emoji = trip.emoji, colorHex = trip.colorHex,
        startDate = trip.startDate?.toString(), endDate = trip.endDate?.toString(), timezone = trip.timezone,
        // A removed photo goes back to the emoji at once; a replaced one may show the old photo until the new one lands.
        iconPath = photoPath.takeIf { trip.iconPath != null && photoFile != null },
        photoFile = photoFile.takeIf { trip.iconPath != null },
        balance = balance(trip, me, netMinor, suggestions, locale), plan = plan,
    )
}
