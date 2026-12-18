package com.asray.asraysplit.domain

import com.asray.asraysplit.core.domain.CurrencyConversion
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.money.MoneyError
import com.asray.asraysplit.core.money.MoneyParser
import com.asray.asraysplit.core.money.checkedSum
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.math.BigDecimal
import java.util.Locale
import java.util.UUID

class MoneyTest {
    private val usd = CurrencyCode.USD
    private val eur = CurrencyCode.EUR
    private val jpy = CurrencyCode.JPY
    private val kwd = CurrencyCode.KWD

    @Test fun fractionDigits() {
        assertEquals(2, usd.fractionDigits)
        assertEquals(0, jpy.fractionDigits)
        assertEquals(3, kwd.fractionDigits)
        assertEquals(0, CurrencyCode.of("isk")?.fractionDigits)
        assertNull(CurrencyCode.of("US"))
        assertNull(CurrencyCode.of("U\$D"))
    }

    @Test fun decimalConversionIsExact() {
        assertEquals(1234L, Money.ofDecimal(BigDecimal("12.34"), usd).minorUnits)
        assertEquals(1500L, Money.ofDecimal(BigDecimal(1500), jpy).minorUnits)
        assertEquals(1005L, Money.ofDecimal(BigDecimal("1.005"), kwd).minorUnits)
        assertThrows(MoneyError::class.java) { Money.ofDecimal(BigDecimal("1.005"), usd) }
        assertThrows(MoneyError::class.java) { Money.ofDecimal(BigDecimal("10.5"), jpy) }
    }

    @Test fun arithmeticChecksCurrencyAndOverflow() {
        val a = Money(100, usd)
        assertEquals(123L, a.plus(Money(23, usd)).minorUnits)
        val error = assertThrows(MoneyError::class.java) { a.plus(Money(1, eur)) }
        assertEquals(MoneyError.CurrencyMismatch(usd, eur), error)
        assertThrows(MoneyError::class.java) { Money(Long.MAX_VALUE, usd).plus(Money(1, usd)) }
        assertThrows(MoneyError::class.java) { listOf(Long.MAX_VALUE, 1L).checkedSum() }
    }

    @Test fun parserHandlesLocales() {
        val us = MoneyParser(Locale.US)
        val de = MoneyParser(Locale.GERMANY)
        assertEquals(123_456L, us.parse("1,234.56", usd).minorUnits)
        assertEquals(1250L, us.parse("\$12.5", usd).minorUnits)
        assertEquals(123_400L, us.parse("1,234", usd).minorUnits)
        assertEquals(123_456L, de.parse("1.234,56", eur).minorUnits)
        assertEquals(1250L, de.parse("12,5", eur).minorUnits)
        assertEquals(123_400L, de.parse("1.234", eur).minorUnits)
        assertEquals(1250L, us.parse("12.50", eur).minorUnits)
        assertEquals(1500L, us.parse("¥1,500", jpy).minorUnits)
        assertEquals(1250L, us.parse("1.250", kwd).minorUnits)
        assertEquals(50L, us.parse("0.5", usd).minorUnits)
    }

    @Test fun parserRejectsBadInput() {
        val us = MoneyParser(Locale.US)
        for (bad in listOf("", "abc", "1.234.5", "12.345", "-5")) {
            assertThrows(bad, MoneyError::class.java) { us.parse(bad, usd) }
        }
        assertEquals(-500L, us.parse("-5", usd, allowNegative = true).minorUnits)
        assertThrows(MoneyError::class.java) { us.parse("10.5", jpy) }
    }

    @Test fun editableStringRoundTrips() {
        val us = MoneyParser(Locale.US)
        for (money in listOf(Money(5, usd), Money(123_456, usd), Money(1500, jpy), Money(1005, kwd), Money(-250, usd))) {
            val text = us.editableString(money)
            assertEquals(text, money, us.parse(text, money.currency, allowNegative = true))
        }
        assertEquals("0.05", us.editableString(Money(5, usd)))
    }

    @Test fun formattingUsesCurrencyDigits() {
        assertEquals("¥1,500", Money(1500, jpy).formatted(Locale.US))
        assertEquals("\$1,234.56", Money(123_456, usd).formatted(Locale.US))
        assertTrue(Money(1005, kwd).formatted(Locale.US).contains("1.005"))
    }

    @Test fun currencyConversionRoundsHalfAwayFromZero() {
        assertEquals(1083L, CurrencyConversion.convert(1000, eur, usd, BigDecimal("1.0825")))
        assertEquals(-1083L, CurrencyConversion.convert(-1000, eur, usd, BigDecimal("1.0825")))
        assertEquals(1005L, CurrencyConversion.convert(1500, jpy, usd, BigDecimal("0.0067")))
        assertEquals(1495L, CurrencyConversion.convert(1000, usd, jpy, BigDecimal("149.5")))
        assertEquals(777L, CurrencyConversion.convert(777, usd, usd, BigDecimal(2)))
    }

    @Test fun convertedSharesSumToConvertedTotal() {
        val ids = List(3) { UUID.randomUUID() }
        val shares = ids.zip(listOf(334L, 333L, 333L)).toMap()
        val converted = CurrencyConversion.convertShares(shares, 1000, eur, jpy, BigDecimal("161.37"))
        assertEquals(CurrencyConversion.convert(1000, eur, jpy, BigDecimal("161.37")), converted.values.sum())
    }
}
