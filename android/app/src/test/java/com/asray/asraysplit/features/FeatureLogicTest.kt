package com.asray.asraysplit.features

import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.domain.SplitRule
import com.asray.asraysplit.core.model.ChatMessage
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.ExpensePayload
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.TripSummary
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.data.local.CachedExpense
import com.asray.asraysplit.data.sync.OutboxCoalescer
import com.asray.asraysplit.data.sync.OutboxKind
import com.asray.asraysplit.data.sync.OutboxOperation
import com.asray.asraysplit.data.sync.SyncState
import com.asray.asraysplit.features.chat.ChatLayout
import com.asray.asraysplit.features.chat.ChatStore
import com.asray.asraysplit.features.money.ActivityText
import com.asray.asraysplit.features.money.ExpenseEditorModel
import com.asray.asraysplit.features.money.ExpenseFilter
import com.asray.asraysplit.features.money.TripInsights
import com.asray.asraysplit.features.plan.ItineraryTextParser
import com.asray.asraysplit.features.trips.TripExporter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.time.Instant
import java.time.LocalDate
import java.util.UUID

class OutboxCoalescerTest {
    private fun op(kind: OutboxKind, entity: UUID, payload: String? = null, revision: Int? = null) =
        OutboxOperation(tripId = UUID.randomUUID(), entityId = entity, kind = kind, payload = payload, expectedRevision = revision, createdAt = Instant.now(), nextAttemptAt = Instant.now())

    @Test fun mergeRules() {
        val entity = UUID.randomUUID()
        val create = op(OutboxKind.CREATE_EXPENSE, entity, "v1")
        val merged = (OutboxCoalescer.merge(create, op(OutboxKind.UPDATE_EXPENSE, entity, "v2", 1)) as OutboxCoalescer.Resolution.Replace).with
        assertEquals(OutboxKind.CREATE_EXPENSE, merged.kind)
        assertEquals("v2", merged.payload)
        assertEquals(OutboxCoalescer.Resolution.Cancel(create.id), OutboxCoalescer.merge(create, op(OutboxKind.DELETE_EXPENSE, entity, revision = 1)))

        val update = op(OutboxKind.UPDATE_EXPENSE, entity, "a", 4)
        val updated = (OutboxCoalescer.merge(update, op(OutboxKind.UPDATE_EXPENSE, entity, "b", 5)) as OutboxCoalescer.Resolution.Replace).with
        assertEquals("keeps the revision the user started from", 4, updated.expectedRevision)
        val deleted = (OutboxCoalescer.merge(update, op(OutboxKind.DELETE_EXPENSE, entity, revision = 5)) as OutboxCoalescer.Resolution.Replace).with
        assertEquals(OutboxKind.DELETE_EXPENSE, deleted.kind)
        assertEquals(4, deleted.expectedRevision)
        assertEquals("a", deleted.payload)
        val undone = (OutboxCoalescer.merge(deleted, op(OutboxKind.RESTORE_EXPENSE, entity, revision = 6)) as OutboxCoalescer.Resolution.Replace).with
        assertEquals(OutboxKind.UPDATE_EXPENSE, undone.kind)
        assertEquals("a", undone.payload)
        assertEquals(4, undone.expectedRevision)

        val new = op(OutboxKind.CREATE_EXPENSE, UUID.randomUUID())
        assertEquals(OutboxCoalescer.Resolution.Append(new), OutboxCoalescer.merge(null, new))
    }

    @Test fun sentOperationsAreNeverRewritten() {
        val entity = UUID.randomUUID()
        val create = op(OutboxKind.CREATE_EXPENSE, entity, "v1").copy(attempts = 1)
        val update = op(OutboxKind.UPDATE_EXPENSE, entity, "v2", 1)
        assertEquals(OutboxCoalescer.Resolution.Append(update), OutboxCoalescer.merge(create, update))
        val delete = op(OutboxKind.DELETE_EXPENSE, entity, revision = 1)
        assertEquals(OutboxCoalescer.Resolution.Append(delete), OutboxCoalescer.merge(create, delete))
        val settle = op(OutboxKind.RECORD_SETTLEMENT, entity, "s").copy(attempts = 2)
        val undo = op(OutboxKind.DELETE_SETTLEMENT, entity, revision = 1)
        assertEquals(OutboxCoalescer.Resolution.Append(undo), OutboxCoalescer.merge(settle, undo))
    }

    @Test fun repeatedCreateIsOneCreate() {
        val entity = UUID.randomUUID()
        val create = op(OutboxKind.CREATE_EXPENSE, entity, "v1")
        assertEquals(OutboxCoalescer.Resolution.Replace(create.id, create), OutboxCoalescer.merge(create, op(OutboxKind.CREATE_EXPENSE, entity, "v1")))
        val merged = (OutboxCoalescer.merge(create, op(OutboxKind.CREATE_EXPENSE, entity, "v2")) as OutboxCoalescer.Resolution.Replace).with
        assertEquals("v2", merged.payload)
        val update = (OutboxCoalescer.merge(create.copy(attempts = 1), op(OutboxKind.CREATE_EXPENSE, entity, "v2")) as OutboxCoalescer.Resolution.Append).operation
        assertEquals(OutboxKind.UPDATE_EXPENSE, update.kind)
        assertEquals(1, update.expectedRevision)
    }

