package com.asray.asraysplit.features.money

import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.PaymentParseResult
import com.asray.asraysplit.core.model.SettlementPayload
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import java.time.Instant
import java.util.UUID

/**
 * "Record several payments" (iOS `BatchPaymentsModel`): free text → `parse-payments` → an editable review list → one
 * settlement per approved row through the normal record path. AI output only pre-fills rows; nothing is recorded
 * until the user taps Record. Each row keeps its settlement id, idempotency key and timestamp from the moment it
 * was read, so retrying after a partial failure sends the identical payload and never records a payment twice.
 */
class BatchPaymentsModel(
    val trip: Trip,
    private val parse: suspend (String) -> PaymentParseResult,
    private val record: suspend (SettlementPayload) -> Unit,
    private val now: () -> Instant = { Instant.now() },
) {
    enum class Phase { INPUT, READING, REVIEW, RECORDING, DONE }
    enum class RowStatus { PENDING, RECORDING, RECORDED, FAILED }

    data class Row(
        /** Also the settlement id. */
        val id: UUID = UUID.randomUUID(),
        val idempotencyKey: UUID = UUID.randomUUID(),
        val from: ParticipantID?,
        val to: ParticipantID?,
        val amountMinor: Long?,
        val method: PaymentMethod = PaymentMethod.CASH,
        val note: String = "",
        val sourceText: String = "",
        /** The reader wasn't sure (fuzzy name, unclear amount): highlighted until the user edits the row. */
        val needsCheck: Boolean = false,
        /** Set when the text gave another currency than the trip's: the amount must be re-entered. */
        val writtenAmount: String? = null,
        val settledAt: Instant,
        val status: RowStatus = RowStatus.PENDING,
        val error: AppError? = null,
    ) {
        val isRecorded get() = status == RowStatus.RECORDED
        val isLocked get() = status == RowStatus.RECORDED || status == RowStatus.RECORDING

        /** What's missing before this row can be recorded, or null. Same wording as iOS. */
        val problem: String?
            get() = when {
                from == null -> "Choose who paid"
                to == null -> "Choose who got the money"
                from == to -> "Pick two different people"
                writtenAmount != null && amountMinor == null -> "Written as $writtenAmount. Enter it in the trip’s currency."
                (amountMinor ?: 0) <= 0 -> "Enter an amount"
                else -> null
            }

        fun payload(currency: CurrencyCode) = SettlementPayload(
            id = id, idempotencyKey = idempotencyKey, fromParticipantId = from!!, toParticipantId = to!!,
            amountMinor = amountMinor!!, currency = currency, method = method,
            note = note.trim().take(MAX_NOTE).ifEmpty { null }, settledAt = settledAt,
        )
    }

    data class State(
        val text: String = "",
        val phase: Phase = Phase.INPUT,
        val rows: List<Row> = emptyList(),
        val unparsed: List<String> = emptyList(),
        val error: AppError? = null,
    ) {
        /** Rows still to record (a retry skips the ones already recorded). */
        val remaining get() = rows.filter { !it.isRecorded }
        val recordedCount get() = rows.count { it.isRecorded }
        val failedCount get() = rows.count { it.status == RowStatus.FAILED }
        val trimmedText get() = text.trim()
        val isTooLong get() = trimmedText.length > PaymentParseResult.MAX_TEXT_LENGTH
        val canRead get() = trimmedText.length >= 3 && !isTooLong && phase == Phase.INPUT
        val canRecord get() = phase == Phase.REVIEW && remaining.isNotEmpty() && remaining.all { it.problem == null }
        val isRecording get() = phase == Phase.RECORDING
    }

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val participantIds = trip.participants.map { it.id }.toSet()

    fun setText(text: String) = _state.update { it.copy(text = text, error = null) }

    suspend fun read() {
        val current = _state.value
        if (!current.canRead) return
        _state.update { it.copy(phase = Phase.READING, error = null) }
        try {
            val result = parse(current.trimmedText)
            val read = result.items.map(::row)
            _state.update {
                // Keep rows already recorded from an earlier pass so they aren't offered again.
                it.copy(phase = Phase.REVIEW, rows = it.rows.filter { r -> r.isRecorded } + read, unparsed = result.unparsed)
            }
        } catch (t: Throwable) {
            _state.update { it.copy(phase = Phase.INPUT, error = t.asAppError) }
            if (t is CancellationException) throw t
        }
    }

    /** Validates one untrusted item against the trip: unknown people become blanks, a foreign-currency amount must be re-entered. */
    internal fun row(item: PaymentParseResult.Item): Row {
        fun participant(raw: String?) = raw?.let { runCatching { UUID.fromString(it.trim()) }.getOrNull() }?.takeIf { it in participantIds }
        val itemCurrency = item.currency?.trim()?.uppercase()?.let { CurrencyCode.of(it) }
        val sameCurrency = item.currency == null || itemCurrency == trip.baseCurrency
        val from = participant(item.fromParticipantId)
        val to = participant(item.toParticipantId)
        val unknownPerson = (item.fromParticipantId != null && from == null) || (item.toParticipantId != null && to == null)
        return Row(
            from = from, to = to,
            amountMinor = item.amountMinor?.takeIf { it > 0 && sameCurrency },
            method = paymentMethodOf(item.method) ?: PaymentMethod.OTHER,
            note = item.note?.trim()?.take(MAX_NOTE) ?: "",
            sourceText = item.sourceText.trim().take(MAX_SOURCE),
            needsCheck = item.confidence != PaymentParseResult.CONFIDENCE_HIGH || !sameCurrency || unknownPerson,
            writtenAmount = if (sameCurrency) null else item.amountMinor?.let { amount ->
                itemCurrency?.let { Money(amount, it).formatted() } ?: "$amount ${item.currency}"
            },
            settledAt = now(),
        )
    }

    /** Back to the text to fix lines that couldn't be read. Rows not yet recorded are replaced on the next read. */
    fun editText() = _state.update { if (it.isRecording) it else it.copy(phase = Phase.INPUT, error = null) }

    fun addRow() = _state.update {
        if (it.isRecording) it else it.copy(phase = Phase.REVIEW, rows = it.rows + Row(from = null, to = null, amountMinor = null, needsCheck = true, settledAt = now()))
    }

    /** Editing a row means the user looked at it. Ids, key and timestamp never change, so a retry can't record it twice. */
    fun update(id: UUID, change: (Row) -> Row) = _state.update { state ->
        if (state.isRecording) return@update state
        state.copy(rows = state.rows.map { row ->
            if (row.id != id || row.isLocked) row
            else change(row).copy(id = row.id, idempotencyKey = row.idempotencyKey, settledAt = row.settledAt, needsCheck = false,
                status = if (row.status == RowStatus.FAILED) RowStatus.PENDING else row.status, error = null)
        })
    }

    fun setFrom(id: UUID, value: ParticipantID?) = update(id) { it.copy(from = value) }
    fun setTo(id: UUID, value: ParticipantID?) = update(id) { it.copy(to = value) }
    fun setAmount(id: UUID, value: Long?) = update(id) { it.copy(amountMinor = value) }
    fun setMethod(id: UUID, value: PaymentMethod) = update(id) { it.copy(method = value) }
    fun setNote(id: UUID, value: String) = update(id) { it.copy(note = value.take(MAX_NOTE)) }

    fun delete(id: UUID) = _state.update { state ->
        if (state.isRecording) state else state.copy(rows = state.rows.filterNot { it.id == id && !it.isLocked })
    }

    /**
     * Records every remaining row in order. A failure doesn't stop the rest; failed rows stay editable and calling
     * this again retries only them, with the same ids and keys. Returns how many were recorded in this run.
     */
    suspend fun recordAll(): Int {
        if (!_state.value.canRecord) return 0
        _state.update { it.copy(phase = Phase.RECORDING, error = null) }
        var recorded = 0
        try {
            for (row in _state.value.remaining) {
                setStatus(row.id, RowStatus.RECORDING, null)
                try {
                    record(row.payload(trip.baseCurrency))
                    setStatus(row.id, RowStatus.RECORDED, null)
                    recorded++
                } catch (t: Throwable) {
                    setStatus(row.id, RowStatus.FAILED, t.asAppError)
                    if (t is CancellationException) throw t
                }
            }
        } finally {
            _state.update { s ->
                val failed = s.failedCount
                s.copy(
                    phase = if (s.remaining.isEmpty()) Phase.DONE else Phase.REVIEW,
                    error = if (failed > 0) AppError.Validation("batch_partial",
                        "$failed of ${s.rows.size} payments weren’t recorded. Check them and tap Record again; nothing is recorded twice.") else null,
                )
            }
        }
        return recorded
    }

    private fun setStatus(id: UUID, status: RowStatus, error: AppError?) =
        _state.update { s -> s.copy(rows = s.rows.map { if (it.id == id) it.copy(status = status, error = error) else it }) }

    companion object {
        private const val MAX_NOTE = 500
        private const val MAX_SOURCE = 300
    }
}
