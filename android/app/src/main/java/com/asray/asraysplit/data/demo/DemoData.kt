package com.asray.asraysplit.data.demo

import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.domain.SplitRule
import com.asray.asraysplit.core.model.ChatMessage
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.ExpensePayload
import com.asray.asraysplit.core.model.ItineraryDay
import com.asray.asraysplit.core.model.ItineraryItem
import com.asray.asraysplit.core.model.ItinerarySave
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.TripDraft
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.support.JsonCoding
import java.time.Duration
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

/**
 * Sample content for demo mode (store review, previews, first-run exploration). It is written only into an
 * [InMemoryServer]; there is no code path that uploads it to Supabase. Same data as iOS `DemoData`.
 */
object DemoData {
    val DEMO_USER_ID: UUID = UUID.fromString("00000000-DE30-4000-8000-000000000001")
    val MAYA_USER_ID: UUID = UUID.fromString("00000000-DE30-4000-8000-000000000002")

    suspend fun seed(server: InMemoryServer, user: UserID = DEMO_USER_ID, now: Instant = Instant.now()) {
        server.ensureProfile(user, "You")
        if (server.trips(user).isNotEmpty()) return
        val zone = ZoneId.of("Europe/Lisbon")
        val trip = server.createTrip(TripDraft(
            name = "Lisbon Escape", emoji = "🌊", baseCurrency = CurrencyCode.EUR, timezone = zone.id,
            startDate = now.minus(Duration.ofDays(3)).atZone(zone).toLocalDate(), endDate = now.plus(Duration.ofDays(4)).atZone(zone).toLocalDate(),
            budgetMinor = 200_000, guestNames = listOf("Sam", "Maya", "Jordan"),
        ), user)
        val ids = trip.participants.map { it.id }
        val me = trip.participantForUser(user)!!.id
        // Maya has the app and joined, so group features (chat) have someone to talk to.
        trip.participants.firstOrNull { it.displayName == "Maya" }?.let { maya ->
            val invite = server.createInvite(trip.id, TripRole.MEMBER, 1, 1, maya.id, user)
            server.ensureProfile(MAYA_USER_ID, "Maya")
            server.acceptInvite(invite.code, null, MAYA_USER_ID)
        }

        suspend fun equal(title: String, amount: Long, payer: ParticipantID, category: ExpenseCategory, hoursAgo: Double, method: PaymentMethod = PaymentMethod.CARD) {
            val shares = SplitRule.Equal(ids).allocate(amount)
            val payload = ExpensePayload(
                title = title, category = category, paymentMethod = method, spentAt = now.minusSeconds((hoursAgo * 3600).toLong()),
                splitMethod = SplitMethod.EQUAL, amountMinor = amount, currency = CurrencyCode.EUR,
                payments = listOf(ExpensePayload.Share(payer, amount)),
                allocations = shares.map { ExpensePayload.Share(it.key, it.value) },
                tags = if (method == PaymentMethod.CASH) listOf("cash") else emptyList(),
            )
            server.createExpense(trip.id, JsonCoding.json.encodeToString(ExpensePayload.serializer(), payload), user)
        }
        equal("Taberna da Rua", 18_640, me, ExpenseCategory.FOOD, 2.0)
        equal("Airport transfer", 5_400, ids[1], ExpenseCategory.TRANSPORT, 50.0)
        equal("Alfama apartment", 96_000, ids[2], ExpenseCategory.LODGING, 70.0)
        equal("Pastéis de Belém", 1_260, ids[3], ExpenseCategory.FOOD, 26.0, PaymentMethod.CASH)
        equal("Tram 28 tickets", 1_200, me, ExpenseCategory.TRANSPORT, 24.0, PaymentMethod.CASH)

        suspend fun say(body: String, from: UserID, minutesAgo: Double) =
            runCatching { server.postMessage(ChatMessage(UUID.randomUUID(), trip.id, from, "", body, now.minusSeconds((minutesAgo * 60).toLong())), false, from) }.getOrNull()
        say("Landed! Grabbing a taxi to the apartment", MAYA_USER_ID, 60.0 * 26)
        say("Pastéis de Belém tomorrow morning?", MAYA_USER_ID, 60.0 * 26 - 1)
        say("Yes!! I’m in", user, 60.0 * 25)?.let { server.setReaction(it.id, "❤️", true, MAYA_USER_ID) }
        say("Dinner at Taberna da Rua was so good", MAYA_USER_ID, 95.0)
        say("🔥🔥", MAYA_USER_ID, 94.0)
        say("I put it in the app, it’s split four ways", user, 90.0)

        // A small plan so the Plan and Map tabs have something to show.
        val start = trip.startDate ?: return
        server.saveItinerary(ItinerarySave(trip.id, listOf(
            ItineraryDay(date = start.toString(), title = "Arrival", items = listOf(
                ItineraryItem(time = "3:00 PM", title = "Check in to Alfama apartment", place = "Alfama, Lisbon", latitude = 38.7118, longitude = -9.1300),
                ItineraryItem(time = "8:00 PM", title = "Dinner at Taberna da Rua", place = "Rua das Flores", latitude = 38.7101, longitude = -9.1434),
            )),
            ItineraryDay(date = start.plusDays(1).toString(), title = "Belém", items = listOf(
                ItineraryItem(time = "9:30 AM", title = "Pastéis de Belém", place = "R. de Belém 84", latitude = 38.6975, longitude = -9.2032),
                ItineraryItem(time = "11:00 AM", title = "Jerónimos Monastery", place = "Praça do Império", latitude = 38.6979, longitude = -9.2068),
            )),
            ItineraryDay(date = start.plusDays(2).toString(), title = "Tram 28 + Castelo", items = listOf(
                ItineraryItem(time = "10:00 AM", title = "Ride Tram 28", place = "Martim Moniz", latitude = 38.7163, longitude = -9.1360),
                ItineraryItem(time = "1:00 PM", title = "Castelo de São Jorge", place = "Castelo", latitude = 38.7139, longitude = -9.1335),
            )),
        ), null), 0, user)
    }
}