    @Test fun backoffGrowsAndCaps() {
        assertTrue(OutboxCoalescer.backoff(1, 1.0) < OutboxCoalescer.backoff(3, 1.0))
        assertEquals(300.0, OutboxCoalescer.backoff(30, 1.0), 0.0)
    }
}

class ExpenseEditorModelTest {
    @Test fun equalSplitPayload() {
        val trip = makeTrip()
        val model = ExpenseEditorModel(trip, me = trip.participants[0].id)
        model.title = "Groceries"
        model.amountMinor = 1000
        assertTrue(model.canSave)
        val payload = model.makePayload()
        assertEquals(1000L, payload.allocations.sumOf { it.amountMinor })
        assertEquals(trip.participants[0].id, payload.payments.first().participantId)
        payload.validate(CurrencyCode.USD, trip.participants.map { it.id }.toSet())
    }

    @Test fun validationMessages() {
        val trip = makeTrip()
        val ids = trip.participants.map { it.id }
        val model = ExpenseEditorModel(trip, me = ids[0])
        assertNotNull(model.validationMessage)
        model.title = "Hotel"
        model.amountMinor = 30_000
        model.setSplitMethod(SplitMethod.EXACT)
        assertTrue("switching seeds exact values from the equal split", model.canSave)
        model.exactValues[ids[0]] = 0
        assertFalse(model.canSave)
        assertNotNull(model.remainingExactMinor)
        model.setSplitMethod(SplitMethod.PERCENTAGE)
        model.percentValues.clear(); model.percentValues.putAll(mapOf(ids[0] to BigDecimal(50), ids[1] to BigDecimal(30), ids[2] to BigDecimal(20)))
        assertTrue(model.canSave)
        model.setCurrency(CurrencyCode.of("EUR")!!)
        assertFalse("foreign currency needs a rate", model.canSave)
        model.exchangeRate = BigDecimal("1.1")
        assertTrue(model.canSave)
        assertEquals(33_000L, model.baseAmount?.minorUnits)
    }

    @Test fun editingPreservesIdentity() {
        val trip = makeTrip()
        val ids = trip.participants.map { it.id }
        val original = ExpensePayload(title = "Taxi", category = ExpenseCategory.TRANSPORT, paymentMethod = PaymentMethod.CARD, spentAt = Instant.now(), splitMethod = SplitMethod.SHARES,
            amountMinor = 900, currency = CurrencyCode.USD, payments = listOf(ExpensePayload.Share(ids[1], 900)),
            allocations = listOf(ExpensePayload.Share(ids[0], 600, BigDecimal(2)), ExpensePayload.Share(ids[1], 300, BigDecimal.ONE)))
            .optimisticExpense(trip.id, CurrencyCode.USD, 3, null)
        val model = ExpenseEditorModel(trip, editing = original, me = ids[0])
        assertEquals(SplitMethod.SHARES, model.splitMethod)
        assertEquals(0, BigDecimal(2).compareTo(model.shareValues[ids[0]]))
        model.amountMinor = 1200
        val payload = model.makePayload()
        assertEquals(original.id, payload.id)
        assertEquals(original.idempotencyKey, payload.idempotencyKey)
        assertEquals(800L, payload.allocations.first { it.participantId == ids[0] }.amountMinor)
    }

    @Test fun tagNormalization() {
        assertEquals("cafe", ExpenseEditorModel.normalizedTag("Café"))
        assertEquals("road-trip", ExpenseEditorModel.normalizedTag("  Road Trip "))
        assertNull(ExpenseEditorModel.normalizedTag("東京"))
        assertEquals("a", ExpenseEditorModel.normalizedTag("--a"))
    }
}

class FilterChatPlanTest {
    @Test fun expenseFilterMatches() {
        val trip = makeTrip()
        val ids = trip.participants.map { it.id }
        val expense = ExpensePayload(title = "Dinner", category = ExpenseCategory.FOOD, paymentMethod = PaymentMethod.CARD, spentAt = Instant.now(), splitMethod = SplitMethod.EQUAL,
            amountMinor = 1000, currency = CurrencyCode.USD, payments = listOf(ExpensePayload.Share(ids[0], 1000)),
            allocations = SplitRule.Equal(ids).allocate(1000).map { ExpensePayload.Share(it.key, it.value) }).optimisticExpense(trip.id, CurrencyCode.USD, 1, null)
        val cached = CachedExpense(expense, SyncState.SYNCED)
        assertTrue(ExpenseFilter(query = "ben").matches(cached, trip))
        assertTrue(ExpenseFilter(query = "10.00").matches(cached, trip))
        assertFalse(ExpenseFilter(query = "taxi").matches(cached, trip))
        assertFalse(ExpenseFilter(onlyUnsynced = true).matches(cached, trip))
        assertTrue(ExpenseFilter(payer = ids[0], category = ExpenseCategory.FOOD).matches(cached, trip))
        assertEquals(2, ExpenseFilter(payer = ids[0], category = ExpenseCategory.FOOD).activeCount)
    }

