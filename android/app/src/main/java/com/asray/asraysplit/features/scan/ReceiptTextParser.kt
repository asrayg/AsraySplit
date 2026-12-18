package com.asray.asraysplit.features.scan

import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.MoneyParser
import java.math.BigDecimal
import java.util.Locale
import java.util.UUID

/** A receipt reading (OCR or manual). Untrusted: always shown for review before it becomes an expense. */
data class ReceiptScanResult(
    val merchant: String? = null,
    val currency: CurrencyCode? = null,
    val items: List<Item>,
    val subtotalMinor: Long? = null,
    val taxMinor: Long = 0,
    val serviceFeeMinor: Long = 0,
    val tipMinor: Long = 0,
    val discountMinor: Long = 0,
    val totalMinor: Long? = null,
    val confidence: Double,
    val source: Source,
) {
    enum class Source { AI, ON_DEVICE, MANUAL }
    data class Item(val id: UUID = UUID.randomUUID(), val name: String, val quantity: BigDecimal = BigDecimal.ONE, val amountMinor: Long, val confidence: Double = 1.0)

    val totals get() = com.asray.asraysplit.core.domain.ReceiptTotals(items.map { it.amountMinor }, subtotalMinor, taxMinor, serviceFeeMinor, tipMinor, discountMinor, totalMinor)
}

/**
 * On-device OCR text parser (no network, no AI), port of iOS `ReceiptTextParser`. Produces a low-confidence draft in
 * exact minor units that the user must review.
 */
object ReceiptTextParser {
    data class AmountLine(val label: String, val minor: Long, val negative: Boolean)

    /** Trailing amount on a line. Currencies with minor units require the fraction ("12" alone is usually a table number). */
    private fun amountPattern(currency: CurrencyCode): Regex {
        val fraction = if (currency.fractionDigits == 0) "" else "[.,]\\d{${currency.fractionDigits}}"
        return Regex("(-?\\(?[$€£¥₹]?\\s?\\d{1,3}(?:[.,\\s]?\\d{3})*$fraction\\)?)\\s*[A-Z]{0,3}\\s*$")
    }

    private val quantityPattern = Regex("""^(\d{1,3})\s*[xX@]\s+""")
    private val leadingQuantityPattern = Regex("""^(\d{1,2})\s+(?=\p{L})""")
    private val subtotalPattern = Regex("""sub[\s\-_.]*(total|ttl|tot)\b|net amount""")
    private val paymentPattern = Regex("""\b(change|cash|visa|mastercard|amex|card|debit|credit|tarjeta|efectivo)\b""")
    private val percentPattern = Regex("""\d+(?:[.,]\d+)?\s*%""")

    fun amountLine(line: String, currency: CurrencyCode, locale: Locale = Locale.getDefault()) = amountLine(line, amountPattern(currency), MoneyParser(locale), currency)

    private fun isPunct(ch: Char) = when (Character.getType(ch).toByte()) {
        Character.CONNECTOR_PUNCTUATION, Character.DASH_PUNCTUATION, Character.START_PUNCTUATION, Character.END_PUNCTUATION,
        Character.INITIAL_QUOTE_PUNCTUATION, Character.FINAL_QUOTE_PUNCTUATION, Character.OTHER_PUNCTUATION -> true
        else -> false
    }

    private fun amountLine(line: String, pattern: Regex, parser: MoneyParser, currency: CurrencyCode): AmountLine? {
        val match = pattern.find(line) ?: return null
        val group = match.groups[1] ?: return null
        var amountText = group.value
        val negative = amountText.contains("-") || amountText.contains("(") || amountText.contains("−")
        amountText = amountText.replace("(", "").replace(")", "").replace("-", "").replace("−", "")
        val money = runCatching { parser.parse(amountText, currency) }.getOrNull() ?: return null
        var label = line.substring(0, group.range.first)
        val trimmed = label.trim()
        val leadingMinus = trimmed.endsWith("-") || trimmed.endsWith("−")
        label = label.trim { it.isWhitespace() || isPunct(it) || it == '−' }
        return AmountLine(label, money.minorUnits, negative || leadingMinus)
    }

    /** Swift `String.capitalized`: first letter of each word upper-case, the rest lower-case. */
    fun capitalized(text: String): String {
        val out = StringBuilder(text.length)
        var startOfWord = true
        for (ch in text) {
            out.append(if (startOfWord) ch.titlecaseChar() else ch.lowercaseChar())
            startOfWord = ch.isWhitespace()
        }
        return out.toString()
    }

    fun parse(text: String, currency: CurrencyCode, locale: Locale = Locale.getDefault()) = parse(text.split(Regex("\\r?\\n|\\r")), currency, locale)

