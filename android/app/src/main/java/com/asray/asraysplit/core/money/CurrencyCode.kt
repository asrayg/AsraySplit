package com.asray.asraysplit.core.money

import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.SerializationException
import java.util.Currency
import java.util.Locale

/** An ISO 4217 alphabetic currency code with the metadata needed for exact minor-unit math. */
@Serializable(with = CurrencyCodeSerializer::class)
class CurrencyCode private constructor(val rawValue: String) : Comparable<CurrencyCode> {

    /** Number of digits after the decimal separator (ISO 4217 minor unit exponent). */
    val fractionDigits: Int
        get() = when (rawValue) {
            in zeroDecimal -> 0
            in threeDecimal -> 3
            else -> 2
        }

    /** 10^fractionDigits as an integer scale. */
    val minorUnitScale: Long
        get() {
            var scale = 1L
            repeat(fractionDigits) { scale *= 10 }
            return scale
        }

    fun localizedName(locale: Locale = Locale.getDefault()): String =
        runCatching { Currency.getInstance(rawValue).getDisplayName(locale) }.getOrDefault(rawValue)

    override fun compareTo(other: CurrencyCode): Int = rawValue.compareTo(other.rawValue)
    override fun equals(other: Any?): Boolean = other is CurrencyCode && other.rawValue == rawValue
    override fun hashCode(): Int = rawValue.hashCode()
    override fun toString(): String = rawValue

    companion object {
        fun of(value: String): CurrencyCode? {
            val code = value.trim().uppercase(Locale.ROOT)
            if (code.length != 3 || !code.all { it in 'A'..'Z' }) return null
            return CurrencyCode(code)
        }

        operator fun invoke(value: String): CurrencyCode = requireNotNull(of(value)) { "Invalid currency $value" }

        // Kept in sync with `public.currencies` seed data in the database migrations.
        val zeroDecimal = setOf("BIF", "CLP", "DJF", "GNF", "ISK", "JPY", "KMF", "KRW", "PYG", "RWF", "UGX", "UYI", "VND", "VUV", "XAF", "XOF", "XPF")
        val threeDecimal = setOf("BHD", "IQD", "JOD", "KWD", "LYD", "OMR", "TND")

        val USD = CurrencyCode("USD")
        val EUR = CurrencyCode("EUR")
        val GBP = CurrencyCode("GBP")
        val JPY = CurrencyCode("JPY")
        val KWD = CurrencyCode("KWD")

        /** Currencies offered in pickers. The database accepts any code present in `public.currencies`. */
        val common: List<CurrencyCode> = listOf(
            "USD", "EUR", "GBP", "CAD", "AUD", "NZD", "JPY", "CHF", "MXN", "INR", "THB", "SGD", "HKD", "KRW", "SEK", "NOK", "DKK",
            "ISK", "BRL", "ZAR", "AED", "KWD", "TRY", "IDR", "VND", "PHP", "CZK", "PLN", "HUF",
        ).map { CurrencyCode(it) }

        fun deviceDefault(): CurrencyCode =
            runCatching { of(Currency.getInstance(Locale.getDefault()).currencyCode) }.getOrNull() ?: USD
    }
}

object CurrencyCodeSerializer : KSerializer<CurrencyCode> {
    override val descriptor = PrimitiveSerialDescriptor("CurrencyCode", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: CurrencyCode) = encoder.encodeString(value.rawValue)
    override fun deserialize(decoder: Decoder): CurrencyCode {
        val raw = decoder.decodeString()
        return CurrencyCode.of(raw) ?: throw SerializationException("Invalid currency code $raw")
    }
}
