package com.asray.asraysplit.features.money

import com.asray.asraysplit.core.domain.CurrencyConversion
import com.asray.asraysplit.core.domain.ItemizedSplit
import com.asray.asraysplit.core.domain.SplitError
import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.domain.SplitRule
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.ExpenseItem
import com.asray.asraysplit.core.model.ExpensePayload
import com.asray.asraysplit.core.model.Participant
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.Dec
import com.asray.asraysplit.core.support.Id
import com.asray.asraysplit.core.support.Timestamp
import com.asray.asraysplit.data.ExchangeRateService
import kotlinx.serialization.Serializable
import java.math.BigDecimal
import java.math.RoundingMode
import java.text.Normalizer
import java.time.Instant
import java.time.ZoneId
import java.util.UUID

/** Remembered per-trip split preferences ("default trip split"). */
@Serializable
data class DefaultSplit(
    val method: SplitMethod,
    val included: List<Id>,
    val shares: Map<String, Dec> = emptyMap(),
    val payer: Id? = null,
    val currency: CurrencyCode? = null,
) {
    companion object { fun key(tripId: UUID) = "default-split-${tripId.toString().lowercase()}" }
}

/** Items from a scanned receipt used to start an itemized expense. */
data class ExpensePrefill(
    val title: String = "",
    val merchant: String = "",
    val category: ExpenseCategory? = null,
    val amountMinor: Long? = null,
    val currency: CurrencyCode? = null,
    val spentAt: Instant? = null,
    val items: List<ExpenseItem> = emptyList(),
    val taxMinor: Long? = null,
    val serviceFeeMinor: Long? = null,
    val tipMinor: Long? = null,
    val discountMinor: Long? = null,
    val receiptIds: List<UUID> = emptyList(),
)

/**
 * State and validation for adding, editing or duplicating an expense. Pure logic, no UI (port of iOS
 * `ExpenseEditorModel`). Compose reads it through a `mutableStateOf` snapshot held by the screen.
 */