    @Test fun chatPartsSplitLongMessagesAtWhitespace() {
        val text = ("word ".repeat(500)).trim()
        val parts = ChatStore.parts(text, 100)
        assertTrue(parts.all { it.codePointCount(0, it.length) <= 100 })
        assertEquals(text.replace(" ", ""), parts.joinToString("").replace(" ", ""))
        assertEquals(listOf("hi"), ChatStore.parts("  hi  "))
    }

    @Test fun chatLayoutGroupsAndJumboEmoji() {
        val sender = UUID.randomUUID()
        val t = Instant.parse("2026-01-01T10:00:00Z")
        fun msg(at: Instant, from: UUID = sender) = ChatMessage(UUID.randomUUID(), UUID.randomUUID(), from, "A", "hi", at)
        assertTrue(ChatLayout.groups(msg(t.plusSeconds(60)), msg(t)))
        assertFalse(ChatLayout.groups(msg(t.plusSeconds(600)), msg(t)))
        assertFalse(ChatLayout.groups(msg(t.plusSeconds(60), UUID.randomUUID()), msg(t)))
        assertTrue(ChatLayout.showsTimeHeader(msg(t.plusSeconds(3600)), msg(t)))
        assertTrue(ChatLayout.isJumboEmoji("😂"))
        assertTrue(ChatLayout.isJumboEmoji("❤️👍"))
        assertFalse(ChatLayout.isJumboEmoji("ok 😂"))
        assertEquals(37.0 to -9.0, ChatMessage("x".let { UUID.randomUUID() }, UUID.randomUUID(), null, "", ChatMessage.locationBody(37.0, -9.0, "Ana is here"), t).pinnedCoordinate)
    }

    @Test fun itineraryParser() {
        val parser = ItineraryTextParser(LocalDate.of(2026, 11, 26), LocalDate.of(2026, 11, 30))
        val days = parser.parse("Puerto Rico Trip\nNov 26 – Dec 1\n\nThursday, Nov 27 – Old San Juan\n9am Breakfast @ Café Manolín\n  - get the mallorca\n2:30pm - 4pm Castillo San Felipe\nLocation: Calle Norzagaray\nDay 3\nMorning: Hike El Yunque")
        assertEquals(2, days.size)
        assertEquals("2026-11-27", days[0].date)
        assertEquals("Old San Juan", days[0].title)
        assertEquals("9:00 AM", days[0].items[0].time)
        assertEquals("Breakfast", days[0].items[0].title)
        assertEquals("Café Manolín", days[0].items[0].place)
        assertEquals("get the mallorca", days[0].items[0].notes)
        assertEquals("2:30 PM–4:00 PM", days[0].items[1].time)
        assertEquals("Calle Norzagaray", days[0].items[1].place)
        assertEquals("2026-11-28", days[1].date)
        assertEquals("Morning", days[1].items[0].time)
        assertNull(ItineraryTextParser.leadingTime("3 beaches"))
        assertEquals("2:30 PM" to "Museum", ItineraryTextParser.leadingTime("14:30 – Museum"))
    }

    @Test fun insightsAreDerivedFromFacts() {
        val trip = makeTrip()
        val day = LocalDate.of(2027, 1, 15)
        val summary = TripSummary(trip.id, CurrencyCode.USD, 10_000, 12_000, 3,
            listOf(TripSummary.CategoryTotal(ExpenseCategory.FOOD, 9_000, 2), TripSummary.CategoryTotal(ExpenseCategory.TRANSPORT, 3_000, 1)),
            listOf(TripSummary.DayTotal(day, 4_000), TripSummary.DayTotal(day.plusDays(1), 8_000)),
            listOf(TripSummary.ParticipantTotal(trip.participants[0].id, 4_000, 12_000)))
        val insights = TripInsights.make(summary, trip)
        assertTrue(insights.any { it.id == "top-category" && it.text.contains("75%") })
        assertTrue(insights.any { it.id == "budget" && it.text.contains("Over budget") })
        assertTrue(insights.any { it.id == "payer" && it.text.contains("Ana") })
    }

    @Test fun csvEscapesFormulasAndQuotes() {
        assertEquals("\"Dinner, \"\"fancy\"\"\"", TripExporter.escape("Dinner, \"fancy\""))
        assertEquals("'=SUM(A1)", TripExporter.escape("=SUM(A1)"))
        assertEquals("-5.00", TripExporter.escape("-5.00"))
    }

    @Test fun activityDescribesEvents() {
        val trip = makeTrip()
        val event = com.asray.asraysplit.core.model.ActivityEvent(1, trip.id, null, "expense_created", null,
            kotlinx.serialization.json.buildJsonObject { put("description", kotlinx.serialization.json.JsonPrimitive("Taxi")); put("amount_minor", kotlinx.serialization.json.JsonPrimitive(1250)); put("currency", kotlinx.serialization.json.JsonPrimitive("USD")) },
            Instant.now())
        assertEquals("Someone added “Taxi” \$12.50", ActivityText.describe(event, trip, null))
    }
}
