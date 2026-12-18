package com.asray.asraysplit.features.plan

import com.asray.asraysplit.core.model.ItineraryDay
import com.asray.asraysplit.core.model.ItineraryItem
import com.asray.asraysplit.core.model.ItineraryLimits
import java.time.LocalDate
import java.time.temporal.ChronoUnit
import kotlin.math.abs

/**
 * Deterministic itinerary parser (no AI), port of iOS `ItineraryTextParser`: date headers start days, lines starting
 * with a time start items, and bullets/indented lines under a timed item become its notes. Output is a draft the
 * user reviews.
 */
class ItineraryTextParser(
    val tripStart: LocalDate? = null,
    val tripEnd: LocalDate? = null,
    val referenceDate: LocalDate = LocalDate.now(),
) {
    data class Header(val date: String?, val title: String?)
    private data class DateMatch(val date: String, val range: IntRange, val offset: Int)

    fun parse(text: String): List<ItineraryDay> {
        val days = mutableListOf<ItineraryDay>()
        var lastTimed = false
        fun currentDay(): Int { if (days.isEmpty()) days += ItineraryDay(date = null, title = null); return days.size - 1 }
        fun updateLast(index: Int, item: ItineraryItem) { val d = days[index]; days[index] = d.copy(items = d.items.dropLast(1) + item) }

        for (rawLine in text.replace("\r", "\n").split("\n")) {
            val indented = rawLine.startsWith("  ") || rawLine.startsWith("\t")
            val line = rawLine.trim(' ', '\t').replace("\uFEFF", "")
            if (line.isEmpty() || noise.containsMatchIn(line)) continue
            val h = header(line)
            if (h != null) { days += ItineraryDay(date = h.date, title = h.title); lastTimed = false; continue }
            val body = strip(bullet, line)
            if (body.isEmpty()) continue
            val timed = leadingTime(body)
            if (timed != null && timed.second.isNotEmpty()) {
                val index = currentDay()
                val (title, place) = splitPlace(timed.second)
                days[index] = days[index].copy(items = days[index].items + ItineraryItem(time = timed.first, title = title, place = place))
                lastTimed = true
                continue
            }
            if (days.isEmpty()) continue
            val index = days.size - 1
            val last = days[index].items.lastOrNull()
            if (last != null && (lastTimed || indented)) {
                val place = capture(placeLabel, body)
                updateLast(index, if (place != null && last.place == null) last.copy(place = place) else last.copy(notes = listOfNotNull(last.notes, body).joinToString("\n")))
            } else if (last != null && last.place == null && capture(placeLabel, body) != null) {
                updateLast(index, last.copy(place = capture(placeLabel, body)))
            } else {
                val (title, place) = splitPlace(body)
                days[index] = days[index].copy(items = days[index].items + ItineraryItem(time = null, title = title, place = place))
            }
        }
        return days.filter { it.items.isNotEmpty() || it.date != null || it.title != null }
    }

    /** A short line that starts with a date (or "Day 3", or a bare weekday) and has no leading time. */
    fun header(line: String): Header? {
        if (line.length > 90) return null
        var text = strip(bullet, line).trim('#', '*', '_', ' ')
        leadingTime(text)?.let { if (it.first.firstOrNull()?.isDigit() == true) return null }
        var dayIndex: Int? = null
        dayNumber.find(text)?.let { m ->
            dayIndex = m.groupValues[1].toIntOrNull()
            text = text.substring(m.range.last + 1).trim(' ', '-', '–', '—', ':', '|', ',', '.', '(', ')')
        }
        dateMatch(text)?.takeIf { it.offset <= 3 }?.let { found ->
            val remainder = text.replaceRange(found.range, " ")
            if (dateMatch(remainder) != null) return null // a date range subtitle, not a day
            return Header(found.date, cleanTitle(remainder))
        }
        dayIndex?.takeIf { it in 1..ItineraryLimits.MAX_DAYS }?.let { n ->
            val date = tripStart?.plusDays((n - 1).toLong())?.toString()
            return Header(date, cleanTitle(text) ?: if (date == null) "Day $n" else null)
        }
        weekdayOnly.find(text)?.let { m ->
            if (text.length > 60) return@let
            val after = text.substring(m.range.last + 1).trim()
            if (leadingTime(after) != null) return@let
            val word = m.value.lowercase()
            val whole = weekdays.any { word.startsWith(it) } && (word.length <= 4 || word.endsWith("day") || word.endsWith("day."))
            if (whole && (after.isEmpty() || after.first() in ",-–—:|")) dateForWeekday(word)?.let { return Header(it, cleanTitle(after)) }
        }
        return null
    }

    private fun dateForWeekday(word: String): String? {
        val start = tripStart ?: return null
        val index = weekdays.indexOfFirst { word.startsWith(it) }.takeIf { it >= 0 } ?: return null
        val end = tripEnd ?: start
        var day = start
        while (!day.isAfter(end)) {
            if (day.dayOfWeek.value % 7 == index) return day.toString()
            day = day.plusDays(1)
        }
        return null
    }

    private fun dateMatch(text: String): DateMatch? {
        var best: DateMatch? = null
        fun consider(m: MatchResult, year: Int?, month: Int?, day: Int?) {
            if (month == null || day == null) return
            val date = resolve(year, month, day) ?: return
            if (best == null || m.range.first < best!!.offset) best = DateMatch(date, m.range, m.range.first)
        }
        fun int(m: MatchResult, i: Int) = m.groups[i]?.value?.toIntOrNull()
        fun month(m: MatchResult, i: Int) = m.groups[i]?.value?.lowercase()?.let { v -> months.indexOfFirst { v.startsWith(it) }.takeIf { it >= 0 }?.plus(1) }
        isoDate.find(text)?.let { consider(it, int(it, 1), int(it, 2), int(it, 3)) }
        monthFirst.find(text)?.let { consider(it, int(it, 3), month(it, 1), int(it, 2)) }
        dayFirst.find(text)?.let { consider(it, int(it, 3), month(it, 2), int(it, 1)) }
        numericDate.find(text)?.let { m -> consider(m, int(m, 3)?.let { if (it < 100) 2000 + it else it }, int(m, 1), int(m, 2)) }
        return best
    }

    /** Builds `yyyy-MM-dd`, choosing the year closest to the trip when none is written. */
    fun resolve(year: Int?, month: Int, day: Int): String? {
        if (month !in 1..12 || day !in 1..31) return null
        fun make(y: Int): LocalDate? = runCatching { LocalDate.of(y, month, day) }.getOrNull()
        if (year != null) return make(year)?.toString()
        val anchor = tripStart ?: referenceDate
        return listOf(anchor.year - 1, anchor.year, anchor.year + 1).mapNotNull(::make).minByOrNull { abs(ChronoUnit.DAYS.between(anchor, it)) }?.toString()
    }

    companion object {
        private val months = listOf("jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec")
        private val weekdays = listOf("sun", "mon", "tue", "wed", "thu", "fri", "sat")
        private const val MONTH = "(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\\.?"
        private const val WEEKDAY = "(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\\.?"
        private fun rx(p: String) = Regex(p, RegexOption.IGNORE_CASE)
        private val isoDate = rx("""\b(\d{4})-(\d{1,2})-(\d{1,2})\b""")
        private val monthFirst = rx("(?:\\b$WEEKDAY,?\\s+)?\\b$MONTH\\s+(\\d{1,2})(?:st|nd|rd|th)?\\b(?:,?\\s+(\\d{4}))?")
        private val dayFirst = rx("(?:\\b$WEEKDAY,?\\s+)?\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+(?:of\\s+)?$MONTH(?:,?\\s+(\\d{4}))?")
        private val numericDate = rx("""(?:\b(?:mon|tue|wed|thu|fri|sat|sun)[a-z]*\.?,?\s+)?\b(\d{1,2})/(\d{1,2})(?:/(\d{2,4}))?\b""")
        private val dayNumber = rx("""^day\s+(\d{1,2})\b""")
        private val weekdayOnly = rx("^($WEEKDAY)\\b")
        private val bullet = rx("""^(?:[-*•·▪◦‣–—>]|\d{1,2}[.)]|\[[ xX]?\])\s+""")
        private val time = rx("""^(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?|am|pm|a|p)?(?:\s*(?:-|–|—|to)\s*(\d{1,2})(?:[:.](\d{2}))?\s*(a\.?m\.?|p\.?m\.?|am|pm)?)?(?=$|[\s:,\-–—|)])""")
        private val partOfDay = rx("""^(morning|afternoon|evening|night|tonight|noon|midday|midnight|late night|lunch|dinner|breakfast)\s*[:\-–—]\s*""")
        private val placeLabel = rx("""^(?:📍\s*|(?:location|address|where|place|meet at)\s*[:\-–]\s*)(.+)$""")
        private val noise = rx("""^(?:page\s+\d+(?:\s+of\s+\d+)?|\d+\s*(?:/|of)\s*\d+|[\W_]+)$""")

        /** "9am Breakfast" → ("9:00 AM", "Breakfast"); "14:30 – Museum" → ("2:30 PM", "Museum"); "Morning: Hike" → ("Morning", "Hike"). */
        fun leadingTime(line: String): Pair<String, String>? {
            partOfDay.find(line)?.let { m ->
                val word = m.groupValues[1].split(" ").joinToString(" ") { w -> w.lowercase().replaceFirstChar { it.uppercase() } }
                return word to line.substring(m.range.last + 1).trim()
            }
            val m = time.find(line) ?: return null
            fun g(i: Int) = m.groups[i]?.value
            val hour = g(1)?.toIntOrNull() ?: return null
            val minute = g(2)?.toIntOrNull()
            var meridiem = g(3)?.lowercase()?.replace(".", "")
            val endMeridiem = g(6)?.lowercase()?.replace(".", "")
            if (minute == null && meridiem == null && endMeridiem == null) return null
            if (meridiem == null && g(4) != null) meridiem = endMeridiem
            val start = format(hour, minute ?: 0, meridiem) ?: return null
            var display = start
            val endHour = g(4)?.toIntOrNull()
            if (endHour != null) format(endHour, g(5)?.toIntOrNull() ?: 0, endMeridiem ?: meridiem)?.let { end ->
                val joined = "$start–$end"
                if (joined.length <= ItineraryLimits.MAX_TIME) display = joined
            }
            val rest = line.substring(m.range.last + 1).trim(' ', ':', '-', '–', '—', '|', ',', ')')
            return display to rest
        }

        fun format(hour: Int, minute: Int, meridiem: String?): String? {
            if (minute !in 0..59) return null
            val mm = "%02d".format(minute)
            return when (meridiem?.firstOrNull()) {
                'a' -> if (hour in 1..12) "$hour:$mm AM" else null
                'p' -> if (hour in 1..12) "$hour:$mm PM" else null
                else -> when {
                    hour !in 0..23 -> null
                    hour == 0 -> "12:$mm AM"
                    hour >= 13 -> "${hour - 12}:$mm PM"
                    hour == 12 -> "12:$mm PM"
                    else -> "$hour:$mm"
                }
            }
        }

        /** "Dinner @ Bebo's Café" → ("Dinner", "Bebo's Café"). */
        fun splitPlace(text: String): Pair<String, String?> {
            for (sep in listOf(" @ ", " 📍 ")) {
                val i = text.indexOf(sep)
                if (i >= 0) {
                    val title = text.substring(0, i).trim(); val place = text.substring(i + sep.length).trim()
                    if (title.isNotEmpty() && place.isNotEmpty()) return title to place
                }
            }
            return text to null
        }

        private fun cleanTitle(text: String): String? =
            text.trim(' ', '-', '–', '—', ':', '|', ',', '.', '(', ')', '#', '*', '_', '\t').replace(Regex("""\s{2,}"""), " ").ifEmpty { null }

        private fun strip(regex: Regex, text: String) = regex.replace(text, "").trim(' ', '\t')
        private fun capture(regex: Regex, text: String) = regex.find(text)?.groupValues?.getOrNull(1)?.trim()?.ifEmpty { null }
    }
}