class ExpenseEditorModel(
    val trip: Trip,
    val editing: Expense? = null,
    duplicating: Expense? = null,
    defaults: DefaultSplit? = null,
    me: ParticipantID?,
    now: Instant = Instant.now(),
) {
    sealed interface RateStatus {
        data object NotNeeded : RateStatus
        data object Loading : RateStatus
        data class Loaded(val provider: String, val asOf: Instant) : RateStatus
        data object Manual : RateStatus
        data class Failed(val message: String) : RateStatus
    }

    data class Itemized(val items: List<ExpenseItem>, val tax: Long?, val fee: Long?, val tip: Long?, val discount: Long?)

    var title = ""
    var merchant = ""
    var notes = ""
    var category = ExpenseCategory.FOOD
    var paymentMethod = PaymentMethod.CARD
    var spentAt: Instant = now
    var amountMinor: Long? = null
    var currency: CurrencyCode = trip.baseCurrency; private set
    var exchangeRate: BigDecimal? = null
    var rateStatus: RateStatus = RateStatus.NotNeeded
    var payerId: ParticipantID? = null
    var splitMethod = SplitMethod.EQUAL; private set
    val included = linkedSetOf<ParticipantID>()
    val exactValues = mutableMapOf<ParticipantID, Long?>()
    val percentValues = mutableMapOf<ParticipantID, BigDecimal?>()
    val shareValues = mutableMapOf<ParticipantID, BigDecimal?>()
    val adjustmentValues = mutableMapOf<ParticipantID, Long?>()
    val tags = mutableListOf<String>()
    val receiptIds = mutableListOf<UUID>()
    var itemized: Itemized? = null; private set
    private val expenseId: UUID = editing?.id ?: UUID.randomUUID()
    private val idempotencyKey: UUID = editing?.idempotencyKey ?: UUID.randomUUID()

    init {
        val participants = trip.activeParticipants.map { it.id }
        val source = editing ?: duplicating
        if (source != null) {
            title = source.title; merchant = source.merchant ?: ""; notes = source.notes ?: ""
            category = source.category; paymentMethod = source.paymentMethod
            spentAt = if (editing == null) now else source.spentAt
            amountMinor = source.originalMinor; currency = source.originalCurrency
            exchangeRate = if (source.isForeignCurrency) source.exchangeRate else null
            rateStatus = if (source.isForeignCurrency) RateStatus.Loaded(source.rateProvider ?: "saved", source.rateDate ?: source.spentAt) else RateStatus.NotNeeded
            payerId = source.payments.firstOrNull()?.participantId
            splitMethod = source.splitMethod
            included += source.allocations.filter { it.amountMinor != 0L || source.splitMethod != SplitMethod.EQUAL }.map { it.participantId }
            tags += source.tags
            if (editing != null) receiptIds += source.receiptIds
            source.allocations.forEach { share ->
                exactValues[share.participantId] = share.amountMinor
                when (source.splitMethod) {
                    SplitMethod.PERCENTAGE -> percentValues[share.participantId] = share.inputValue
                    SplitMethod.SHARES -> shareValues[share.participantId] = share.inputValue
                    SplitMethod.ADJUSTMENT -> adjustmentValues[share.participantId] = share.inputValue?.toLong()
                    else -> Unit
                }
            }
            if (source.splitMethod == SplitMethod.ITEMIZED) itemized = Itemized(source.items, source.taxMinor, source.serviceFeeMinor, source.tipMinor, source.discountMinor)
        } else {
            payerId = defaults?.payer?.takeIf { it in participants } ?: me ?: participants.firstOrNull()
            splitMethod = if (defaults?.method == SplitMethod.ITEMIZED) SplitMethod.EQUAL else defaults?.method ?: SplitMethod.EQUAL
            val remembered = defaults?.included.orEmpty().filter { it in participants }
            included += remembered.ifEmpty { participants }
            defaults?.shares?.forEach { (k, v) -> runCatching { shareValues[UUID.fromString(k)] = v } }
            defaults?.currency?.let { currency = it }
            if (currency != trip.baseCurrency) rateStatus = RateStatus.Manual
        }
    }

    /** Fills in a new expense from a scanned receipt or a place. */
    fun apply(prefill: ExpensePrefill) {
        if (prefill.title.isNotBlank()) title = prefill.title
        merchant = prefill.merchant
        prefill.category?.let { category = it }
        prefill.amountMinor?.let { amountMinor = it }
        prefill.currency?.let { setCurrency(it) }
        prefill.spentAt?.let { spentAt = it }
        receiptIds += prefill.receiptIds
        if (prefill.items.isNotEmpty()) {
            itemized = Itemized(prefill.items, prefill.taxMinor, prefill.serviceFeeMinor, prefill.tipMinor, prefill.discountMinor)
            splitMethod = SplitMethod.ITEMIZED
            included.clear(); included += prefill.items.flatMap { i -> i.assignees.map { it.participantId } }.distinct()
        }
    }

    val isEditing get() = editing != null
    val participants: List<Participant> get() = trip.activeParticipants + trip.participants.filter { it.archivedAt != null && it.id in included }
    val orderedIncluded: List<ParticipantID> get() = participants.map { it.id }.filter { it in included }
    val needsRate get() = currency != trip.baseCurrency

    val rule: SplitRule?
        get() {
            val ids = orderedIncluded
            if (ids.isEmpty() && splitMethod != SplitMethod.ITEMIZED) return null
            return when (splitMethod) {
                SplitMethod.EQUAL -> SplitRule.Equal(ids)
                SplitMethod.EXACT -> SplitRule.Exact(ids.associateWith { exactValues[it] ?: 0L })
                SplitMethod.PERCENTAGE -> SplitRule.Percentage(ids.associateWith { percentValues[it] ?: BigDecimal.ZERO })
                SplitMethod.SHARES -> SplitRule.Shares(ids.associateWith { shareValues[it] ?: BigDecimal.ONE })
                SplitMethod.ADJUSTMENT -> SplitRule.Adjustment(ids.associateWith { adjustmentValues[it] ?: 0L })
                SplitMethod.ITEMIZED -> itemized?.let { src ->
                    SplitRule.Itemized(ItemizedSplit(
                        src.items.map { item -> ItemizedSplit.Item(item.id, item.amountMinor, item.assignees.groupBy { it.participantId }.mapValues { e -> e.value.fold(BigDecimal.ZERO) { a, b -> a + b.weight } }) },
                        src.tax ?: 0, src.fee ?: 0, src.tip ?: 0, src.discount ?: 0))
                }
            }
        }

    val allocation: Result<Map<ParticipantID, Long>>
        get() {
            val amount = amountMinor
            if (amount == null || amount == 0L) return Result.failure(SplitError.ZeroAmount)
            val r = rule ?: return Result.failure(SplitError.NoParticipants)
            return try { Result.success(r.allocate(amount)) } catch (e: SplitError) { Result.failure(e) } catch (e: Exception) { Result.failure(SplitError.Overflow) }
        }

    val remainingExactMinor: Long?
        get() = if (splitMethod != SplitMethod.EXACT) null else amountMinor?.let { a -> a - orderedIncluded.sumOf { exactValues[it] ?: 0L } }

    val remainingPercent: BigDecimal?
        get() = if (splitMethod != SplitMethod.PERCENTAGE) null else BigDecimal(100) - orderedIncluded.fold(BigDecimal.ZERO) { acc, id -> acc + (percentValues[id] ?: BigDecimal.ZERO) }

    val baseAmount: Money?
        get() {
            val amount = amountMinor ?: return null
            if (!needsRate) return Money(amount, trip.baseCurrency)
            val rate = exchangeRate?.takeIf { it.signum() > 0 } ?: return null
            return runCatching { Money(CurrencyConversion.convert(amount, currency, trip.baseCurrency, rate), trip.baseCurrency) }.getOrNull()
        }

    val validationMessage: String?
        get() {
            if (title.isBlank()) return "Add a description."
            if (amountMinor == null || amountMinor == 0L) return "Enter an amount."
            if (payerId == null) return "Choose who paid."
            if (needsRate && (exchangeRate?.signum() ?: 0) <= 0) return "Add an exchange rate to ${trip.baseCurrency.rawValue}."
            allocation.exceptionOrNull()?.let { return (it as? SplitError)?.userMessage ?: it.message }
            return null
        }

    val canSave get() = validationMessage == null

    fun setCurrency(value: CurrencyCode) {
        if (value == currency) return
        currency = value
        exchangeRate = null
        rateStatus = if (value == trip.baseCurrency) RateStatus.NotNeeded else RateStatus.Manual
    }

    fun toggle(id: ParticipantID) { if (!included.remove(id)) included += id }

    fun setSplitMethod(method: SplitMethod) {
        if (method == splitMethod) return
        // Seed the new mode from the current allocation so switching doesn't lose work.
        val shares = allocation.getOrNull()
        val amount = amountMinor
        if (shares != null && amount != null && amount != 0L) {
            when (method) {
                SplitMethod.EXACT -> { exactValues.clear(); exactValues.putAll(shares) }
                SplitMethod.PERCENTAGE -> {
                    percentValues.clear()
                    shares.forEach { (id, v) -> percentValues[id] = BigDecimal(v).multiply(BigDecimal(100)).divide(BigDecimal(amount), 2, RoundingMode.HALF_UP) }
                    orderedIncluded.firstOrNull()?.let { first ->
                        val sum = orderedIncluded.fold(BigDecimal.ZERO) { a, id -> a + (percentValues[id] ?: BigDecimal.ZERO) }
                        percentValues[first] = (percentValues[first] ?: BigDecimal.ZERO) + (BigDecimal(100) - sum)
                    }
                }
                SplitMethod.ADJUSTMENT -> adjustmentValues.clear()
                else -> Unit
            }
        }
        if (method != SplitMethod.ITEMIZED) itemized = null
        splitMethod = method
    }

    fun addTag(raw: String) {
        val tag = normalizedTag(raw) ?: return
        if (tag !in tags && tags.size < 20) tags += tag
    }

    suspend fun loadRate(service: ExchangeRateService) {
        if (!needsRate) { rateStatus = RateStatus.NotNeeded; return }
        rateStatus = RateStatus.Loading
        rateStatus = try {
            val quote = service.rate(currency, trip.baseCurrency, spentAt.atZone(ZoneId.systemDefault()).toLocalDate())
            exchangeRate = quote.rate
            RateStatus.Loaded(quote.provider, quote.asOf)
        } catch (t: Throwable) {
            RateStatus.Failed(if (t is AppError.Offline) "Offline — enter the rate manually." else "Couldn’t fetch a rate — enter it manually.")
        }
    }

    fun makePayload(): ExpensePayload {
        validationMessage?.let { throw AppError.Validation("editor", it) }
        val amount = amountMinor!!
        val payer = payerId!!
        val shares = allocation.getOrThrow()
        val tags = tags.toMutableList().apply { if (paymentMethod == PaymentMethod.CASH && "cash" !in this) add("cash") }
        val provider = when (val s = rateStatus) { is RateStatus.Loaded -> s.provider; RateStatus.Manual, is RateStatus.Failed -> "manual"; else -> null }
        val rateDate = (rateStatus as? RateStatus.Loaded)?.asOf ?: if (needsRate) spentAt else null
        val itemizedNow = splitMethod == SplitMethod.ITEMIZED
        return ExpensePayload(
            id = expenseId, idempotencyKey = idempotencyKey, title = title.trim(),
            merchant = merchant.ifBlank { null }, notes = notes.ifBlank { null }, category = category, paymentMethod = paymentMethod,
            spentAt = spentAt, splitMethod = splitMethod, amountMinor = amount, currency = currency,
            exchangeRate = if (needsRate) exchangeRate else null, rateProvider = if (needsRate) provider else null, rateDate = if (needsRate) rateDate else null,
            payments = listOf(ExpensePayload.Share(payer, amount)),
            allocations = (if (itemizedNow) shares.keys.toList().let { keys -> participants.map { it.id }.filter { it in keys } } else orderedIncluded).map { id ->
                ExpensePayload.Share(id, shares[id] ?: 0L, when (splitMethod) {
                    SplitMethod.PERCENTAGE -> percentValues[id] ?: BigDecimal.ZERO
                    SplitMethod.SHARES -> shareValues[id] ?: BigDecimal.ONE
                    SplitMethod.ADJUSTMENT -> BigDecimal(adjustmentValues[id] ?: 0L)
                    else -> null
                })
            },
            items = if (itemizedNow) itemized?.items.orEmpty() else emptyList(),
            taxMinor = if (itemizedNow) itemized?.tax else null, serviceFeeMinor = if (itemizedNow) itemized?.fee else null,
            tipMinor = if (itemizedNow) itemized?.tip else null, discountMinor = if (itemizedNow) itemized?.discount else null,
            tags = tags, receiptIds = receiptIds.toList(),
        )
    }

    val defaultSplit: DefaultSplit
        get() = DefaultSplit(splitMethod, orderedIncluded,
            if (splitMethod == SplitMethod.SHARES) shareValues.filterValues { it != null }.map { (k, v) -> k.toString() to v!! }.toMap() else emptyMap(),
            payerId, currency.takeIf { it != trip.baseCurrency })

    companion object {
        /** Server tag rule `^[a-z0-9][a-z0-9_-]{0,31}$`: accents folded, spaces → "-", everything else dropped. */
        fun normalizedTag(raw: String): String? {
            val folded = Normalizer.normalize(raw, Normalizer.Form.NFD).replace(Regex("\\p{M}+"), "").lowercase().trim()
                .split(Regex("\\s+")).filter { it.isNotEmpty() }.joinToString("-")
            var tag = folded.filter { it in "abcdefghijklmnopqrstuvwxyz0123456789-_" }
            tag = tag.trimStart('-', '_').take(32)
            return tag.ifEmpty { null }
        }
    }
}
