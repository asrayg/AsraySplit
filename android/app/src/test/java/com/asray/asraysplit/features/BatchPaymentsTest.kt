package com.asray.asraysplit.features

import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.domain.sortKey
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.PaymentParseResult
import com.asray.asraysplit.core.model.SettlementPayload
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.data.demo.DemoData
import com.asray.asraysplit.data.demo.InMemoryBackend
import com.asray.asraysplit.data.demo.InMemoryServer
import com.asray.asraysplit.features.money.BatchPaymentsModel
import com.asray.asraysplit.features.money.BatchPaymentsModel.Phase
import com.asray.asraysplit.features.money.BatchPaymentsModel.RowStatus
import com.asray.asraysplit.features.money.PaymentTextParser
import com.asray.asraysplit.features.money.SettleUpText
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale
import java.util.UUID

class PaymentTextParserTest {
    private val trip = makeTrip(CurrencyCode.EUR, listOf("You", "Sam", "Maya", "Jordan"))
    private val you = trip.participants[0].id
    private val sam = trip.participants[1].id
    private val maya = trip.participants[2].id
    private val jordan = trip.participants[3].id

    @Test fun readsSimpleLines() {
        val result = PaymentTextParser.parse("Maya paid Sam 40, I paid Jordan 25 cash", trip, you)
        assertEquals(2, result.items.size)
        assertTrue(result.unparsed.isEmpty())
        val first = result.items[0]
        assertEquals(maya.sortKey, first.fromParticipantId)
        assertEquals(sam.sortKey, first.toParticipantId)
        assertEquals(4_000L, first.amountMinor)
        assertEquals("other", first.method)
        assertEquals("EUR", first.currency)
        assertEquals("Maya paid Sam 40", first.sourceText)
        assertEquals("high", first.confidence)
        val second = result.items[1]
        assertEquals(you.sortKey, second.fromParticipantId)
        assertEquals(jordan.sortKey, second.toParticipantId)
        assertEquals(2_500L, second.amountMinor)
        assertEquals("cash", second.method)
    }

    @Test fun readsSlangDecimalsAndDirection() {
        val result = PaymentTextParser.parse("maya venmo'd sam €12.50\njordan paid me back 25,5 cash; Sam got 8 from Jordan", trip, you)
        assertEquals(3, result.items.size)
        assertEquals(listOf(maya.sortKey, sam.sortKey, 1_250L, "venmo"), result.items[0].let { listOf(it.fromParticipantId, it.toParticipantId, it.amountMinor, it.method) })
        assertEquals(listOf(jordan.sortKey, you.sortKey, 2_550L, "cash"), result.items[1].let { listOf(it.fromParticipantId, it.toParticipantId, it.amountMinor, it.method) })
        // "got … from" reverses the direction; no payment verb, so it's flagged.
        assertEquals(listOf(jordan.sortKey, sam.sortKey, 800L), result.items[2].let { listOf(it.fromParticipantId, it.toParticipantId, it.amountMinor) })
        assertEquals("low", result.items[2].confidence)
    }

    @Test fun unreadableLinesAreReturned() {
        val result = PaymentTextParser.parse("Maya paid 40\nthanks everyone!\nSam paid Maya", trip, you)
        assertTrue(result.items.isEmpty())
        assertEquals(listOf("Maya paid 40", "thanks everyone", "Sam paid Maya"), result.unparsed)
    }

    @Test fun withoutMeSelfWordsAreIgnored() {
        val result = PaymentTextParser.parse("I paid Jordan 25", trip, null)
        assertTrue(result.items.isEmpty())
    }

    @Test fun demoBackendParsesOffline() = runTest {
        val server = InMemoryServer()
        DemoData.seed(server)
        val backend = InMemoryBackend(server, DemoData.DEMO_USER_ID)
        val demoTrip = backend.fetchTrips().first()
        val result = backend.parsePayments(demoTrip.id, "Maya paid Sam 40, I paid Jordan 25 cash")
        assertEquals(2, result.items.size)
        assertEquals(demoTrip.participantForUser(DemoData.DEMO_USER_ID)!!.id.sortKey, result.items[1].fromParticipantId)
    }
}

class BatchPaymentsModelTest {
    private val trip = makeTrip(CurrencyCode.EUR, listOf("You", "Sam", "Maya"))
    private val you = trip.participants[0].id
    private val sam = trip.participants[1].id
    private val maya = trip.participants[2].id

