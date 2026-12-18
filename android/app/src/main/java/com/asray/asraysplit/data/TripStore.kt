package com.asray.asraysplit.data

import com.asray.asraysplit.core.domain.Ledger
import com.asray.asraysplit.core.domain.ParticipantBalance
import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.domain.sortKey
import com.asray.asraysplit.core.model.ActivityEvent
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseID
import com.asray.asraysplit.core.model.ExpensePayload
import com.asray.asraysplit.core.model.Participant
import com.asray.asraysplit.core.model.ParticipantID
import com.asray.asraysplit.core.model.Settlement
import com.asray.asraysplit.core.model.SettlementPayload
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripDraft
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.TripMember
import com.asray.asraysplit.core.model.TripRole
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.local.CachedExpense
import com.asray.asraysplit.data.local.CachedSettlement
import com.asray.asraysplit.data.local.CachedTrip
import com.asray.asraysplit.data.local.LocalStore
import com.asray.asraysplit.data.sync.NetworkStatus
import com.asray.asraysplit.data.sync.OutboxCoalescer
import com.asray.asraysplit.data.sync.OutboxKind
import com.asray.asraysplit.data.sync.OutboxOperation
import com.asray.asraysplit.data.sync.SyncEngine
import com.asray.asraysplit.data.sync.SyncState
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import java.time.Instant
import java.util.UUID

data class BalanceSnapshot(
    val balances: List<ParticipantBalance>,
    val suggestions: List<SuggestedTransfer>,
    /** True when the numbers include local changes the server hasn't confirmed yet. */
    val isProjected: Boolean,
) {
    fun net(participant: ParticipantID?): Long = balances.firstOrNull { it.participantId == participant }?.netMinor ?: 0

    companion object { val EMPTY = BalanceSnapshot(emptyList(), emptyList(), false) }
}

/**
 * App-wide, observable view of cached trips and sync status (iOS `TripStore`). Features read from here and call
 * its mutation methods; it performs optimistic local writes, queues outbox operations and triggers sync.
 * [version] bumps on every change so screens know to reload.
 */
