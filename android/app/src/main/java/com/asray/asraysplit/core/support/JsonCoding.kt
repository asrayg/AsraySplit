package com.asray.asraysplit.core.support

import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.jsonPrimitive
import java.math.BigDecimal
import java.time.Instant
import java.time.LocalDate
import java.time.OffsetDateTime
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.time.temporal.ChronoField
import java.util.UUID

/** UUIDs on the wire are lowercase strings (PostgreSQL `uuid`). */
object UUIDSerializer : KSerializer<UUID> {
    override val descriptor = PrimitiveSerialDescriptor("UUID", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: UUID) = encoder.encodeString(value.toString().lowercase())
    override fun deserialize(decoder: Decoder): UUID = UUID.fromString(decoder.decodeString())
}

/** Timestamps with optional fractional seconds and "+00" / "+00:00" / "Z" offsets, as PostgreSQL emits them. */
object InstantSerializer : KSerializer<Instant> {
    override val descriptor = PrimitiveSerialDescriptor("Instant", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: Instant) = encoder.encodeString(PostgresDate.timestamp(value))
    override fun deserialize(decoder: Decoder): Instant {
        val raw = decoder.decodeString()
        return PostgresDate.parse(raw) ?: throw SerializationException("Unrecognized date $raw")
    }
}

/** Calendar days ("2026-12-17"). Accepts full timestamps too (their UTC day). */
object DaySerializer : KSerializer<LocalDate> {
    override val descriptor = PrimitiveSerialDescriptor("LocalDate", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: LocalDate) = encoder.encodeString(value.toString())
    override fun deserialize(decoder: Decoder): LocalDate {
        val raw = decoder.decodeString()
        if (raw.length == 10) return LocalDate.parse(raw)
        return PostgresDate.parse(raw)?.atOffset(ZoneOffset.UTC)?.toLocalDate() ?: throw SerializationException("Unrecognized day $raw")
    }
}

/**
 * A decimal that round-trips exactly through JSON numbers or strings (PostgreSQL `numeric`). Numbers are read from
 * their literal text, never through floating point. Encoded as a string, like the iOS app.
 */
object DecimalSerializer : KSerializer<BigDecimal> {
    override val descriptor = PrimitiveSerialDescriptor("Decimal", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: BigDecimal) = encoder.encodeString(value.stripTrailingZerosSafe().toPlainString())
    override fun deserialize(decoder: Decoder): BigDecimal {
        if (decoder is JsonDecoder) {
            val element = decoder.decodeJsonElement()
            return BigDecimal(element.jsonPrimitive.content)
        }
        return BigDecimal(decoder.decodeString())
    }
}

fun BigDecimal.stripTrailingZerosSafe(): BigDecimal = if (signum() == 0) BigDecimal.ZERO else stripTrailingZeros()

typealias Id = @Serializable(with = UUIDSerializer::class) UUID
typealias Timestamp = @Serializable(with = InstantSerializer::class) Instant
typealias Day = @Serializable(with = DaySerializer::class) LocalDate
typealias Dec = @Serializable(with = DecimalSerializer::class) BigDecimal

object PostgresDate {
    private val parser: DateTimeFormatter = DateTimeFormatterBuilder()
        .appendPattern("yyyy-MM-dd'T'HH:mm:ss")
        .optionalStart().appendFraction(ChronoField.NANO_OF_SECOND, 0, 9, true).optionalEnd()
        .appendOffset("+HH:MM:ss", "Z")
        .toFormatter()
    private val writer: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'").withZone(ZoneOffset.UTC)

    fun parse(raw: String): Instant? {
        var text = raw.trim().replace(' ', 'T')
        if (text.length == 10) return runCatching { LocalDate.parse(text).atStartOfDay(ZoneOffset.UTC).toInstant() }.getOrNull()
        // PostgreSQL emits "+00" style offsets; normalize to "+00:00".
        Regex("[+-]\\d{2}$").find(text)?.let { text = text + ":00" }
        Regex("[+-]\\d{4}$").find(text)?.let { text = text.dropLast(2) + ":" + text.takeLast(2) }
        return runCatching { OffsetDateTime.parse(text, parser).toInstant() }.getOrNull()
            ?: runCatching { Instant.parse(text) }.getOrNull()
    }

    fun timestamp(instant: Instant): String = writer.format(instant)
    fun day(date: LocalDate): String = date.toString()
}

object JsonCoding {
    val json: Json = Json {
        ignoreUnknownKeys = true
        explicitNulls = false
        encodeDefaults = true
        coerceInputValues = true
        isLenient = false
    }

    val pretty: Json = Json(json) { prettyPrint = true }
}

fun JsonPrimitive.contentOrNullSafe(): String? = if (isString || content != "null") content else null
