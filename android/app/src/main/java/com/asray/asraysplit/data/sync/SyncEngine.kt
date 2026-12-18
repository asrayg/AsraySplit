package com.asray.asraysplit.data.sync

import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.LedgerService
import com.asray.asraysplit.data.TripService
import com.asray.asraysplit.data.local.LocalStore
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.flowOf
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.time.Instant
import java.util.UUID

interface NetworkStatus {
    val isOnline: Boolean
    fun onlineChanges(): Flow<Boolean>
}

object AlwaysOnline : NetworkStatus {
    override val isOnline = true
    override fun onlineChanges(): Flow<Boolean> = flowOf(true)
}

data class SyncReport(
    var delivered: Int = 0,
    var failed: Int = 0,
    var conflicts: Int = 0,
    var deferred: Int = 0,
    val touchedTrips: MutableSet<TripID> = mutableSetOf(),
)

/**
 * Delivers queued mutations to the server and pulls canonical data back into the cache. Port of iOS `SyncEngine`.
 *
 * - The client generates IDs and idempotency keys before the local write; retries resend identical bytes.
 * - Transient failures back off exponentially and stop the drain (preserving order).
 * - Validation/permission failures are kept as FAILED for the user to retry or discard, never dropped.
 * - Revision conflicts are kept as CONFLICT until the user chooses theirs or mine.
 */
