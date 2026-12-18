package com.asray.asraysplit.core.model

import com.asray.asraysplit.core.domain.CurrencyConversion
import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.money.checkedSum
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.Dec
import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.Timestamp
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.math.BigDecimal
import java.time.Instant
import java.util.UUID

/**
 * Write payload for `create_expense` / `update_expense`. Encoded once and stored verbatim in the outbox so retries
 * send byte-identical requests (the server fingerprints payloads per idempotency key).
 */
@Serializable
data class ExpensePayload(
    val id: Id = UUID.randomUUID(),
    @SerialName("idempotency_key") val idempotencyKey: Id = UUID.randomUUID(),
    @SerialName("description") val title: String,
    val merchant: String? = null,
    val notes: String? = null,
    val category: ExpenseCategory,
    @SerialName("payment_method") val paymentMethod: PaymentMethod,
    @SerialName("spent_at") val spentAt: Timestamp,
    @SerialName("split_method") val splitMethod: SplitMethod,
    @SerialName("amount_minor") val amountMinor: Long,
    val currency: CurrencyCode,
    @SerialName("exchange_rate") val exchangeRate: Dec? = null,
    @SerialName("rate_provider") val rateProvider: String? = null,
    @SerialName("rate_date") val rateDate: Timestamp? = null,
    val payments: List<Share>,
    val allocations: List<Share>,
    val items: List<ExpenseItem> = emptyList(),
    @SerialName("tax_minor") val taxMinor: Long? = null,
    @SerialName("service_fee_minor") val serviceFeeMinor: Long? = null,
    @SerialName("tip_minor") val tipMinor: Long? = null,
    @SerialName("discount_minor") val discountMinor: Long? = null,
    val tags: List<String> = emptyList(),
    @SerialName("receipt_ids") val receiptIds: List<Id> = emptyList(),
) {
    @Serializable
    data class Share(
        @SerialName("participant_id") val participantId: Id,
        @SerialName("amount_minor") val amountMinor: Long,
        @SerialName("input_value") val inputValue: Dec? = null,
    )

    val money get() = Money(amountMinor, currency)

    /** Mirrors server validation so most errors surface before saving (the server re-validates). */
    fun validate(baseCurrency: CurrencyCode, participants: Set<ParticipantID>) {
        fun fail(code: String): Nothing = throw AppError.Validation(code, null)
        if (title.isBlank()) fail("description_required")
        if (amountMinor == 0L) fail("invalid_amount")
        if (payments.isEmpty()) fail("payments_mismatch")
        if (allocations.isEmpty()) fail("allocations_mismatch")
        if (payments.map { it.amountMinor }.checkedSum() != amountMinor) fail("payments_mismatch")
        if (allocations.map { it.amountMinor }.checkedSum() != amountMinor) fail("allocations_mismatch")
        val referenced = (payments.map { it.participantId } + allocations.map { it.participantId } + items.flatMap { i -> i.assignees.map { it.participantId } }).toSet()
        if (!participants.containsAll(referenced)) fail("unknown_participant")
        if ((payments + allocations).any { it.amountMinor != 0L && (it.amountMinor < 0) != (amountMinor < 0) }) fail("mixed_signs")
        if (currency != baseCurrency && (exchangeRate ?: BigDecimal.ZERO).signum() <= 0) fail("exchange_rate_required")
        if (items.isNotEmpty()) {
            val extras = (taxMinor ?: 0) + (serviceFeeMinor ?: 0) + (tipMinor ?: 0) - (discountMinor ?: 0)
            val itemsTotal = items.map { it.amountMinor }.checkedSum()
            if (itemsTotal + extras != amountMinor) fail("receipt_unreconciled")
            if (items.any { it.amountMinor != 0L && it.assignees.isEmpty() }) fail("unassigned_items")
        }
    }

    /** The expense as it will look once the server accepts it, for immediate offline display. Base math = `private.write_expense`. */
    fun optimisticExpense(tripId: TripID, baseCurrency: CurrencyCode, revision: Int, createdBy: UserID?, now: Instant = Instant.now()): Expense {
        val rate = if (currency == baseCurrency) BigDecimal.ONE else (exchangeRate ?: BigDecimal.ONE)
        val baseTotal = CurrencyConversion.convert(amountMinor, currency, baseCurrency, rate)
        fun rebase(shares: List<Share>): List<ExpenseShare> {
            val original = shares.groupBy { it.participantId }.mapValues { e -> e.value.sumOf { it.amountMinor } }
            val converted = CurrencyConversion.convertShares(original, amountMinor, currency, baseCurrency, rate)
            return shares.map { ExpenseShare(it.participantId, it.amountMinor, converted[it.participantId], it.inputValue) }
        }
        return Expense(
            id = id, tripId = tripId, title = title.trim(), merchant = merchant, notes = notes, category = category,
            paymentMethod = paymentMethod, spentAt = spentAt, splitMethod = splitMethod, originalMinor = amountMinor,
            originalCurrency = currency, baseMinor = baseTotal, baseCurrency = baseCurrency, exchangeRate = rate,
            rateProvider = rateProvider, rateDate = rateDate, taxMinor = taxMinor, serviceFeeMinor = serviceFeeMinor,
            tipMinor = tipMinor, discountMinor = discountMinor, revision = revision, idempotencyKey = idempotencyKey,
            createdBy = createdBy, updatedBy = createdBy, deletedAt = null, createdAt = now, updatedAt = now,
            payments = rebase(payments), allocations = rebase(allocations), items = items,
            tags = tags.map { it.lowercase() }.toSortedSet().toList(), receiptIds = receiptIds,
        )
    }

    companion object {
        /** Builds an edit payload from a canonical expense (updates are guarded by revision, not by key). */
        fun from(expense: Expense) = ExpensePayload(
            id = expense.id, idempotencyKey = expense.idempotencyKey, title = expense.title, merchant = expense.merchant,
            notes = expense.notes, category = expense.category, paymentMethod = expense.paymentMethod, spentAt = expense.spentAt,
            splitMethod = expense.splitMethod, amountMinor = expense.originalMinor, currency = expense.originalCurrency,
            exchangeRate = if (expense.isForeignCurrency) expense.exchangeRate else null, rateProvider = expense.rateProvider,
            rateDate = expense.rateDate,
            payments = expense.payments.map { Share(it.participantId, it.amountMinor) },
            allocations = expense.allocations.map { Share(it.participantId, it.amountMinor, it.inputValue) },
            items = expense.items, taxMinor = expense.taxMinor, serviceFeeMinor = expense.serviceFeeMinor,
            tipMinor = expense.tipMinor, discountMinor = expense.discountMinor, tags = expense.tags, receiptIds = expense.receiptIds,
        )
    }
}

