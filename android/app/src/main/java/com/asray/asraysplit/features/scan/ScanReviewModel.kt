package com.asray.asraysplit.features.scan

import com.asray.asraysplit.core.domain.ItemizedSplit
import com.asray.asraysplit.core.domain.ReceiptDiscrepancy
import com.asray.asraysplit.core.domain.ReceiptReconciler
import com.asray.asraysplit.core.domain.ReceiptTotals
import com.asray.asraysplit.core.domain.SplitError
import com.asray.asraysplit.core.domain.SplitMethod
import com.asray.asraysplit.core.domain.sortKey
import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.ExpenseItem
import com.asray.asraysplit.core.model.ExpensePayload
import com.asray.asraysplit.core.model.ItemAssignee
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.money.CurrencyCode
import com.asray.asraysplit.core.money.Money
import com.asray.asraysplit.core.support.AppError
import java.math.BigDecimal
import java.math.RoundingMode
import java.time.Instant
import java.util.UUID

/**
 * Editable receipt review (port of iOS `ScanReviewModel`): items, per-person assignment with weights, extras and
 * reconciliation. Converts the reviewed receipt into an itemized expense payload. OCR output only pre-fills this.
 */
class ScanReviewModel(val trip: Trip, result: ReceiptScanResult, var receiptId: UUID?, me: ParticipantID?) {
    data class Line(
        val id: UUID = UUID.randomUUID(),
        val name: String,
        val quantity: BigDecimal = BigDecimal.ONE,
        val amountMinor: Long?,
        val assignees: Map<ParticipantID, BigDecimal> = emptyMap(),
        val confidence: Double = 1.0,
    ) { val isLowConfidence get() = confidence < 0.6 }

    var merchant = result.merchant ?: ""
    var spentAt: Instant = Instant.now()
    var currency: CurrencyCode = result.currency ?: trip.baseCurrency
    var exchangeRate: BigDecimal? = null
    var category = ExpenseCategory.FOOD
    var payerId: ParticipantID? = me ?: trip.activeParticipants.firstOrNull()?.id
    val lines = result.items.map { Line(it.id, it.name, it.quantity, it.amountMinor, confidence = it.confidence) }.toMutableList()
    var subtotalMinor: Long? = result.subtotalMinor
    var taxMinor: Long? = result.taxMinor.takeIf { it != 0L }
    var serviceFeeMinor: Long? = result.serviceFeeMinor.takeIf { it != 0L }
    var tipMinor: Long? = result.tipMinor.takeIf { it != 0L }
    var discountMinor: Long? = result.discountMinor.takeIf { it != 0L }
    var declaredTotalMinor: Long? = result.totalMinor
    val source = result.source
    val overallConfidence = result.confidence
    var acceptDiscrepancy = false

    val shortfallMinor: Long? get() = declaredTotalMinor?.takeIf { it > computedTotal && lines.isNotEmpty() }?.let { it - computedTotal }
    fun addShortfallAsTax() { shortfallMinor?.let { taxMinor = (taxMinor ?: 0) + it } }
    fun addShortfallAsTip() { shortfallMinor?.let { tipMinor = (tipMinor ?: 0) + it } }
    fun taxAmount(percent: BigDecimal): Long = BigDecimal(itemsSum).multiply(percent).divide(BigDecimal(100), 0, RoundingMode.HALF_UP).toLong()
    fun applyTax(percent: BigDecimal) { taxMinor = taxAmount(percent) }

    private fun everyone() = trip.activeParticipants.associate { it.id to BigDecimal.ONE }
    fun assignEveryoneToAll() { lines.indices.forEach { lines[it] = lines[it].copy(assignees = everyone()) } }
    fun assignAll(lineId: UUID) { val i = lines.indexOfFirst { it.id == lineId }; if (i >= 0) lines[i] = lines[i].copy(assignees = everyone()) }
    fun toggle(participant: ParticipantID, lineId: UUID) {
        val i = lines.indexOfFirst { it.id == lineId }.takeIf { it >= 0 } ?: return
        val a = lines[i].assignees
        lines[i] = lines[i].copy(assignees = if (participant in a) a - participant else a + (participant to BigDecimal.ONE))
    }
    fun assignUnassigned(participant: ParticipantID) { lines.indices.forEach { if (lines[it].assignees.isEmpty()) lines[it] = lines[it].copy(assignees = mapOf(participant to BigDecimal.ONE)) } }