class SyncEngine(
    private val local: LocalStore,
    private val trips: TripService,
    private val ledger: LedgerService,
    private val network: NetworkStatus,
    private val now: () -> Instant = { Instant.now() },
) {
    private val drainLock = Mutex()
    private val refreshLocks = mutableMapOf<TripID, Mutex>()
    private val _changes = MutableSharedFlow<Set<TripID>>(extraBufferCapacity = 16)
    val changes: SharedFlow<Set<TripID>> = _changes

    suspend fun enqueue(operation: OutboxOperation) = local.enqueue(operation)

    /** Sends every due operation in order. Passes run one at a time, in call order. */
    suspend fun drain(force: Boolean = false): SyncReport = drainLock.withLock { performDrain(force) }

    private suspend fun performDrain(force: Boolean): SyncReport {
        val report = SyncReport()
        if (!network.isOnline) {
            report.deferred = local.unsyncedOperationCount()
            return report
        }
        for (operation in local.operations().filter { it.state == SyncState.PENDING }) {
            if (!force && operation.nextAttemptAt > now()) { report.deferred++; continue }
            try {
                deliver(operation)
                local.removeOperation(operation.id)
                report.delivered++
                report.touchedTrips += operation.tripId
            } catch (t: Throwable) {
                val error = t.asAppError
                if (error is AppError.Cancelled) throw t
                var updated = operation.copy(attempts = operation.attempts + 1, errorCode = error.errorCode, errorMessage = error.userMessage)
                if (error.isTransient) {
                    updated = updated.copy(nextAttemptAt = now().plusMillis((OutboxCoalescer.backoff(updated.attempts) * 1000).toLong()))
                    local.updateOperation(updated)
                    report.deferred++
                    break // Preserve ordering: later operations may depend on this one.
                }
                if (error is AppError.NotAuthenticated) { local.updateOperation(updated); break }
                updated = if (error.isRevisionConflict) {
                    report.conflicts++
                    updated.copy(state = SyncState.CONFLICT, serverRevision = (error as AppError.Conflict).currentRevision)
                } else {
                    report.failed++
                    updated.copy(state = SyncState.FAILED)
                }
                local.updateOperation(updated)
                markEntity(operation, updated.state)
                report.touchedTrips += operation.tripId
            }
        }
        for (trip in report.touchedTrips) runCatching { refresh(trip) }
        announce(report.touchedTrips)
        return report
    }

    private suspend fun deliver(op: OutboxOperation) {
        when (op.kind) {
            OutboxKind.CREATE_EXPENSE -> local.saveExpense(ledger.createExpense(op.tripId, op.payload.orEmpty()), SyncState.SYNCED)
            OutboxKind.UPDATE_EXPENSE -> local.saveExpense(ledger.updateExpense(op.entityId, op.expectedRevision ?: 0, op.payload.orEmpty()), SyncState.SYNCED)
            OutboxKind.DELETE_EXPENSE -> local.saveExpense(ledger.deleteExpense(op.entityId, op.expectedRevision ?: 0), SyncState.SYNCED)
            OutboxKind.RESTORE_EXPENSE -> local.saveExpense(ledger.restoreExpense(op.entityId, op.expectedRevision ?: 0), SyncState.SYNCED)
            OutboxKind.RECORD_SETTLEMENT -> local.saveSettlement(ledger.recordSettlement(op.tripId, op.payload.orEmpty()), SyncState.SYNCED)
            OutboxKind.DELETE_SETTLEMENT -> local.saveSettlement(ledger.deleteSettlement(op.entityId, op.expectedRevision ?: 0), SyncState.SYNCED)
        }
    }

    private suspend fun markEntity(op: OutboxOperation, state: SyncState) {
        if (op.kind.isExpense) local.setExpenseState(op.entityId, state) else local.setSettlementState(op.entityId, state)
    }

    private suspend fun announce(trips: Set<TripID>) { if (trips.isNotEmpty()) _changes.emit(trips.toSet()) }

    // User-driven failure / conflict resolution

    suspend fun retry(operationId: UUID) {
        val op = local.operations().firstOrNull { it.id == operationId } ?: return
        local.updateOperation(op.copy(state = SyncState.PENDING, nextAttemptAt = now()))
        markEntity(op, SyncState.PENDING)
        drain(force = true)
    }

    /** "Keep mine": resend the local version on top of the server's latest revision. */
    suspend fun overwriteWithLocal(operationId: UUID) {
        val op = local.operations().firstOrNull { it.id == operationId } ?: return
        val revision = op.serverRevision ?: return
        local.updateOperation(op.copy(expectedRevision = revision, state = SyncState.PENDING, nextAttemptAt = now()))
        markEntity(op, SyncState.PENDING)
        drain(force = true)
    }

    /** "Keep theirs" / discard: drop the local change and restore the canonical server version. */
    suspend fun discard(operationId: UUID) {
        val op = local.operations().firstOrNull { it.id == operationId } ?: return
        local.removeOperation(operationId)
        if (op.kind == OutboxKind.CREATE_EXPENSE) local.deleteExpenseRecord(op.entityId)
        if (op.kind == OutboxKind.RECORD_SETTLEMENT) local.deleteSettlementRecord(op.entityId)
        local.setExpenseCursor(op.tripId, null, null)
        runCatching { refresh(op.tripId) }
        announce(setOf(op.tripId))
    }

    // Canonical refresh

    suspend fun refreshAll() {
        val remote = trips.fetchTrips()
        local.saveTrips(remote, replacingAll = true)
        for (trip in remote) runCatching { refresh(trip.id, includeTrip = false) }
        announce(remote.map { it.id }.toSet())
    }

    /** Refreshes are serialized per trip so a request arriving mid-refresh runs after it (never dropped). */
    suspend fun refresh(tripId: TripID, includeTrip: Boolean = true) {
        val lock = synchronized(refreshLocks) { refreshLocks.getOrPut(tripId) { Mutex() } }
        lock.withLock { refreshOnce(tripId, includeTrip) }
    }

    private suspend fun refreshOnce(tripId: TripID, includeTrip: Boolean) {
        try {
            if (includeTrip) local.saveTrip(trips.fetchTrip(tripId))
            var (cursor, cursorId) = local.expenseCursor(tripId)
            if (cursor != null) { cursor = cursor.minusSeconds(CURSOR_OVERLAP_SECONDS); cursorId = null }
            var latest: Pair<Instant, UUID>? = null
            while (true) {
                val page = ledger.fetchExpenses(tripId, cursor, cursorId, PAGE_SIZE)
                local.applyCanonicalExpenses(page.expenses)
                page.expenses.lastOrNull()?.let { last -> last.updatedAt?.let { stamp -> latest = stamp to last.id; cursor = stamp; cursorId = last.id } }
                if (!page.hasMore) break
            }
            latest?.let { local.setExpenseCursor(tripId, it.first, it.second) }
            local.applyCanonicalSettlements(ledger.fetchSettlements(tripId), tripId)
            coroutineScope {
                val balances = async { ledger.fetchBalances(tripId) }
                val suggestions = async { ledger.fetchSuggestedSettlements(tripId) }
                val summary = async { ledger.fetchSummary(tripId) }
                val activity = async { ledger.fetchActivity(tripId, null, 50) }
                local.saveDerived(tripId, balances.await(), suggestions.await(), summary.await(), now())
                local.saveActivity(activity.await())
            }
        } catch (t: Throwable) {
            val error = t.asAppError
            if (error is AppError.NotFound || (error is AppError.NotAuthorized && error.code == "not_trip_member")) {
                // Access revoked or trip deleted: remove local copies immediately.
                local.removeTrip(tripId)
                announce(setOf(tripId))
            }
            throw error
        }
    }

    companion object {
        /** Re-fetch overlap to tolerate transactions that commit with slightly older `updated_at` values. */
        const val CURSOR_OVERLAP_SECONDS = 120L
        const val PAGE_SIZE = 500
    }
}
