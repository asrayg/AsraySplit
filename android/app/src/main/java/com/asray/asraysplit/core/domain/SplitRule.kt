package com.asray.asraysplit.core.domain

import com.asray.asraysplit.core.money.MoneyError
import com.asray.asraysplit.core.money.checkedAdd
import com.asray.asraysplit.core.money.checkedSum
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import java.math.BigDecimal
import java.math.RoundingMode
import java.util.UUID

@Serializable
enum class SplitMethod(val title: String) {
    @SerialName("equal") EQUAL("Equally"),
    @SerialName("exact") EXACT("Exact amounts"),
    @SerialName("percentage") PERCENTAGE("Percentages"),
    @SerialName("shares") SHARES("Shares"),
    @SerialName("adjustment") ADJUSTMENT("Adjustments"),
    @SerialName("itemized") ITEMIZED("Itemized");

    companion object {
        /** Methods offered in the manual expense editor (itemized comes from the receipt flow). */
        val manual = listOf(EQUAL, EXACT, PERCENTAGE, SHARES, ADJUSTMENT)
    }
}

sealed class SplitError(message: String) : Exception(message) {
    data object NoParticipants : SplitError("noParticipants") { private fun readResolve(): Any = NoParticipants }
    data object ZeroAmount : SplitError("zeroAmount") { private fun readResolve(): Any = ZeroAmount }
    data class SumMismatch(val expected: Long, val actual: Long) : SplitError("sumMismatch")
    data class PercentagesMustTotal100(val actual: BigDecimal) : SplitError("percentages")
    data class InvalidValue(val id: UUID) : SplitError("invalidValue")
    data class TooPrecise(val id: UUID) : SplitError("tooPrecise")
    data object AdjustmentsExceedTotal : SplitError("adjustmentsExceedTotal") { private fun readResolve(): Any = AdjustmentsExceedTotal }
    data class UnassignedItems(val ids: List<UUID>) : SplitError("unassignedItems")
    data object MixedSigns : SplitError("mixedSigns") { private fun readResolve(): Any = MixedSigns }
    data object Overflow : SplitError("overflow") { private fun readResolve(): Any = Overflow }

    val userMessage: String
        get() = when (this) {
            NoParticipants -> "Choose at least one person."
            ZeroAmount -> "Enter an amount other than zero."
            is SumMismatch -> "Everyone’s shares must add up to the total."
            is PercentagesMustTotal100 -> "Percentages must add up to 100%."
            is InvalidValue -> "One of the values isn’t valid."
            is TooPrecise -> "Use fewer decimal places."
            AdjustmentsExceedTotal -> "Adjustments are larger than the total."
            is UnassignedItems -> "Assign every item to at least one person."
            MixedSigns -> "Discounts can’t exceed the items they apply to."
            Overflow -> "That amount is too large."
        }
}

/**
 * How an expense total is divided among participants. Values are user inputs; [allocate] turns them into exact
 * minor-unit shares that always sum to the total.
 */
sealed class SplitRule {
    data class Equal(val ids: List<UUID>) : SplitRule()
    data class Exact(val values: Map<UUID, Long>) : SplitRule()
    /** Percent values such as 33.3333. At most four fractional digits. */
    data class Percentage(val values: Map<UUID, BigDecimal>) : SplitRule()
    /** Positive weights such as 1, 2, or 1.5. At most three fractional digits. */
    data class Shares(val values: Map<UUID, BigDecimal>) : SplitRule()
    /** Each participant's adjustment (may be zero or negative) is added after splitting the rest equally. */
    data class Adjustment(val values: Map<UUID, Long>) : SplitRule()
    data class Itemized(val split: ItemizedSplit) : SplitRule()

    val method: SplitMethod
        get() = when (this) {
            is Equal -> SplitMethod.EQUAL
            is Exact -> SplitMethod.EXACT
            is Percentage -> SplitMethod.PERCENTAGE
            is Shares -> SplitMethod.SHARES
            is Adjustment -> SplitMethod.ADJUSTMENT
            is Itemized -> SplitMethod.ITEMIZED
        }