    val itemsSum get() = lines.sumOf { it.amountMinor ?: 0L }
    val extras get() = (taxMinor ?: 0) + (serviceFeeMinor ?: 0) + (tipMinor ?: 0) - (discountMinor ?: 0)
    val computedTotal get() = itemsSum + extras
    val totals get() = ReceiptTotals(lines.map { it.amountMinor ?: 0L }, subtotalMinor, taxMinor ?: 0, serviceFeeMinor ?: 0, tipMinor ?: 0, discountMinor ?: 0, declaredTotalMinor)
    val discrepancies get() = ReceiptReconciler.discrepancies(totals)
    val unassignedLines get() = lines.filter { (it.amountMinor ?: 0L) != 0L && it.assignees.values.none { w -> w.signum() > 0 } }
    val needsRate get() = currency != trip.baseCurrency

    val split get() = ItemizedSplit(lines.map { ItemizedSplit.Item(it.id, it.amountMinor ?: 0, it.assignees) }, taxMinor ?: 0, serviceFeeMinor ?: 0, tipMinor ?: 0, discountMinor ?: 0)
    val perPerson: Map<ParticipantID, Long> get() = runCatching { split.allocate() }.getOrDefault(emptyMap())

    val blockingIssue: String?
        get() {
            if (lines.isEmpty()) return "Add at least one item."
            if (lines.any { it.amountMinor == null }) return "Every item needs a price."
            if (unassignedLines.isNotEmpty()) return "Assign ${unassignedLines.size} item(s) to someone."
            if (computedTotal == 0L) return "The total can’t be zero."
            if (listOf(taxMinor, serviceFeeMinor, tipMinor, discountMinor).any { (it ?: 0) < 0 }) return ReceiptDiscrepancy.NegativeComponent.message
            if (payerId == null) return "Choose who paid."
            if (needsRate && (exchangeRate?.signum() ?: 0) <= 0) return "Add an exchange rate to ${trip.baseCurrency.rawValue}."
            if (discrepancies.isNotEmpty() && !acceptDiscrepancy) return "Fix the totals or confirm the difference."
            return try { split.allocate(); null } catch (e: SplitError) { e.userMessage } catch (e: Exception) { e.message }
        }

    fun makePayload(): ExpensePayload {
        blockingIssue?.let { throw AppError.Validation("receipt_review", it) }
        val payer = payerId ?: throw AppError.Validation("payer_required", null)
        val shares = split.allocate()
        val total = computedTotal
        val items = lines.map { line ->
            ExpenseItem(line.id, line.name.ifBlank { "Item" }, line.quantity, line.amountMinor ?: 0,
                line.assignees.filter { it.value.signum() > 0 }.toList().sortedBy { it.first.sortKey }.map { ItemAssignee(it.first, it.second) })
        }
        val title = merchant.trim().ifEmpty { "Receipt" }.take(120)
        val notes = if (discrepancies.isNotEmpty()) declaredTotalMinor?.let { "Printed total ${Money(it, currency).formatted()} differs from items; saved as reviewed." } else null
        return ExpensePayload(
            title = title, merchant = merchant.ifBlank { null }, notes = notes, category = category, paymentMethod = PaymentMethod.CARD,
            spentAt = spentAt, splitMethod = SplitMethod.ITEMIZED, amountMinor = total, currency = currency,
            exchangeRate = if (needsRate) exchangeRate else null, rateProvider = if (needsRate) "manual" else null, rateDate = if (needsRate) spentAt else null,
            payments = listOf(ExpensePayload.Share(payer, total)),
            allocations = shares.toList().sortedBy { it.first.sortKey }.map { ExpensePayload.Share(it.first, it.second) },
            items = items, taxMinor = taxMinor, serviceFeeMinor = serviceFeeMinor, tipMinor = tipMinor, discountMinor = discountMinor,
            tags = if (source == ReceiptScanResult.Source.AI) listOf("receipt", "scanned") else listOf("receipt"), receiptIds = listOfNotNull(receiptId),
        )
    }
}
