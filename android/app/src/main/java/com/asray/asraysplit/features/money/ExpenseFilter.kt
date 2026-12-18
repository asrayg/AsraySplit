package com.asray.asraysplit.features.money

import com.asray.asraysplit.core.model.ExpenseCategory
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.PaymentMethod
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.data.local.CachedExpense
import com.asray.asraysplit.data.sync.SyncState
import java.time.Instant

/** Search and filter criteria for a trip's expenses (iOS `ExpenseFilter`). Pure and unit tested. */
data class ExpenseFilter(
    val query: String = "",
    val payer: ParticipantID? = null,
    val participant: ParticipantID? = null,
    val category: ExpenseCategory? = null,
    val paymentMethod: PaymentMethod? = null,
    val tag: String? = null,
    val hasReceipt: Boolean? = null,
    val onlyUnsynced: Boolean = false,
    val from: Instant? = null,
    val to: Instant? = null,
    val minBaseMinor: Long? = null,
    val maxBaseMinor: Long? = null,
) {
    val isActive get() = this != ExpenseFilter()
    val activeCount: Int
        get() = listOf(payer != null, participant != null, category != null, paymentMethod != null, tag != null, hasReceipt != null, onlyUnsynced,
            from != null || to != null, minBaseMinor != null || maxBaseMinor != null).count { it }

    fun matches(cached: CachedExpense, trip: Trip?): Boolean {
        val e = cached.expense
        if (query.isNotEmpty() && !e.matches(query, trip)) return false
        if (payer != null && payer !in e.payerIds) return false
        if (participant != null && e.allocations.none { it.participantId == participant && it.amountMinor != 0L }) return false
        if (category != null && e.category != category) return false
        if (paymentMethod != null && e.paymentMethod != paymentMethod) return false
        if (tag != null && tag !in e.tags) return false
        if (hasReceipt != null && e.receiptIds.isEmpty() == hasReceipt) return false
        if (onlyUnsynced && cached.syncState == SyncState.SYNCED) return false
        if (from != null && e.spentAt < from) return false
        if (to != null && e.spentAt > to) return false
        if (minBaseMinor != null && e.baseMinor < minBaseMinor) return false
        if (maxBaseMinor != null && e.baseMinor > maxBaseMinor) return false
        return true
    }
}