class TripStore(
    val local: LocalStore,
    val sync: SyncEngine,
    val backend: Backend,
    private val network: NetworkStatus,
    private val scope: CoroutineScope,
    private val now: () -> Instant = { Instant.now() },
) {
    data class State(
        val trips: List<CachedTrip> = emptyList(),
        val operations: List<OutboxOperation> = emptyList(),
        val isOnline: Boolean = true,
        val isRefreshing: Boolean = false,
        val lastSyncError: AppError? = null,
        val version: Int = 0,
        val loaded: Boolean = false,
    ) {
        fun trip(id: TripID?): Trip? = trips.firstOrNull { it.trip.id == id }?.trip
        fun cachedTrip(id: TripID?): CachedTrip? = trips.firstOrNull { it.trip.id == id }
        val activeTrips get() = trips.map { it.trip }.filter { !it.isArchived }
        val archivedTrips get() = trips.map { it.trip }.filter { it.isArchived }
        fun operations(tripId: TripID) = operations.filter { it.tripId == tripId }
        fun operation(entityId: UUID) = operations.firstOrNull { it.entityId == entityId }
        val problemOperations get() = operations.filter { it.state == SyncState.FAILED || it.state == SyncState.CONFLICT }
    }

    private val _state = MutableStateFlow(State(isOnline = network.isOnline))
    val state: StateFlow<State> = _state.asStateFlow()
    var currentUserId: UserID? = null
    var drainsAfterWrites = true
    private val realtimeJobs = mutableMapOf<TripID, Job>()
    private val lastDriftRefresh = mutableMapOf<TripID, Instant>()
    private val jobs = mutableListOf<Job>()

    fun start() {
        jobs += scope.launch {
            network.onlineChanges().collect { online ->
                _state.value = _state.value.copy(isOnline = online)
                if (online) syncNow()
            }
        }
        jobs += scope.launch { sync.changes.collect { reload() } }
        scope.launch { reload(); syncNow() }
    }

    fun stop() {
        jobs.forEach { it.cancel() }; jobs.clear()
        realtimeJobs.values.forEach { it.cancel() }; realtimeJobs.clear()
    }

    suspend fun reload() {
        val trips = local.trips()
        _state.value = _state.value.copy(trips = trips, operations = local.operations(), version = _state.value.version + 1, loaded = true)
        updateRealtimeSubscriptions()
    }

    suspend fun syncNow() {
        _state.value = _state.value.copy(isRefreshing = true)
        try {
            sync.drain()
            sync.refreshAll()
            _state.value = _state.value.copy(lastSyncError = null)
        } catch (t: Throwable) {
            val error = t.asAppError
            if (error !is AppError.Cancelled) _state.value = _state.value.copy(lastSyncError = error)
        } finally {
            _state.value = _state.value.copy(isRefreshing = false)
            reload()
        }
    }

    suspend fun refresh(tripId: TripID) {
        runCatching { sync.drain(); sync.refresh(tripId) }.onFailure { t ->
            val error = t.asAppError
            if (error !is AppError.Cancelled) _state.value = _state.value.copy(lastSyncError = error)
        }
        reload()
    }

    private fun updateRealtimeSubscriptions() {
        val ids = _state.value.trips.map { it.trip.id }.toSet()
        (realtimeJobs.keys - ids).forEach { realtimeJobs.remove(it)?.cancel() }
        (ids - realtimeJobs.keys).forEach { id ->
            realtimeJobs[id] = scope.launch {
                runCatching { backend.realtime.changes(id).collect { refresh(id) } }
            }
        }
    }

    fun me(trip: Trip): Participant? = trip.participantForUser(currentUserId)

    suspend fun expenses(tripId: TripID): List<CachedExpense> = local.expenses(tripId)
    suspend fun expense(id: ExpenseID): CachedExpense? = local.expense(id)
    suspend fun settlements(tripId: TripID): List<CachedSettlement> = local.settlements(tripId)
    suspend fun activity(tripId: TripID): List<ActivityEvent> = local.activity(tripId)

    suspend fun directDebts(trip: Trip): List<SuggestedTransfer> =
        Ledger.directDebts(local.expenses(trip.id).map { it.expense.ledgerFact }, local.settlements(trip.id).map { it.settlement.ledgerFact })

    /**
     * Server-authoritative balances when fully synced; otherwise a deterministic local projection (same algorithm
     * and rounding as the server) labelled as unconfirmed.
     */
    suspend fun balances(trip: Trip): BalanceSnapshot {
        val cached = _state.value.cachedTrip(trip.id)
        val hasPending = _state.value.operations(trip.id).isNotEmpty()
        val projected = runCatching {
            Ledger.balances(trip.participants.map { it.id }, local.expenses(trip.id).map { it.expense.ledgerFact }, local.settlements(trip.id).map { it.settlement.ledgerFact })
        }.getOrDefault(emptyList())
        val server = cached?.serverBalances
        if (!hasPending && server != null) {
            val serverBalances = server.map { it.participantBalance }.sortedBy { it.participantId.sortKey }
            if (serverBalances.map { it.netMinor } != projected.map { it.netMinor }) {
                // Cache drifted from the server (e.g. a missed realtime event). Trust the server and resync, throttled.
                val last = lastDriftRefresh[trip.id] ?: Instant.EPOCH
                if (java.time.Duration.between(last, now()).seconds > 30) {
                    lastDriftRefresh[trip.id] = now()
                    scope.launch { local.setExpenseCursor(trip.id, null, null); refresh(trip.id) }
                }
            }
            return BalanceSnapshot(serverBalances, cached.suggestions ?: Ledger.simplify(serverBalances), false)
        }
        return BalanceSnapshot(projected, Ledger.simplify(projected), hasPending)
    }

    // Trip mutations (online)

    suspend fun createTrip(draft: TripDraft): Trip {
        val trip = backend.trips.createTrip(draft)
        local.saveTrip(trip); reload()
        scope.launch { refresh(trip.id) }
        return trip
    }

    suspend fun updateTrip(draft: TripDraft, expectedRevision: Int) = apply(backend.trips.updateTrip(draft, expectedRevision))
    suspend fun setTripIcon(tripId: TripID, jpeg: ByteArray?): Trip = backend.trips.setTripIcon(tripId, jpeg).also { apply(it) }
    suspend fun setTripAppIcon(tripId: TripID, icon: String?): Trip = backend.trips.setTripAppIcon(tripId, icon).also { apply(it) }
    suspend fun setArchived(trip: Trip, archived: Boolean) = apply(backend.trips.setArchived(trip.id, archived))
    suspend fun deleteTrip(trip: Trip) { backend.trips.deleteTrip(trip.id); local.removeTrip(trip.id); reload() }
    suspend fun leaveTrip(trip: Trip, acknowledgeUnsettled: Boolean) { backend.trips.leaveTrip(trip.id, acknowledgeUnsettled); local.removeTrip(trip.id); reload() }
    suspend fun addParticipant(trip: Trip, name: String) = apply(backend.trips.addParticipant(trip.id, UUID.randomUUID(), name))
    suspend fun renameParticipant(participant: Participant, name: String) = apply(backend.trips.renameParticipant(participant.id, name))
    suspend fun setRole(role: TripRole, member: TripMember, trip: Trip) = apply(backend.trips.setMemberRole(trip.id, member.userId, role))
    suspend fun removeMember(member: TripMember, trip: Trip) = apply(backend.trips.removeMember(trip.id, member.userId))
    suspend fun transferOwnership(trip: Trip, member: TripMember) = apply(backend.trips.transferOwnership(trip.id, member.userId))

    suspend fun acceptInvite(secret: String, claim: ParticipantID?): Trip {
        val trip = backend.trips.acceptInvite(secret, claim)
        local.saveTrip(trip)
        refresh(trip.id)
        return trip
    }

    private suspend fun apply(trip: Trip) { local.saveTrip(trip); reload() }

    // Ledger mutations (offline-first)

    /** Saves a new or edited expense locally, queues it, and attempts delivery. */
    suspend fun saveExpense(payload: ExpensePayload, trip: Trip, editing: Expense? = null) {
        payload.validate(trip.baseCurrency, trip.participants.map { it.id }.toSet())
        if (trip.isArchived) throw AppError.Conflict("trip_archived", null)
        val body = JsonCoding.json.encodeToString(ExpensePayload.serializer(), payload)
        val optimistic = payload.optimisticExpense(trip.id, trip.baseCurrency, editing?.let { it.revision + 1 } ?: 1, editing?.createdBy ?: currentUserId, now())
            .copy(createdAt = editing?.createdAt ?: now())
        val op = OutboxOperation(tripId = trip.id, entityId = payload.id, kind = if (editing == null) OutboxKind.CREATE_EXPENSE else OutboxKind.UPDATE_EXPENSE,
            payload = body, expectedRevision = editing?.revision, createdAt = now(), nextAttemptAt = now())
        local.saveExpense(optimistic, SyncState.PENDING)
        sync.enqueue(op)
        afterLocalWrite()
    }

    suspend fun deleteExpense(expense: Expense) {
        val op = OutboxOperation(tripId = expense.tripId, entityId = expense.id, kind = OutboxKind.DELETE_EXPENSE, payload = null,
            expectedRevision = expense.revision, createdAt = now(), nextAttemptAt = now())
        when (sync.enqueue(op)) {
            is OutboxCoalescer.Resolution.Cancel -> local.deleteExpenseRecord(expense.id) // Never reached the server.
            else -> local.saveExpense(expense.copy(deletedAt = now(), revision = expense.revision + 1), SyncState.PENDING)
        }
        afterLocalWrite()
    }

    suspend fun restoreExpense(expense: Expense) {
        val op = OutboxOperation(tripId = expense.tripId, entityId = expense.id, kind = OutboxKind.RESTORE_EXPENSE, payload = null,
            expectedRevision = expense.revision, createdAt = now(), nextAttemptAt = now())
        val resolution = sync.enqueue(op)
        var restored = expense.copy(deletedAt = null, revision = expense.revision + 1)
        if (resolution is OutboxCoalescer.Resolution.Cancel) restored = restored.copy(revision = restored.revision - 2)
        val waiting = local.operation(expense.id) != null
        local.saveExpense(restored, if (waiting || resolution !is OutboxCoalescer.Resolution.Cancel) SyncState.PENDING else SyncState.SYNCED)
        afterLocalWrite()
    }

    suspend fun recordSettlement(payload: SettlementPayload, trip: Trip) {
        if (payload.amountMinor <= 0) throw AppError.Validation("invalid_amount", null)
        if (payload.fromParticipantId == payload.toParticipantId) throw AppError.Validation("invalid_parties", null)
        val body = JsonCoding.json.encodeToString(SettlementPayload.serializer(), payload)
        local.saveSettlement(payload.optimisticSettlement(trip.id, trip.baseCurrency, currentUserId), SyncState.PENDING)
        sync.enqueue(OutboxOperation(tripId = trip.id, entityId = payload.id, kind = OutboxKind.RECORD_SETTLEMENT, payload = body,
            expectedRevision = null, createdAt = now(), nextAttemptAt = now()))
        afterLocalWrite()
    }

    suspend fun deleteSettlement(settlement: Settlement) {
        val resolution = sync.enqueue(OutboxOperation(tripId = settlement.tripId, entityId = settlement.id, kind = OutboxKind.DELETE_SETTLEMENT,
            payload = null, expectedRevision = settlement.revision, createdAt = now(), nextAttemptAt = now()))
        if (resolution is OutboxCoalescer.Resolution.Cancel) local.deleteSettlementRecord(settlement.id)
        else local.saveSettlement(settlement.copy(deletedAt = now()), SyncState.PENDING)
        afterLocalWrite()
    }

    private suspend fun afterLocalWrite() {
        reload()
        if (drainsAfterWrites) scope.launch { sync.drain(); reload() }
    }

    suspend fun retry(op: OutboxOperation) { sync.retry(op.id); reload() }
    suspend fun keepMine(op: OutboxOperation) { sync.overwriteWithLocal(op.id); reload() }
    suspend fun discard(op: OutboxOperation) { sync.discard(op.id); reload() }
    suspend fun unsyncedCount() = local.unsyncedOperationCount()

    suspend fun wipeLocalData() {
        stop()
        local.wipe()
        _state.value = State(isOnline = network.isOnline)
    }
}
