package com.asray.asraysplit.data.local

import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.model.ActivityEvent
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseID
import com.asray.asraysplit.core.model.ServerBalance
import com.asray.asraysplit.core.model.Settlement
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.TripSummary
import com.asray.asraysplit.data.sync.OutboxCoalescer
import com.asray.asraysplit.data.sync.OutboxOperation
import com.asray.asraysplit.data.sync.SyncState
import kotlinx.coroutines.sync.withLock
import java.time.Instant
import java.util.UUID

data class CachedTrip(
    val trip: Trip,
    val serverBalances: List<ServerBalance>? = null,
    val suggestions: List<SuggestedTransfer>? = null,
    val summary: TripSummary? = null,
    val refreshedAt: Instant? = null,
)

data class CachedExpense(val expense: Expense, val syncState: SyncState)
data class CachedSettlement(val settlement: Settlement, val syncState: SyncState)

/**
 * Offline cache (never a second source of truth). Mirrors iOS `LocalStore`: canonical server rows are applied
 * except where an outbox operation is still waiting, so unsynced local edits are never overwritten by a refresh.
 */
interface LocalStore {
    suspend fun trips(): List<CachedTrip>
    suspend fun saveTrips(trips: List<Trip>, replacingAll: Boolean)
    suspend fun saveTrip(trip: Trip)
    suspend fun saveDerived(tripId: TripID, balances: List<ServerBalance>?, suggestions: List<SuggestedTransfer>?, summary: TripSummary?, refreshedAt: Instant)
    suspend fun removeTrip(id: TripID)

    suspend fun expenseCursor(tripId: TripID): Pair<Instant?, UUID?>
    suspend fun setExpenseCursor(tripId: TripID, date: Instant?, id: UUID?)

    /** Live (non-tombstone) expenses, newest first unless [includeDeleted]. */
    suspend fun expenses(tripId: TripID, includeDeleted: Boolean = false): List<CachedExpense>
    suspend fun expense(id: ExpenseID): CachedExpense?
    suspend fun saveExpense(expense: Expense, state: SyncState)
    suspend fun deleteExpenseRecord(id: ExpenseID)
    suspend fun setExpenseState(id: ExpenseID, state: SyncState)
    suspend fun applyCanonicalExpenses(expenses: List<Expense>)

    suspend fun settlements(tripId: TripID, includeDeleted: Boolean = false): List<CachedSettlement>
    suspend fun saveSettlement(settlement: Settlement, state: SyncState)
    suspend fun deleteSettlementRecord(id: UUID)
    suspend fun setSettlementState(id: UUID, state: SyncState)
    suspend fun applyCanonicalSettlements(settlements: List<Settlement>, tripId: TripID)

    suspend fun activity(tripId: TripID, limit: Int = 100): List<ActivityEvent>
    suspend fun saveActivity(events: List<ActivityEvent>)

    suspend fun operations(): List<OutboxOperation>
    suspend fun operation(forEntity: UUID): OutboxOperation?
    suspend fun enqueue(operation: OutboxOperation): OutboxCoalescer.Resolution
    suspend fun updateOperation(operation: OutboxOperation)
    suspend fun removeOperation(id: UUID)
    suspend fun unsyncedOperationCount(): Int

    suspend fun value(key: String): String?
    suspend fun setValue(key: String, value: String?)
    suspend fun wipe()
}

/** Thread-safe in-memory implementation used by tests and previews. */
class MemoryLocalStore : LocalStore {
    private val lock = kotlinx.coroutines.sync.Mutex()
    private val trips = linkedMapOf<TripID, CachedTrip>()
    private val expenses = linkedMapOf<ExpenseID, CachedExpense>()
    private val settlements = linkedMapOf<UUID, CachedSettlement>()
    private val activity = linkedMapOf<Long, ActivityEvent>()
    private val ops = mutableListOf<OutboxOperation>()
    private val kv = mutableMapOf<String, String>()
    private val cursors = mutableMapOf<TripID, Pair<Instant?, UUID?>>()

    private suspend fun <T> l(block: () -> T): T = lock.withLock { block() }

