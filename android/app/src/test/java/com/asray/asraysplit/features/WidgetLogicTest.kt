package com.asray.asraysplit.features

import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.model.ItineraryDay
import com.asray.asraysplit.core.model.ItineraryItem
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.features.widget.WidgetBalance
import com.asray.asraysplit.features.widget.WidgetLogic
import com.asray.asraysplit.features.widget.WidgetPlanItem
import com.asray.asraysplit.features.widget.WidgetSnapshot
import com.asray.asraysplit.features.widget.WidgetTrip
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.Instant
import java.time.LocalDate
import java.util.Locale

class WidgetLogicTest {
    private fun trip(
        id: String = "a", start: String? = "2026-12-16", end: String? = "2026-12-22", tz: String = "Europe/Lisbon",
        plan: List<WidgetPlanItem> = emptyList(),
    ) = WidgetTrip(id = id, name = "Trip $id", startDate = start, endDate = end, timezone = tz, plan = plan)

    private fun at(iso: String) = Instant.parse(iso)

    // Day counting

    @Test fun dayLabelDuringBeforeAndAfter() {
        val t = trip()
        assertEquals("Day 1 of 7", WidgetLogic.dayLabel(t, at("2026-12-16T00:30:00Z")))
        assertEquals("Day 3 of 7", WidgetLogic.dayLabel(t, at("2026-12-18T12:00:00Z")))
        assertEquals("Day 7 of 7", WidgetLogic.dayLabel(t, at("2026-12-22T23:59:00Z")))
        assertEquals("Tomorrow", WidgetLogic.dayLabel(t, at("2026-12-15T10:00:00Z")))
        assertEquals("In 5 days", WidgetLogic.dayLabel(t, at("2026-12-11T10:00:00Z")))
        assertEquals("Trip ended", WidgetLogic.dayLabel(t, at("2026-12-23T00:01:00Z")))
        assertNull(WidgetLogic.dayLabel(trip(start = null, end = null), at("2026-12-18T12:00:00Z")))
        assertEquals("Day 1 of 1", WidgetLogic.dayLabel(trip(end = null), at("2026-12-16T12:00:00Z")))
    }

    @Test fun dayCountsUseTheTripsTimeZoneNotTheDevices() {
        // 2026-12-16 04:00 UTC is still Dec 15 in Los Angeles but already Dec 16 in Tokyo.
        val instant = at("2026-12-16T04:00:00Z")
        assertEquals("Tomorrow", WidgetLogic.dayLabel(trip(tz = "America/Los_Angeles"), instant))
        assertEquals("Day 1 of 7", WidgetLogic.dayLabel(trip(tz = "Asia/Tokyo"), instant))
        // Day rolls over at trip-local midnight: 15:00 UTC is midnight in Tokyo.
        assertEquals("Day 2 of 7", WidgetLogic.dayLabel(trip(tz = "Asia/Tokyo"), at("2026-12-16T15:00:00Z")))
        assertEquals("Day 1 of 7", WidgetLogic.dayLabel(trip(tz = "Asia/Tokyo"), at("2026-12-16T14:59:00Z")))
        // A bad zone falls back to UTC rather than crashing the widget.
        assertEquals("Day 1 of 7", WidgetLogic.dayLabel(trip(tz = "Not/AZone"), at("2026-12-16T00:00:00Z")))
    }

    @Test fun dayCountSurvivesDaylightSavingChange() {
        // Europe/Lisbon springs forward to UTC+1 on 2027-03-28, so that night's midnight is 23:00 UTC.
        val t = trip(start = "2027-03-27", end = "2027-03-30")
        assertEquals("Day 2 of 4", WidgetLogic.dayLabel(t, at("2027-03-28T22:59:00Z")))
        assertEquals("Day 3 of 4", WidgetLogic.dayLabel(t, at("2027-03-28T23:00:00Z")))
    }

    // Next item

    private val plan = listOf(
        WidgetPlanItem("2026-12-18", "Morning", WidgetLogic.minuteOf("Morning"), "Coffee"),
        WidgetPlanItem("2026-12-18", "11:00 AM", 660, "Museum"),
        WidgetPlanItem("2026-12-18", null, null, "Wander Alfama"),
        WidgetPlanItem("2026-12-18", "8:00 PM", 1200, "Dinner"),
        WidgetPlanItem("2026-12-19", null, null, "Beach day"),
        WidgetPlanItem("2026-12-20", "9:30 AM", 570, "Sintra"),
    )

