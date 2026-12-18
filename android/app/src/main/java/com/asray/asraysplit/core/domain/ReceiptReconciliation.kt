package com.asray.asraysplit.core.domain

/** Checks that a receipt's parts add up exactly before it can become an expense. */
data class ReceiptTotals(
    val itemsMinor: List<Long>,
    val subtotalMinor: Long? = null,
    val taxMinor: Long = 0,
    val serviceFeeMinor: Long = 0,
    val tipMinor: Long = 0,
    val discountMinor: Long = 0,
    val declaredTotalMinor: Long? = null,
) {
    val itemsSum: Long get() = itemsMinor.sum()
    val computedTotal: Long get() = (subtotalMinor ?: itemsSum) + taxMinor + serviceFeeMinor + tipMinor - discountMinor
}

sealed class ReceiptDiscrepancy {
    data class ItemsDoNotMatchSubtotal(val itemsSum: Long, val subtotal: Long) : ReceiptDiscrepancy()
    data class TotalMismatch(val computed: Long, val declared: Long) : ReceiptDiscrepancy()
    data object NegativeComponent : ReceiptDiscrepancy()
    data object Empty : ReceiptDiscrepancy()

    val message: String
        get() = when (this) {
            is ItemsDoNotMatchSubtotal -> "Items don’t add up to the subtotal."
            is TotalMismatch -> "Subtotal, tax, tip and discounts don’t match the receipt total."
            NegativeComponent -> "Tax, tip, fees and discounts can’t be negative."
            Empty -> "Add at least one item."
        }
}

object ReceiptReconciler {
    fun discrepancies(totals: ReceiptTotals): List<ReceiptDiscrepancy> {
        val issues = ArrayList<ReceiptDiscrepancy>()
        if (totals.itemsMinor.isEmpty()) issues += ReceiptDiscrepancy.Empty
        if (listOf(totals.taxMinor, totals.serviceFeeMinor, totals.tipMinor, totals.discountMinor).any { it < 0 }) issues += ReceiptDiscrepancy.NegativeComponent
        totals.subtotalMinor?.let { if (it != totals.itemsSum) issues += ReceiptDiscrepancy.ItemsDoNotMatchSubtotal(totals.itemsSum, it) }
        totals.declaredTotalMinor?.let { if (it != totals.computedTotal) issues += ReceiptDiscrepancy.TotalMismatch(totals.computedTotal, it) }
        return issues
    }

    fun isReconciled(totals: ReceiptTotals) = discrepancies(totals).isEmpty()
}