    fun parse(rawLines: List<String>, currency: CurrencyCode, locale: Locale = Locale.getDefault()): ReceiptScanResult {
        val parser = MoneyParser(locale)
        val lines = rawLines.map { it.trim() }.filter { it.isNotEmpty() }
        val items = mutableListOf<ReceiptScanResult.Item>()
        var subtotal: Long? = null; var taxLines = 0L; var taxTotal: Long? = null; var tip = 0L; var fee = 0L; var discount = 0L
        var merchant: String? = null
        val totals = mutableListOf<Long>()
        val pattern = amountPattern(currency)

        val pricedLabels = lines.mapNotNull { amountLine(it, pattern, parser, currency)?.label }
        val quantityLed = pricedLabels.count { leadingQuantityPattern.containsMatchIn(it) } >= 2
        var seenSubtotal = false
        var lastWasItem = false

        for (line in lines) {
            val parsed = amountLine(line, pattern, parser, currency)
            if (parsed == null) {
                val hasLetters = line.any { it.isLetter() }
                if (merchant == null && hasLetters && line.length >= 3) merchant = capitalized(line)
                else if (lastWasItem && !seenSubtotal && hasLetters && line.none { it.isDigit() } && line.length <= 30 && items.isNotEmpty()) {
                    val last = items.removeAt(items.size - 1)
                    items += last.copy(name = last.name + " " + capitalized(line))
                }
                lastWasItem = false
                continue
            }
            val amount = parsed.minor
            var label = parsed.label
            val lower = label.lowercase()
            val isTaxWord = listOf("tax", "vat", "gst", "iva", "ivu", "mwst", "impuesto").any { lower.contains(it) }
            lastWasItem = false

            when {
                subtotalPattern.containsMatchIn(lower) -> { subtotal = amount; seenSubtotal = true }
                isTaxWord && lower.contains("total") -> taxTotal = amount
                isTaxWord || (seenSubtotal && percentPattern.containsMatchIn(lower) && !lower.contains("tip") && !lower.contains("discount")) -> taxLines += amount
                listOf("tip", "gratuity", "pourboire", "propina").any { lower.contains(it) } -> tip += amount
                listOf("service", "fee", "cover").any { lower.contains(it) } -> fee += amount
                listOf("discount", "coupon", "promo", "descuento").any { lower.contains(it) } || parsed.negative -> discount += amount
                lower.contains("total") || lower.contains("amount due") || lower.contains("balance due") || lower == "due" -> totals += amount
                paymentPattern.containsMatchIn(lower) -> continue
                seenSubtotal -> continue
                label.isNotEmpty() && amount > 0 -> {
                    if (quantityLed && !leadingQuantityPattern.containsMatchIn(label) && items.isNotEmpty()) {
                        val last = items.removeAt(items.size - 1)
                        items += last.copy(amountMinor = last.amountMinor + amount, name = last.name + " + " + capitalized(label))
                        continue
                    }
                    var quantity = BigDecimal.ONE
                    val q = quantityPattern.find(label) ?: leadingQuantityPattern.find(label)
                    q?.groupValues?.get(1)?.toIntOrNull()?.let { value ->
                        quantity = BigDecimal(value)
                        label = label.substring(q.range.last + 1)
                    }
                    items += ReceiptScanResult.Item(name = capitalized(label), quantity = quantity, amountMinor = amount, confidence = 0.5)
                    lastWasItem = true
                }
            }
        }

        val tax = taxTotal ?: taxLines
        val itemsSum = items.sumOf { it.amountMinor }
        var total = totals.maxOrNull()
        if (subtotal == null && totals.size > 1 && itemsSum in totals && total != null && total > itemsSum) subtotal = itemsSum
        val sub = subtotal; val grand = total
        if (sub != null && grand != null && sub > grand && discount == 0L) { subtotal = grand; total = sub }
        val reconciles = (subtotal ?: itemsSum) == itemsSum && (total?.let { it == (subtotal ?: itemsSum) + tax + fee + tip - discount } ?: false)
        val result = ReceiptScanResult(merchant, currency, items, subtotal, tax, fee, tip, discount, total,
            if (items.isEmpty()) 0.2 else if (reconciles) 0.65 else 0.4, ReceiptScanResult.Source.ON_DEVICE)
        return reconcileTax(result)
    }

    /** When the printed subtotal matches the items and a total exists, tax is exactly total − subtotal − fees − tip + discount. */
    fun reconcileTax(result: ReceiptScanResult): ReceiptScanResult {
        val total = result.totalMinor ?: return result
        val subtotal = result.subtotalMinor ?: return result
        if (result.items.sumOf { it.amountMinor } != subtotal) return result
        val implied = total - subtotal - result.serviceFeeMinor - result.tipMinor + result.discountMinor
        if (implied < 0 || implied == result.taxMinor || implied > subtotal / 2) return result
        return result.copy(taxMinor = implied)
    }
}
