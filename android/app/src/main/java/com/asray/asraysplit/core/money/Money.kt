package com.asray.asraysplit.core.money

import java.math.BigDecimal
import java.math.RoundingMode
import java.text.DecimalFormat
import java.text.NumberFormat
import java.util.Currency
import java.util.Locale

sealed class MoneyError(message: String) : Exception(message) {
    data class CurrencyMismatch(val lhs: CurrencyCode, val rhs: CurrencyCode) : MoneyError("Currency mismatch $lhs/$rhs")
    data object Overflow : MoneyError("Overflow") { private fun readResolve(): Any = Overflow }
    data class TooManyFractionDigits(val allowed: Int) : MoneyError("Too many fraction digits")
    data object InvalidNumber : MoneyError("Invalid number") { private fun readResolve(): Any = InvalidNumber }
    data object NegativeNotAllowed : MoneyError("Negative not allowed") { private fun readResolve(): Any = NegativeNotAllowed }
}

/**
 * An exact amount of money stored as integer minor units (cents, yen, fils…).
 *
 * `Double`/`Float` must never be used for money. Arithmetic is checked for overflow and currency mismatch.
 */
data class Money(val minorUnits: Long, val currency: CurrencyCode) {
    val isZero get() = minorUnits == 0L
    val isNegative get() = minorUnits < 0
    val isPositive get() = minorUnits > 0

    /** Exact decimal value in major units, e.g. 1234 USD minor units -> 12.34. */
    val decimalValue: BigDecimal get() = BigDecimal.valueOf(minorUnits, currency.fractionDigits)

    fun plus(other: Money): Money {
        if (other.currency != currency) throw MoneyError.CurrencyMismatch(currency, other.currency)
        return Money(checkedAdd(minorUnits, other.minorUnits), currency)
    }

    fun minus(other: Money): Money {
        if (other.currency != currency) throw MoneyError.CurrencyMismatch(currency, other.currency)
        return try { Money(Math.subtractExact(minorUnits, other.minorUnits), currency) } catch (e: ArithmeticException) { throw MoneyError.Overflow }
    }

    val negated get() = Money(-minorUnits, currency)
    val absolute get() = Money(if (minorUnits == Long.MIN_VALUE) Long.MAX_VALUE else kotlin.math.abs(minorUnits), currency)

    /** Locale-aware currency string with the currency's own number of digits (e.g. €12.30, ¥1,200, KWD 1.250). */
    fun formatted(locale: Locale = Locale.getDefault()): String {
        val format = NumberFormat.getCurrencyInstance(locale) as DecimalFormat
        runCatching { format.currency = Currency.getInstance(currency.rawValue) }
        format.minimumFractionDigits = currency.fractionDigits
        format.maximumFractionDigits = currency.fractionDigits
        format.roundingMode = RoundingMode.UNNECESSARY
        return format.format(decimalValue)
    }

    override fun toString(): String = "${decimalValue.toPlainString()} ${currency.rawValue}"

    companion object {
        fun zero(currency: CurrencyCode) = Money(0, currency)

        /** Converts a decimal major-unit amount into exact minor units, rejecting extra precision. */
        fun ofDecimal(decimal: BigDecimal, currency: CurrencyCode): Money {
            val scaled = decimal.movePointRight(currency.fractionDigits)
            val rounded = scaled.setScale(0, RoundingMode.HALF_UP)
            if (rounded.compareTo(scaled) != 0) throw MoneyError.TooManyFractionDigits(currency.fractionDigits)
            return try { Money(rounded.longValueExact(), currency) } catch (e: ArithmeticException) { throw MoneyError.Overflow }
        }

        fun sum(values: List<Money>, currency: CurrencyCode): Money = values.fold(zero(currency)) { acc, value -> acc.plus(value) }
    }
}

fun checkedAdd(a: Long, b: Long): Long = try { Math.addExact(a, b) } catch (e: ArithmeticException) { throw MoneyError.Overflow }

/** Checked sum used by domain code; overflow is never acceptable for user money. */
fun Iterable<Long>.checkedSum(): Long = fold(0L) { acc, value -> checkedAdd(acc, value) }
