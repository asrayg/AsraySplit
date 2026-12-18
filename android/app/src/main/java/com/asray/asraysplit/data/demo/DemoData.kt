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
        // Plain JVM unit tests have no android.graphics; the album is a nice-to-have there.
        runCatching { seedPhotos(server, trip.id, user, now) }
    }

    /** Nine drawn "trip photos" (sky, sun, sea and hills in sunset colours), the last two filed in a Sintra folder. */
    private suspend fun seedPhotos(server: InMemoryServer, tripId: UUID, user: UserID, now: Instant) {
        val palettes = listOf(
            intArrayOf(0xFFFA9E61.toInt(), 0xFFFDDB9E.toInt(), 0xFF216B9E.toInt(), 0xFF8C5445.toInt()),
            intArrayOf(0xFF66B3F2.toInt(), 0xFFD9F0FF.toInt(), 0xFF0D78B3.toInt(), 0xFFDB8C5C.toInt()),
            intArrayOf(0xFF8C59B8.toInt(), 0xFFFA947A.toInt(), 0xFF333D73.toInt(), 0xFF2E2947.toInt()),
            intArrayOf(0xFFFACC73.toInt(), 0xFFFFF2CC.toInt(), 0xFF33999E.toInt(), 0xFF5C8C4D.toInt()),
        )
        val folder = server.saveFolder(tripId, UUID.randomUUID(), "Sintra", user)
        val sintra = mutableListOf<UUID>()
        for (index in 0 until 9) {
            val (sky, glow, sea, land) = palettes[index % palettes.size].toList()
            val w = 900; val h = if (index % 3 == 1) 1200 else 900
            val bmp = android.graphics.Bitmap.createBitmap(w, h, android.graphics.Bitmap.Config.ARGB_8888)
            val canvas = android.graphics.Canvas(bmp)
            val paint = android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG)
            paint.shader = android.graphics.LinearGradient(0f, 0f, 0f, h * 0.62f, sky, glow, android.graphics.Shader.TileMode.CLAMP)
            canvas.drawRect(0f, 0f, w.toFloat(), h.toFloat(), paint); paint.shader = null
            val horizon = h * (0.55f + (index % 3) * 0.04f)
            val sun = (70 + (index * 23) % 60).toFloat()
            paint.color = 0xD9FFFFFF.toInt()
            canvas.drawOval(w * (0.2f + (index % 4) * 0.17f), horizon - sun * 1.6f, w * (0.2f + (index % 4) * 0.17f) + sun, horizon - sun * 0.6f, paint)
            paint.color = sea; canvas.drawRect(0f, horizon, w.toFloat(), h.toFloat(), paint)
            paint.color = land
            val hill = android.graphics.Path().apply {
                moveTo(0f, h.toFloat()); lineTo(0f, horizon - 40 - (index % 2) * 60)
                quadTo(w * 0.25f, horizon - 140, w * 0.55f, h * 0.82f); close()
            }
            canvas.drawPath(hill, paint)
            paint.color = 0x40FFFFFF
            for (row in 0 until 4) canvas.drawRect(w * 0.6f, horizon + 30 + row * 38, w * 0.6f + w * 0.3f - row * 40, horizon + 34 + row * 38, paint)
            val out = java.io.ByteArrayOutputStream(); bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG, 80, out); bmp.recycle()
            val data = out.toByteArray()
            val uploader = if (index % 2 == 0) MAYA_USER_ID else user
            val photo = com.asray.asraysplit.core.model.TripPhoto(id = UUID.randomUUID(), tripId = tripId, uploaderId = uploader,
                uploaderName = if (index % 2 == 0) "Maya" else "You", width = w, height = h, byteSize = data.size,
                takenAt = now.minus(Duration.ofHours(7L * index)))
            runCatching { server.uploadPhoto(photo, data, false, uploader) }.onSuccess { if (index >= 7) sintra += photo.id }
        }
        if (sintra.isNotEmpty()) server.movePhotos(tripId, sintra, folder.id, user)
    }
}