    @Test fun nextItemPicksTheFirstThatHasntStarted() {
        val t = trip(plan = plan) // Lisbon is UTC+0 in December.
        assertEquals("Coffee", WidgetLogic.nextItem(t, at("2026-12-18T08:00:00Z"))?.title)
        assertEquals("Museum", WidgetLogic.nextItem(t, at("2026-12-18T10:00:00Z"))?.title)
        assertEquals("Museum", WidgetLogic.nextItem(t, at("2026-12-18T11:00:30Z"))?.title)
        // Untimed items inherit the time before them, so "Wander" is past once the museum is.
        assertEquals("Dinner", WidgetLogic.nextItem(t, at("2026-12-18T11:01:00Z"))?.title)
        assertEquals("Beach day", WidgetLogic.nextItem(t, at("2026-12-18T20:01:00Z"))?.title)
        assertEquals("Sintra", WidgetLogic.nextItem(t, at("2026-12-19T12:00:00Z"))?.title)
        assertNull(WidgetLogic.nextItem(t, at("2026-12-20T10:00:00Z")))
        assertEquals("Coffee", WidgetLogic.nextItem(t, at("2026-12-10T10:00:00Z"))?.title)
    }

    @Test fun nextItemTimesAreTripLocal() {
        // Dinner at 8 PM Tokyo is 11:00 UTC.
        val t = trip(tz = "Asia/Tokyo", plan = listOf(WidgetPlanItem("2026-12-18", "8:00 PM", 1200, "Dinner"), WidgetPlanItem("2026-12-19", "9:00 AM", 540, "Temple")))
        assertEquals("Dinner", WidgetLogic.nextItem(t, at("2026-12-18T10:59:00Z"))?.title)
        assertEquals("Temple", WidgetLogic.nextItem(t, at("2026-12-18T11:01:00Z"))?.title)
    }

    @Test fun whenLabels() {
        val today = LocalDate.parse("2026-12-18") // Friday
        val us = Locale.US
        assertEquals("Today · 8:00 PM", WidgetLogic.whenLabel(WidgetPlanItem("2026-12-18", "8:00 PM", 1200, "x"), today, us))
        assertEquals("Tomorrow", WidgetLogic.whenLabel(WidgetPlanItem("2026-12-19", null, null, "x"), today, us))
        assertEquals("Sun · 9:30 AM", WidgetLogic.whenLabel(WidgetPlanItem("2026-12-20", "9:30 AM", 570, "x"), today, us))
        assertEquals("Jan 3 · 9:30 AM", WidgetLogic.whenLabel(WidgetPlanItem("2027-01-03", "9:30 AM", 570, "x"), today, us))
    }

    @Test fun parsesPlanTimes() {
        assertEquals(9 * 60 + 30, WidgetLogic.minuteOf("9:30 AM"))
        assertEquals(0, WidgetLogic.minuteOf("12:00 AM"))
        assertEquals(12 * 60, WidgetLogic.minuteOf("12:00 PM"))
        assertEquals(14 * 60 + 30, WidgetLogic.minuteOf("14:30"))
        assertEquals(9 * 60, WidgetLogic.minuteOf("9:00 AM–11:00 AM"))
        assertEquals(15 * 60, WidgetLogic.minuteOf("3pm"))
        assertEquals(9 * 60, WidgetLogic.minuteOf("Morning"))
        assertEquals(22 * 60, WidgetLogic.minuteOf("Late Night"))
        assertNull(WidgetLogic.minuteOf("9"))
        assertNull(WidgetLogic.minuteOf("25:00"))
        assertNull(WidgetLogic.minuteOf("13:00 PM"))
        assertNull(WidgetLogic.minuteOf("TBD"))
        assertNull(WidgetLogic.minuteOf(null))
    }

    @Test fun planItemsSkipUndatedDays() {
        val items = WidgetLogic.planItems(listOf(
            ItineraryDay(date = null, items = listOf(ItineraryItem(title = "Ideas"))),
            ItineraryDay(date = "2026-12-18", items = listOf(ItineraryItem(time = "3:00 PM", title = "Check in", place = "Alfama"))),
        ))
        assertEquals(listOf(WidgetPlanItem("2026-12-18", "3:00 PM", 900, "Check in", "Alfama")), items)
    }

    @Test fun nextBoundaryIsTheNextItemOrMidnight() {
        val t = trip(plan = plan)
        assertEquals(at("2026-12-18T11:01:00Z"), WidgetLogic.nextBoundary(WidgetSnapshot(1, 1, listOf(t)), at("2026-12-18T10:00:00Z")))
        assertEquals(at("2026-12-19T00:00:00Z"), WidgetLogic.nextBoundary(WidgetSnapshot(1, 1, listOf(t)), at("2026-12-18T21:00:00Z")))
        assertNull(WidgetLogic.nextBoundary(WidgetSnapshot.EMPTY, at("2026-12-18T21:00:00Z")))
    }

    // Balance text