@Serializable
data class SettlementPayload(
    val id: Id = UUID.randomUUID(),
    @SerialName("idempotency_key") val idempotencyKey: Id = UUID.randomUUID(),
    @SerialName("from_participant_id") val fromParticipantId: Id,
    @SerialName("to_participant_id") val toParticipantId: Id,
    @SerialName("amount_minor") val amountMinor: Long,
    val currency: CurrencyCode,
    @SerialName("exchange_rate") val exchangeRate: Dec? = null,
    @SerialName("rate_provider") val rateProvider: String? = null,
    @SerialName("rate_date") val rateDate: Timestamp? = null,
    val method: PaymentMethod,
    val reference: String? = null,
    val note: String? = null,
    @SerialName("settled_at") val settledAt: Timestamp,
    @SerialName("receipt_ids") val receiptIds: List<Id> = emptyList(),
) {
    fun optimisticSettlement(tripId: TripID, baseCurrency: CurrencyCode, createdBy: UserID?): Settlement {
        val rate = if (currency == baseCurrency) BigDecimal.ONE else (exchangeRate ?: BigDecimal.ONE)
        return Settlement(
            id = id, tripId = tripId, fromParticipantId = fromParticipantId, toParticipantId = toParticipantId,
            amountMinor = amountMinor, currency = currency,
            baseAmountMinor = CurrencyConversion.convert(amountMinor, currency, baseCurrency, rate),
            exchangeRate = rate, method = method, reference = reference, note = note, settledAt = settledAt, revision = 1,
            idempotencyKey = idempotencyKey, createdBy = createdBy, deletedAt = null,
        )
    }
}
