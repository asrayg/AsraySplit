package com.asray.asraysplit.features.money

import com.asray.asraysplit.core.domain.sortKey
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.PaymentParseResult
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.Money
import java.math.BigDecimal

/**
 * Deterministic, offline reader for simple payment lines ("Maya paid Sam 40", "I paid Jordan 25 cash",
 * "jordan paid me back 25"). Demo mode uses it in place of the `parse-payments` Edge Function and returns the same
 * wire shape, so the review screen treats both the same way. Anything it can't read goes to `unparsed`.
 */
object PaymentTextParser {
    private val PAY_VERBS = Regex("""\b(paid|pays|pay|sent|sends|send|gave|gives|give|transferred|venmo'?d|venmoed|paypal'?d|paypaled|zelled|zelle'?d|repaid|reimbursed)\b""", RegexOption.IGNORE_CASE)
    /** "Sam got 20 from Maya": the second name is the payer. */
    private val REVERSE = Regex("""\b(from|by)\s*$""", RegexOption.IGNORE_CASE)
    private val AMOUNT = Regex("""(?<![\w.])[€$£¥]?\s?(\d{1,7}(?:[.,]\d{1,2})?)(?![\d])""")
    private val METHODS: List<Pair<Regex, PaymentMethod>> = listOf(
        Regex("""\bvenmo""", RegexOption.IGNORE_CASE) to PaymentMethod.VENMO,
        Regex("""\bpaypal""", RegexOption.IGNORE_CASE) to PaymentMethod.PAYPAL,
        Regex("""\bcash\b""", RegexOption.IGNORE_CASE) to PaymentMethod.CASH,
        Regex("""\b(card|credit|debit)\b""", RegexOption.IGNORE_CASE) to PaymentMethod.CARD,
        Regex("""\b(bank|transfer|transferred|wire|wired|iban|revolut|wise|zelle|zelled)""", RegexOption.IGNORE_CASE) to PaymentMethod.BANK_TRANSFER,
    )

    fun parse(text: String, trip: Trip, me: ParticipantID?): PaymentParseResult {
        val items = mutableListOf<PaymentParseResult.Item>()
        val unparsed = mutableListOf<String>()
        for (fragment in split(text)) {
            val item = parseLine(fragment, trip, me)
            if (item != null) items += item else unparsed += fragment
        }
        return PaymentParseResult(items, unparsed)
    }

    /** One payment per line, comma, semicolon or " and then ". */
    internal fun split(text: String): List<String> =
        text.split(Regex("""[\n;]+|(?<!\d),|,(?!\d)|\s+(?:and then|then)\s+""", RegexOption.IGNORE_CASE)).map { it.trim().trimEnd('.', '!') }.filter { it.isNotBlank() }

    private data class Mention(val participant: ParticipantID, val start: Int, val end: Int)

    private fun mentions(line: String, trip: Trip, me: ParticipantID?): List<Mention> {
        val found = mutableListOf<Mention>()
        val taken = BooleanArray(line.length)
        // Longest names first so "Sam Lee" wins over "Sam".
        val names = trip.participants.filter { it.archivedAt == null && it.displayName.isNotBlank() }.sortedByDescending { it.displayName.length }
        for (p in names) {
            val pattern = Regex("""(?<![\p{L}\p{N}])${Regex.escape(p.displayName.trim())}(?:'s)?(?![\p{L}\p{N}])""", RegexOption.IGNORE_CASE)
            for (m in pattern.findAll(line)) {
                if ((m.range.first..m.range.last).any { taken[it] }) continue
                (m.range.first..m.range.last).forEach { taken[it] = true }
                found += Mention(p.id, m.range.first, m.range.last + 1)
            }
        }
        if (me != null) {
            for (m in Regex("""(?<![\p{L}\p{N}'])(i|me|my|myself)(?![\p{L}\p{N}'])""", RegexOption.IGNORE_CASE).findAll(line)) {
                if ((m.range.first..m.range.last).any { taken[it] }) continue
                found += Mention(me, m.range.first, m.range.last + 1)
            }
        }
        return found.sortedBy { it.start }
    }

    private fun parseLine(line: String, trip: Trip, me: ParticipantID?): PaymentParseResult.Item? {
        val people = mentions(line, trip, me).distinctBy { it.participant }
        if (people.size < 2) return null
        val amount = amountIn(line, people, trip) ?: return null
        var (from, to) = people[0] to people[1]
        if (REVERSE.containsMatchIn(line.substring(0, to.start))) from = to.also { to = from }
        val method = METHODS.firstOrNull { it.first.containsMatchIn(line) }?.second ?: PaymentMethod.OTHER
        // Exactly two people and a payment verb: nothing left to guess. Otherwise ask the user to check it.
        val confident = people.size == 2 && PAY_VERBS.containsMatchIn(line)
        return PaymentParseResult.Item(
            fromParticipantId = from.participant.sortKey,
            toParticipantId = to.participant.sortKey,
            amountMinor = amount,
            currency = trip.baseCurrency.rawValue,
            method = method.wireValue,
            note = null,
            sourceText = line,
            confidence = if (confident) PaymentParseResult.CONFIDENCE_HIGH else PaymentParseResult.CONFIDENCE_LOW,
        )
    }

    /** The first number that isn't part of a name, in the trip's currency. */
    private fun amountIn(line: String, people: List<Mention>, trip: Trip): Long? {
        for (m in AMOUNT.findAll(line)) {
            if (people.any { m.range.first < it.end && m.range.last >= it.start }) continue
            val raw = m.groupValues[1].replace(',', '.')
            val minor = runCatching { Money.ofDecimal(BigDecimal(raw), trip.baseCurrency).minorUnits }.getOrNull() ?: continue
            if (minor > 0) return minor
        }
        return null
    }
}

/** The JSON value the server uses for a method (`bank_transfer`, `venmo`…). */
val PaymentMethod.wireValue: String
    get() = when (this) {
        PaymentMethod.CASH -> "cash"
        PaymentMethod.CARD -> "card"
        PaymentMethod.BANK_TRANSFER -> "bank_transfer"
        PaymentMethod.VENMO -> "venmo"
        PaymentMethod.PAYPAL -> "paypal"
        PaymentMethod.OTHER -> "other"
    }

fun paymentMethodOf(wire: String?): PaymentMethod? = PaymentMethod.entries.firstOrNull { it.wireValue == wire?.trim()?.lowercase() }