    @Test fun balanceText() {
        val trip = makeTrip(CurrencyCode.EUR, listOf("Ana Lima", "Sam Park", "Cy"))
        val (ana, sam, cy) = trip.participants.map { it.id }
        val eu = Locale.US
        assertEquals(WidgetBalance(WidgetBalance.Kind.OWE, "You owe Sam €42.10"),
            WidgetLogic.balance(trip, ana, -4210, listOf(SuggestedTransfer(ana, sam, 4210)), eu))
        assertEquals(WidgetBalance(WidgetBalance.Kind.OWE, "You owe €60.00"),
            WidgetLogic.balance(trip, ana, -6000, listOf(SuggestedTransfer(ana, sam, 4000), SuggestedTransfer(ana, cy, 2000)), eu))
        assertEquals(WidgetBalance(WidgetBalance.Kind.OWED, "You’re owed €18.00"),
            WidgetLogic.balance(trip, ana, 1800, listOf(SuggestedTransfer(sam, ana, 1800)), eu))
        assertEquals(WidgetBalance(WidgetBalance.Kind.SETTLED, "All settled"), WidgetLogic.balance(trip, ana, 0, emptyList(), eu))
        assertEquals(WidgetBalance.NONE, WidgetLogic.balance(trip, null, -100, emptyList(), eu))
        // Zero-decimal currencies keep their own digits.
        val yen = makeTrip(CurrencyCode.JPY, listOf("Ana", "Ben"))
        assertEquals("You’re owed ¥1,200", WidgetLogic.balance(yen, yen.participants[0].id, 1200, emptyList(), eu).text)
    }

    // Trip choice and empty states

    @Test fun defaultTripPrefersNowThenNextThenLatest() {
        val now = at("2026-12-18T12:00:00Z")
        val past = trip("past", "2026-11-01", "2026-11-05")
        val later = trip("later", "2027-02-01", "2027-02-04")
        val soon = trip("soon", "2026-12-28", "2027-01-02")
        val current = trip("current", "2026-12-16", "2026-12-22")
        val undated = trip("undated", null, null)
        assertEquals("current", WidgetLogic.defaultTrip(listOf(past, later, soon, current, undated), now)?.id)
        assertEquals("soon", WidgetLogic.defaultTrip(listOf(past, later, soon, undated), now)?.id)
        assertEquals("past", WidgetLogic.defaultTrip(listOf(past, undated, trip("older", "2026-01-01", "2026-01-02")), now)?.id)
        assertEquals("undated", WidgetLogic.defaultTrip(listOf(undated), now)?.id)
        assertNull(WidgetLogic.defaultTrip(emptyList(), now))
    }

    @Test fun resolveFallsBackWhenThePickedTripIsGone() {
        val now = at("2026-12-18T12:00:00Z")
        val snapshot = WidgetSnapshot(1, 1, listOf(trip("a", "2027-02-01", "2027-02-04"), trip("b")))
        assertEquals("a", WidgetLogic.resolve(snapshot, "a", now)?.id)
        assertEquals("b", WidgetLogic.resolve(snapshot, "deleted", now)?.id)
        assertEquals("b", WidgetLogic.resolve(snapshot, null, now)?.id)
        assertNull(WidgetLogic.resolve(WidgetSnapshot.EMPTY, "a", now))
    }

    @Test fun contentForATripWithNoPlanOrDates() {
        val c = WidgetLogic.content(trip(start = null, end = null), at("2026-12-18T12:00:00Z"))
        assertNull(c.dayLabel); assertNull(c.nextTitle); assertNull(c.nextWhen)
        assertEquals(WidgetBalance.NONE, c.balance)
    }

    @Test fun buildsATripFromAppModelsAndRoundTripsJson() {
        val app = makeTrip(CurrencyCode.EUR, listOf("Ana", "Sam")).copy(name = "Lisbon", emoji = "🇵🇹", iconPath = "t/p.jpg",
            startDate = LocalDate.parse("2026-12-16"), endDate = LocalDate.parse("2026-12-22"), timezone = "Europe/Lisbon")
        val (ana, sam) = app.participants.map { it.id }
        val built = WidgetLogic.trip(app, ana, -4210, listOf(SuggestedTransfer(ana, sam, 4210)), emptyList(), "x.jpg", locale = Locale.US)
        assertEquals("You owe Sam €42.10", built.balance.text)
        assertEquals("t/p.jpg", built.iconPath); assertEquals("x.jpg", built.photoFile)
        // No photo downloaded yet: no path recorded, so the next write retries.
        assertNull(WidgetLogic.trip(app, ana, 0, emptyList(), emptyList(), null).iconPath)
        // Photo removed: back to the emoji.
        assertNull(WidgetLogic.trip(app.copy(iconPath = null), ana, 0, emptyList(), emptyList(), "x.jpg").photoFile)
        val snapshot = WidgetSnapshot(generatedAt = 5, trips = listOf(built))
        val json = JsonCoding.json.encodeToString(WidgetSnapshot.serializer(), snapshot)
        assertEquals(snapshot, JsonCoding.json.decodeFromString(WidgetSnapshot.serializer(), json))
    }
}