    private fun item(from: UUID?, to: UUID?, amount: Long?, confidence: String = "high", currency: String = "EUR", method: String = "cash", source: String = "x") =
        PaymentParseResult.Item(from?.toString(), to?.toString(), amount, currency, method, null, source, confidence)

    private fun model(result: PaymentParseResult, record: suspend (SettlementPayload) -> Unit = {}) =
        BatchPaymentsModel(trip, parse = { result }, record = record)

    @Test fun readValidatesUntrustedItems() = runTest {
        val stranger = UUID.randomUUID()
        val m = model(PaymentParseResult(listOf(
            item(maya, sam, 4_000),
            item(stranger, sam, 1_000),
            item(you, maya, 500, currency = "USD", method = "carrier_pigeon"),
            item(sam, maya, 900, confidence = "low"),
        ), unparsed = listOf("thanks!")))
        m.setText("lots of payments")
        m.read()
        val s = m.state.value
        assertEquals(Phase.REVIEW, s.phase)
        assertEquals(4, s.rows.size)
        assertFalse(s.rows[0].needsCheck)
        assertNull(s.rows[0].problem)
        assertNull("unknown participant is blanked", s.rows[1].from)
        assertTrue(s.rows[1].needsCheck)
        assertEquals("Choose who paid", s.rows[1].problem)
        assertNull("foreign currency amount isn't trusted", s.rows[2].amountMinor)
        assertTrue(s.rows[2].problem!!.startsWith("Written as "))
        assertEquals(PaymentMethod.OTHER, s.rows[2].method)
        assertTrue(s.rows[3].needsCheck)
        assertNull("low confidence alone doesn't block recording", s.rows[3].problem)
        assertEquals(listOf("thanks!"), s.unparsed)
        assertFalse(s.canRecord)
    }

    @Test fun nothingFoundShowsEmptyReview() = runTest {
        val m = model(PaymentParseResult(emptyList(), listOf("hello")))
        m.setText("hello")
        m.read()
        assertEquals(Phase.REVIEW, m.state.value.phase)
        assertTrue(m.state.value.rows.isEmpty())
        assertFalse(m.state.value.canRecord)
        m.editText()
        assertEquals(Phase.INPUT, m.state.value.phase)
        assertEquals("hello", m.state.value.text)
    }

    @Test fun parseErrorIsShownAndTextIsChecked() = runTest {
        val m = BatchPaymentsModel(trip, parse = { throw AppError.RateLimited("busy") }, record = {})
        m.setText("x".repeat(PaymentParseResult.MAX_TEXT_LENGTH + 1))
        assertTrue(m.state.value.isTooLong)
        assertFalse(m.state.value.canRead)
        m.setText("Maya paid Sam 40")
        m.read()
        assertEquals(Phase.INPUT, m.state.value.phase)
        assertEquals(AppError.RateLimited("busy"), m.state.value.error)
    }

    @Test fun editAddAndDeleteRows() = runTest {
        val m = model(PaymentParseResult(listOf(item(maya, null, 4_000, confidence = "low"), item(sam, maya, 1_000))))
        m.setText("text"); m.read()
        val (first, second) = m.state.value.rows
        assertFalse(m.state.value.canRecord)
        m.setTo(first.id, sam)
        m.setAmount(first.id, 4_250)
        m.setMethod(first.id, PaymentMethod.VENMO)
        m.setNote(first.id, "dinner")
        val edited = m.state.value.rows[0]
        assertEquals(listOf<Any?>(sam, 4_250L, PaymentMethod.VENMO, "dinner"), listOf(edited.to, edited.amountMinor, edited.method, edited.note))
        assertFalse("editing a row marks it checked", edited.needsCheck)
        assertEquals("edits keep the settlement id", first.id, edited.id)
        assertEquals("edits keep the idempotency key", first.idempotencyKey, edited.idempotencyKey)
        assertEquals(first.settledAt, edited.settledAt)
        m.setFrom(first.id, sam)
        assertEquals("Pick two different people", m.state.value.rows[0].problem)
        m.setFrom(first.id, maya)
        assertTrue(m.state.value.canRecord)
        m.addRow()
        assertEquals(3, m.state.value.rows.size)
        assertFalse("a blank added row must be filled in", m.state.value.canRecord)
        m.delete(m.state.value.rows[2].id)
        m.delete(second.id)
        assertEquals(1, m.state.value.rows.size)
        assertTrue(m.state.value.canRecord)
        val payload = m.state.value.rows[0].payload(CurrencyCode.EUR)
        assertEquals(listOf<Any?>(maya, sam, 4_250L, PaymentMethod.VENMO, "dinner"), listOf(payload.fromParticipantId, payload.toParticipantId, payload.amountMinor, payload.method, payload.note))
    }

