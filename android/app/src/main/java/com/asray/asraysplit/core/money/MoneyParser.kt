package com.asray.asraysplit.core.money

import java.math.BigDecimal
import java.text.DecimalFormatSymbols
import java.util.Locale

/**
 * Parses user-typed amounts into exact minor units using the user's locale.
 * Parsing happens once at the edge of the system; everything downstream uses integer minor units.
 */
class MoneyParser(private val locale: Locale = Locale.getDefault()) {
    private val symbols = DecimalFormatSymbols.getInstance(locale)
    private val decimalSeparator = symbols.decimalSeparator.toString()
    private val groupingSeparator = symbols.groupingSeparator.toString()

    fun parse(input: String, currency: CurrencyCode, allowNegative: Boolean = false): Money {
        val decimal = parseDecimal(input)
        if (!allowNegative && decimal.signum() < 0) throw MoneyError.NegativeNotAllowed
        return Money.ofDecimal(decimal, currency)
    }

    /** Accepts grouping separators, currency symbols, and both the locale decimal separator and `.`. */
    fun parseDecimal(input: String): BigDecimal {
        var text = input.trim()
        if (text.isEmpty()) throw MoneyError.InvalidNumber
        var negative = false
        if (text.startsWith("-") || text.startsWith("−")) { negative = true; text = text.substring(1) }
        if (text.startsWith("(") && text.endsWith(")") && text.length >= 2) { negative = true; text = text.substring(1, text.length - 1) }

        // Remove currency symbols, letters and spaces (including narrow no-break spaces used as grouping).
        text = text.filter { ch ->
            ch.isDigit() && ch in '0'..'9' || ch.toString() == decimalSeparator || ch.toString() == groupingSeparator || ch == '.' || ch == ','
        }
        if (text.isEmpty()) throw MoneyError.InvalidNumber

        val lastDot = text.lastIndexOf('.')
        val lastComma = text.lastIndexOf(',')
        val normalized = when {
            lastDot < 0 && lastComma < 0 -> text
            lastDot >= 0 && lastComma >= 0 -> normalize(text, maxOf(lastDot, lastComma))
            lastDot >= 0 -> resolveSingleKind(text, '.', lastDot)
            else -> resolveSingleKind(text, ',', lastComma)
        }
        if (normalized.isEmpty() || normalized.count { it == '.' } > 1) throw MoneyError.InvalidNumber
        val value = try { BigDecimal(normalized) } catch (e: NumberFormatException) { throw MoneyError.InvalidNumber }
        return if (negative) value.negate() else value
    }

    private fun normalize(text: String, decimalAt: Int): String {
        val integer = text.substring(0, decimalAt).filter { it in '0'..'9' }
        val fraction = text.substring(decimalAt + 1).filter { it in '0'..'9' }
        val whole = integer.ifEmpty { "0" }
        return if (fraction.isEmpty()) whole else "$whole.$fraction"
    }

    private fun resolveSingleKind(text: String, separator: Char, lastIndex: Int): String {
        val count = text.count { it == separator }
        val digitsAfter = text.length - lastIndex - 1
        // "1,234,567" or "1.234.567": multiple occurrences means grouping.
        if (count > 1) {
            val groups = text.split(separator)
            if (!groups.drop(1).all { it.length == 3 } || groups.first().length !in 1..3) return ""
            return text.filter { it in '0'..'9' }
        }
        // A single separator followed by exactly three digits is ambiguous ("1,234"). Trust the locale.
        if (digitsAfter == 3 && separator.toString() != decimalSeparator) return text.filter { it in '0'..'9' }
        return normalize(text, lastIndex)
    }

    /** Plain editable representation (no grouping, no symbol) for pre-filling text fields. */
    fun editableString(money: Money): String {
        val digits = money.currency.fractionDigits
        val magnitude = money.decimalValue.abs()
        val sign = if (money.minorUnits < 0) "-" else ""
        if (digits == 0) return sign + magnitude.toPlainString()
        return sign + magnitude.toPlainString().replace(".", decimalSeparator)
    }
}
