package com.asray.asraysplit.core.domain

import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.MoneyError
import com.asray.asraysplit.core.money.checkedSum
import java.math.BigDecimal
import java.math.BigInteger
import java.math.RoundingMode
import java.util.UUID

/** Stable ordering used everywhere a tie must be broken. Matches PostgreSQL `uuid` ordering (lowercase hex). */
val UUID.sortKey: String get() = toString().lowercase()

sealed class AllocationError(message: String) : Exception(message) {
    data object NoParticipants : AllocationError("No participants") { private fun readResolve(): Any = NoParticipants }
    data class NonPositiveWeight(val id: UUID) : AllocationError("Negative weight")
    data object ZeroTotalWeight : AllocationError("Zero total weight") { private fun readResolve(): Any = ZeroTotalWeight }
}

/**
 * Deterministic largest-remainder apportionment of an integer amount by integer weights.
 *
 * The result always sums exactly to `total`. Remainder units go to the largest fractional remainders,
 * ties broken by ascending participant ID, so every device and the server compute identical splits.
 */
object Apportionment {
    fun allocate(total: Long, weights: Map<UUID, Long>): Map<UUID, Long> {
        if (weights.isEmpty()) throw AllocationError.NoParticipants
        for ((id, weight) in weights) if (weight < 0) throw AllocationError.NonPositiveWeight(id)
        val weightSum = weights.values.checkedSum()
        if (weightSum <= 0) throw AllocationError.ZeroTotalWeight
        if (total == 0L) return weights.mapValues { 0L }

        val magnitude = BigInteger.valueOf(total).abs()
        val divisor = BigInteger.valueOf(weightSum)
        val floors = HashMap<UUID, BigInteger>()
        val remainders = ArrayList<Pair<UUID, BigInteger>>()
        var assigned = BigInteger.ZERO
        for ((id, weight) in weights) {
            val (quotient, remainder) = magnitude.multiply(BigInteger.valueOf(weight)).divideAndRemainder(divisor).let { it[0] to it[1] }
            floors[id] = quotient
            assigned += quotient
            remainders += id to remainder
        }
        var leftover = magnitude - assigned
        remainders.sortWith { lhs, rhs ->
            val byRemainder = rhs.second.compareTo(lhs.second)
            if (byRemainder != 0) byRemainder else lhs.first.sortKey.compareTo(rhs.first.sortKey)
        }
        var index = 0
        while (leftover.signum() > 0) {
            val id = remainders[index % remainders.size].first
            // Zero-weight participants never receive remainder units.
            if ((weights[id] ?: 0L) > 0) {
                floors[id] = floors.getValue(id) + BigInteger.ONE
                leftover -= BigInteger.ONE
            }
            index++
        }
        val sign = if (total < 0) -1L else 1L
        return floors.mapValues { it.value.toLong() * sign }
    }

    /** Splits `total` equally among `participants`. */
    fun equal(total: Long, participants: List<UUID>): Map<UUID, Long> {
        if (participants.isEmpty()) throw AllocationError.NoParticipants
        return allocate(total, participants.associateWith { 1L })
    }
}

/** Exact currency conversion with a stored rate. Rounds half away from zero, like PostgreSQL `round(numeric)`. */
object CurrencyConversion {
    /** [rate]: units of `to` per one unit of `from` (major units). */
    fun convert(minorUnits: Long, from: CurrencyCode, to: CurrencyCode, rate: BigDecimal): Long {
        if (from == to) return minorUnits
        val value = BigDecimal.valueOf(minorUnits).multiply(rate)
            .multiply(BigDecimal.valueOf(to.minorUnitScale))
            .divide(BigDecimal.valueOf(from.minorUnitScale), 12, RoundingMode.HALF_UP)
        val rounded = value.setScale(0, RoundingMode.HALF_UP)
        return try { rounded.longValueExact() } catch (e: ArithmeticException) { throw MoneyError.Overflow }
    }

    /**
     * Converts a set of original-currency shares into base-currency shares that sum exactly to the converted
     * total, using the original shares as apportionment weights.
     */
    fun convertShares(shares: Map<UUID, Long>, total: Long, from: CurrencyCode, to: CurrencyCode, rate: BigDecimal): Map<UUID, Long> {
        if (from == to) return shares
        val baseTotal = convert(total, from, to, rate)
        val weights = shares.mapValues { if (it.value == Long.MIN_VALUE) Long.MAX_VALUE else kotlin.math.abs(it.value) }
        if (weights.values.all { it == 0L }) return shares.mapValues { 0L }
        return Apportionment.allocate(baseTotal, weights)
    }
}