    override suspend fun trips() = l { trips.values.toList() }
    override suspend fun saveTrips(trips: List<Trip>, replacingAll: Boolean) = l {
        if (replacingAll) this.trips.keys.retainAll(trips.map { it.id }.toSet())
        trips.forEach { t -> this.trips[t.id] = (this.trips[t.id] ?: CachedTrip(t)).copy(trip = t) }
    }
    override suspend fun saveTrip(trip: Trip) = saveTrips(listOf(trip), false)
    override suspend fun saveDerived(tripId: TripID, balances: List<ServerBalance>?, suggestions: List<SuggestedTransfer>?, summary: TripSummary?, refreshedAt: Instant) = l {
        trips[tripId]?.let { trips[tripId] = it.copy(serverBalances = balances, suggestions = suggestions, summary = summary, refreshedAt = refreshedAt) }; Unit
    }
    override suspend fun removeTrip(id: TripID) = l {
        trips.remove(id)
        val pending = ops.map { it.entityId }.toSet()
        expenses.values.removeAll { it.expense.tripId == id && it.expense.id !in pending }
        settlements.values.removeAll { it.settlement.tripId == id && it.settlement.id !in pending }
        activity.values.removeAll { it.tripId == id }
        cursors.remove(id); Unit
    }
    override suspend fun expenseCursor(tripId: TripID) = l { cursors[tripId] ?: (null to null) }
    override suspend fun setExpenseCursor(tripId: TripID, date: Instant?, id: UUID?) = l { cursors[tripId] = date to id }
    override suspend fun expenses(tripId: TripID, includeDeleted: Boolean) = l {
        expenses.values.filter { it.expense.tripId == tripId && (includeDeleted || !it.expense.isDeleted) }.sortedByDescending { it.expense.spentAt }
    }
    override suspend fun expense(id: ExpenseID) = l { expenses[id] }
    override suspend fun saveExpense(expense: Expense, state: SyncState) = l { expenses[expense.id] = CachedExpense(expense, state) }
    override suspend fun deleteExpenseRecord(id: ExpenseID) = l { expenses.remove(id); Unit }
    override suspend fun setExpenseState(id: ExpenseID, state: SyncState) = l { expenses[id]?.let { expenses[id] = it.copy(syncState = state) }; Unit }
    override suspend fun applyCanonicalExpenses(expenses: List<Expense>) = l {
        val pending = ops.map { it.entityId }.toSet()
        expenses.filter { it.id !in pending }.forEach { this.expenses[it.id] = CachedExpense(it, SyncState.SYNCED) }
    }
    override suspend fun settlements(tripId: TripID, includeDeleted: Boolean) = l {
        settlements.values.filter { it.settlement.tripId == tripId && (includeDeleted || !it.settlement.isDeleted) }.sortedByDescending { it.settlement.settledAt }
    }
    override suspend fun saveSettlement(settlement: Settlement, state: SyncState) = l { settlements[settlement.id] = CachedSettlement(settlement, state) }
    override suspend fun deleteSettlementRecord(id: UUID) = l { settlements.remove(id); Unit }
    override suspend fun setSettlementState(id: UUID, state: SyncState) = l { settlements[id]?.let { settlements[id] = it.copy(syncState = state) }; Unit }
    override suspend fun applyCanonicalSettlements(settlements: List<Settlement>, tripId: TripID) = l {
        val pending = ops.map { it.entityId }.toSet()
        val ids = settlements.map { it.id }.toSet()
        this.settlements.values.removeAll { it.settlement.tripId == tripId && it.settlement.id !in ids && it.settlement.id !in pending }
        settlements.filter { it.id !in pending }.forEach { this.settlements[it.id] = CachedSettlement(it, SyncState.SYNCED) }
    }
    override suspend fun activity(tripId: TripID, limit: Int) = l { activity.values.filter { it.tripId == tripId }.sortedByDescending { it.id }.take(limit) }
    override suspend fun saveActivity(events: List<ActivityEvent>) = l { events.forEach { activity[it.id] = it } }
    override suspend fun operations() = l { ops.sortedBy { it.createdAt }.toList() }
    override suspend fun operation(forEntity: UUID) = l { ops.lastOrNull { it.entityId == forEntity } }
    override suspend fun enqueue(operation: OutboxOperation) = l {
        val existing = ops.filter { it.entityId == operation.entityId }.maxByOrNull { it.createdAt }
        val resolution = OutboxCoalescer.merge(existing, operation)
        when (resolution) {
            is OutboxCoalescer.Resolution.Append -> ops += resolution.operation
            is OutboxCoalescer.Resolution.Replace -> ops.replaceAll { if (it.id == resolution.existingId) resolution.with.copy(id = it.id, createdAt = it.createdAt) else it }
            is OutboxCoalescer.Resolution.Cancel -> ops.removeAll { it.id == resolution.existingId }
        }
        resolution
    }
    override suspend fun updateOperation(operation: OutboxOperation) = l { ops.replaceAll { if (it.id == operation.id) operation else it } }
    override suspend fun removeOperation(id: UUID) = l { ops.removeAll { it.id == id }; Unit }
    override suspend fun unsyncedOperationCount() = l { ops.size }
    override suspend fun value(key: String) = l { kv[key] }
    override suspend fun setValue(key: String, value: String?) = l { if (value == null) kv.remove(key) else kv[key] = value; Unit }
    override suspend fun wipe() = l { trips.clear(); expenses.clear(); settlements.clear(); activity.clear(); ops.clear(); kv.clear(); cursors.clear() }
}