    fun allocate(total: Long): Map<UUID, Long> {
        if (total == 0L) throw SplitError.ZeroAmount
        try {
            return when (this) {
                is Equal -> {
                    if (ids.isEmpty()) throw SplitError.NoParticipants
                    Apportionment.equal(total, ids.distinct())
                }
                is Exact -> {
                    if (values.isEmpty()) throw SplitError.NoParticipants
                    for ((id, value) in values) if (value != 0L && (value < 0) != (total < 0)) throw SplitError.InvalidValue(id)
                    val sum = values.values.checkedSum()
                    if (sum != total) throw SplitError.SumMismatch(total, sum)
                    values
                }
                is Percentage -> {
                    if (values.isEmpty()) throw SplitError.NoParticipants
                    val weights = scaledWeights(values, 4)
                    val sum = values.values.fold(BigDecimal.ZERO) { acc, v -> acc + v }
                    if (sum.compareTo(BigDecimal(100)) != 0) throw SplitError.PercentagesMustTotal100(sum)
                    Apportionment.allocate(total, weights)
                }
                is Shares -> {
                    if (values.isEmpty()) throw SplitError.NoParticipants
                    val weights = scaledWeights(values, 3)
                    if (weights.values.none { it > 0 }) throw SplitError.NoParticipants
                    Apportionment.allocate(total, weights)
                }
                is Adjustment -> {
                    if (values.isEmpty()) throw SplitError.NoParticipants
                    val adjustments = values.values.checkedSum()
                    val remaining = try { Math.subtractExact(total, adjustments) } catch (e: ArithmeticException) { throw SplitError.Overflow }
                    if (!(remaining == 0L || (remaining < 0) == (total < 0))) throw SplitError.AdjustmentsExceedTotal
                    val base = if (remaining == 0L) values.mapValues { 0L } else Apportionment.equal(remaining, values.keys.toList())
                    values.mapValues { (id, adjustment) ->
                        val value = try { checkedAdd(base[id] ?: 0L, adjustment) } catch (e: MoneyError) { throw SplitError.Overflow }
                        if (!(value == 0L || (value < 0) == (total < 0))) throw SplitError.InvalidValue(id)
                        value
                    }
                }
                is Itemized -> {
                    val computed = split.allocate()
                    val sum = computed.values.checkedSum()
                    if (sum != total) throw SplitError.SumMismatch(total, sum)
                    computed
                }
            }
        } catch (error: AllocationError) {
            throw when (error) {
                AllocationError.NoParticipants, AllocationError.ZeroTotalWeight -> SplitError.NoParticipants
                is AllocationError.NonPositiveWeight -> SplitError.InvalidValue(error.id)
            }
        } catch (error: MoneyError) {
            throw SplitError.Overflow
        }
    }

    companion object {
        /** Converts decimal inputs to integer weights scaled by 10^digits, rejecting negative or overly precise values. */
        fun scaledWeights(values: Map<UUID, BigDecimal>, digits: Int): Map<UUID, Long> = values.mapValues { (id, value) ->
            if (value.signum() < 0) throw SplitError.InvalidValue(id)
            val scaled = value.movePointRight(digits)
            val rounded = scaled.setScale(0, RoundingMode.HALF_UP)
            if (rounded.compareTo(scaled) != 0) throw SplitError.TooPrecise(id)
            try { rounded.longValueExact() } catch (e: ArithmeticException) { throw SplitError.Overflow }
        }
    }
}

/**
 * A receipt or manual itemization: each line item is split among its assignees by weight, then tax, service fees,
 * tip, and discounts are distributed in proportion to each person's item subtotal.
 */
data class ItemizedSplit(
    val items: List<Item>,
    val taxMinor: Long = 0,
    val serviceFeeMinor: Long = 0,
    val tipMinor: Long = 0,
    val discountMinor: Long = 0,
) {
    /** Participant -> weight (1 for an even share). Empty means unassigned. */
    data class Item(val id: UUID, val amountMinor: Long, val assignees: Map<UUID, BigDecimal>)

    val participants: Set<UUID> get() = items.flatMap { it.assignees.keys }.toSet()
    val itemsSubtotal: Long get() = runCatching { items.map { it.amountMinor }.checkedSum() }.getOrDefault(0L)
    val extrasMinor: Long get() = taxMinor + serviceFeeMinor + tipMinor - discountMinor
    val totalMinor: Long get() = itemsSubtotal + extrasMinor

    fun allocate(): Map<UUID, Long> {
        val unassigned = items.filter { it.amountMinor != 0L && it.assignees.values.none { w -> w.signum() > 0 } }.map { it.id }
        if (unassigned.isNotEmpty()) throw SplitError.UnassignedItems(unassigned)
        if (participants.isEmpty()) throw SplitError.NoParticipants

        val itemShares = HashMap<UUID, Long>()
        for (item in items) {
            if (item.amountMinor == 0L) continue
            val positive = item.assignees.filterValues { it.signum() > 0 }
            for ((id, value) in SplitRule.Shares(positive).allocate(item.amountMinor)) itemShares[id] = (itemShares[id] ?: 0L) + value
        }
        val extras = extrasMinor
        if (extras == 0L) return itemShares
        val weights = itemShares.mapValues { maxOf(it.value, 0L) }
        if (weights.values.none { it > 0 }) throw SplitError.MixedSigns
        val extraShares = Apportionment.allocate(extras, weights)
        val result = HashMap(itemShares)
        for ((id, value) in extraShares) result[id] = (result[id] ?: 0L) + value
        return result
    }
}