    @Test fun partialFailureRetriesOnlyFailedRowsWithSameKeys() = runTest {
        val sent = mutableListOf<SettlementPayload>()
        var failSam = true
        val m = model(PaymentParseResult(listOf(item(maya, you, 4_000), item(sam, you, 1_000), item(maya, sam, 700)))) { payload ->
            sent += payload
            if (failSam && payload.fromParticipantId == sam) throw AppError.Offline
        }
        m.setText("text"); m.read()
        assertEquals(2, m.recordAll())
        var s = m.state.value
        assertEquals(Phase.REVIEW, s.phase)
        assertEquals(listOf(RowStatus.RECORDED, RowStatus.FAILED, RowStatus.RECORDED), s.rows.map { it.status })
        assertEquals(AppError.Offline, s.rows[1].error)
        assertEquals("batch_partial", (s.error as AppError.Validation).code)
        assertEquals(1, s.remaining.size)
        assertTrue(s.canRecord)
        // Recorded rows are locked.
        m.setAmount(s.rows[0].id, 1)
        assertEquals(4_000L, m.state.value.rows[0].amountMinor)
        m.delete(s.rows[0].id)
        assertEquals(3, m.state.value.rows.size)

        failSam = false
        assertEquals(1, m.recordAll())
        s = m.state.value
        assertEquals(Phase.DONE, s.phase)
        assertNull(s.error)
        assertEquals(4, sent.size)
        assertEquals("retry resends the identical settlement", sent[1], sent[3])
        assertEquals(3, sent.map { it.idempotencyKey }.toSet().size)
        assertEquals(3, sent.map { it.id }.toSet().size)
        assertEquals("nothing left to record", 0, m.recordAll())
        assertEquals(4, sent.size)
    }

    @Test fun rereadKeepsRecordedRows() = runTest {
        var result = PaymentParseResult(listOf(item(maya, you, 4_000), item(sam, you, 0)))
        val m = BatchPaymentsModel(trip, parse = { result }, record = { if (it.fromParticipantId == sam) throw AppError.Validation("invalid_amount", null) })
        m.setText("text"); m.read()
        m.setAmount(m.state.value.rows[1].id, null)
        assertFalse(m.state.value.canRecord)
        m.delete(m.state.value.rows[1].id)
        assertEquals(1, m.recordAll())
        assertEquals(Phase.DONE, m.state.value.phase)
        m.editText()
        result = PaymentParseResult(listOf(item(sam, maya, 300)))
        m.setText("sam paid maya 3"); m.read()
        assertEquals(listOf(RowStatus.RECORDED, RowStatus.PENDING), m.state.value.rows.map { it.status })
    }
}

class SettleUpTextTest {
    private val trip = makeTrip(CurrencyCode.EUR, listOf("Maya", "Sam", "Jordan")).copy(name = "Lisbon Escape", emoji = "🌊")
    private val maya = trip.participants[0].id
    private val sam = trip.participants[1].id
    private val jordan = trip.participants[2].id
    private val link = "https://example.test/trip/x/balances"

    @Test fun summary() {
        val text = SettleUpText.summary(trip, listOf(SuggestedTransfer(maya, sam, 4_210), SuggestedTransfer(jordan, sam, 1_000)), link, Locale.US)
        assertEquals("💸 Settle up for Lisbon Escape 🌊\nMaya → Sam €42.10\nJordan → Sam €10.00\n\nOpen in AsraySplit: $link", text)
    }

    @Test fun mineOnlyIncludesMyLinesOweFirst() {
        val text = SettleUpText.mine(trip, jordan, listOf(SuggestedTransfer(maya, sam, 4_210), SuggestedTransfer(maya, jordan, 300), SuggestedTransfer(jordan, sam, 1_000)), link, Locale.US)
        assertEquals("💸 Settling up for Lisbon Escape 🌊\nJordan → Sam €10.00\nMaya → Jordan €3.00\n\nOpen in AsraySplit: $link", text)
        assertNull(SettleUpText.mine(trip, jordan, listOf(SuggestedTransfer(maya, sam, 4_210)), link, Locale.US))
    }

    @Test fun settledAndLink() {
        assertEquals("Lisbon Escape 🌊: everyone is settled up 🎉\nOpen in AsraySplit: $link", SettleUpText.summary(trip, emptyList(), link, Locale.US))
        assertEquals("https://h.test/trip/${trip.id.sortKey}/balances", SettleUpText.tripLink(trip.id, "h.test"))
    }
}
