package com.asray.asraysplit.data.local

import android.content.Context
import androidx.room.Dao
import androidx.room.Database
import androidx.room.Entity
import androidx.room.Index
import androidx.room.PrimaryKey
import androidx.room.Query
import androidx.room.Room
import androidx.room.RoomDatabase
import androidx.room.Upsert
import com.asray.asraysplit.core.domain.SuggestedTransfer
import com.asray.asraysplit.core.model.ActivityEvent
import com.asray.asraysplit.core.model.Expense
import com.asray.asraysplit.core.model.ExpenseID
import com.asray.asraysplit.core.model.ServerBalance
import com.asray.asraysplit.core.model.Settlement
import com.asray.asraysplit.core.model.Trip
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.TripSummary
import com.asray.asraysplit.core.support.JsonCoding
import com.asray.asraysplit.data.sync.OutboxCoalescer
import com.asray.asraysplit.data.sync.OutboxKind
import com.asray.asraysplit.data.sync.OutboxOperation
import com.asray.asraysplit.data.sync.SyncState
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.builtins.ListSerializer
import java.time.Instant
import java.util.UUID

@Entity(tableName = "trips")
data class TripRecord(
    @PrimaryKey val id: String,
    val json: String,
    val balancesJson: String? = null,
    val suggestionsJson: String? = null,
    val summaryJson: String? = null,
    val refreshedAt: Long? = null,
)

@Entity(tableName = "expenses", indices = [Index("tripId")])
data class ExpenseRecord(@PrimaryKey val id: String, val tripId: String, val spentAt: Long, val deleted: Boolean, val json: String, val syncState: String)

@Entity(tableName = "settlements", indices = [Index("tripId")])
data class SettlementRecord(@PrimaryKey val id: String, val tripId: String, val settledAt: Long, val deleted: Boolean, val json: String, val syncState: String)

@Entity(tableName = "activity", indices = [Index("tripId")])
data class ActivityRecord(@PrimaryKey val id: Long, val tripId: String, val json: String)

@Entity(tableName = "outbox", indices = [Index("entityId")])
data class OutboxRecord(
    @PrimaryKey val id: String, val tripId: String, val entityId: String, val kind: String, val payload: String?,
    val expectedRevision: Int?, val createdAt: Long, val attempts: Int, val nextAttemptAt: Long, val state: String,
    val errorCode: String?, val errorMessage: String?, val serverRevision: Int?,
) {
    fun toOperation() = OutboxOperation(
        UUID.fromString(id), UUID.fromString(tripId), UUID.fromString(entityId), OutboxKind.valueOf(kind), payload, expectedRevision,
        Instant.ofEpochMilli(createdAt), attempts, Instant.ofEpochMilli(nextAttemptAt), SyncState.valueOf(state), errorCode, errorMessage, serverRevision,
    )

    companion object {
        fun of(op: OutboxOperation) = OutboxRecord(
            op.id.toString(), op.tripId.toString(), op.entityId.toString(), op.kind.name, op.payload, op.expectedRevision,
            op.createdAt.toEpochMilli(), op.attempts, op.nextAttemptAt.toEpochMilli(), op.state.name, op.errorCode, op.errorMessage, op.serverRevision,
        )
    }
}

@Entity(tableName = "kv")
data class KvRecord(@PrimaryKey val key: String, val value: String)

@Dao
interface CacheDao {
    @Query("SELECT * FROM trips") suspend fun trips(): List<TripRecord>
    @Query("SELECT * FROM trips WHERE id = :id") suspend fun trip(id: String): TripRecord?
    @Upsert suspend fun upsertTrip(record: TripRecord)
    @Query("DELETE FROM trips WHERE id = :id") suspend fun deleteTrip(id: String)

    @Query("SELECT * FROM expenses WHERE tripId = :tripId AND (:includeDeleted OR deleted = 0) ORDER BY spentAt DESC")
    suspend fun expenses(tripId: String, includeDeleted: Boolean): List<ExpenseRecord>
    @Query("SELECT * FROM expenses WHERE id = :id") suspend fun expense(id: String): ExpenseRecord?
    @Upsert suspend fun upsertExpense(record: ExpenseRecord)
    @Query("DELETE FROM expenses WHERE id = :id") suspend fun deleteExpense(id: String)
    @Query("UPDATE expenses SET syncState = :state WHERE id = :id") suspend fun setExpenseState(id: String, state: String)
    @Query("DELETE FROM expenses WHERE tripId = :tripId AND id NOT IN (SELECT entityId FROM outbox)") suspend fun deleteTripExpenses(tripId: String)

    @Query("SELECT * FROM settlements WHERE tripId = :tripId AND (:includeDeleted OR deleted = 0) ORDER BY settledAt DESC")
    suspend fun settlements(tripId: String, includeDeleted: Boolean): List<SettlementRecord>
    @Upsert suspend fun upsertSettlement(record: SettlementRecord)
    @Query("DELETE FROM settlements WHERE id = :id") suspend fun deleteSettlement(id: String)
    @Query("UPDATE settlements SET syncState = :state WHERE id = :id") suspend fun setSettlementState(id: String, state: String)
    @Query("DELETE FROM settlements WHERE tripId = :tripId AND id NOT IN (SELECT entityId FROM outbox)") suspend fun deleteTripSettlements(tripId: String)

    @Query("SELECT * FROM activity WHERE tripId = :tripId ORDER BY id DESC LIMIT :limit") suspend fun activity(tripId: String, limit: Int): List<ActivityRecord>
    @Upsert suspend fun upsertActivity(records: List<ActivityRecord>)
    @Query("DELETE FROM activity WHERE tripId = :tripId") suspend fun deleteTripActivity(tripId: String)

    @Query("SELECT * FROM outbox ORDER BY createdAt") suspend fun operations(): List<OutboxRecord>
    @Query("SELECT * FROM outbox WHERE entityId = :entityId ORDER BY createdAt DESC LIMIT 1") suspend fun latestOperation(entityId: String): OutboxRecord?
    @Upsert suspend fun upsertOperation(record: OutboxRecord)
    @Query("DELETE FROM outbox WHERE id = :id") suspend fun deleteOperation(id: String)
    @Query("SELECT COUNT(*) FROM outbox") suspend fun operationCount(): Int

    @Query("SELECT value FROM kv WHERE `key` = :key") suspend fun value(key: String): String?
    @Upsert suspend fun upsertValue(record: KvRecord)
    @Query("DELETE FROM kv WHERE `key` = :key") suspend fun deleteValue(key: String)

    @Query("DELETE FROM trips") suspend fun clearTrips()
    @Query("DELETE FROM expenses") suspend fun clearExpenses()
    @Query("DELETE FROM settlements") suspend fun clearSettlements()
    @Query("DELETE FROM activity") suspend fun clearActivity()
    @Query("DELETE FROM outbox") suspend fun clearOutbox()
    @Query("DELETE FROM kv") suspend fun clearKv()
}

@Database(entities = [TripRecord::class, ExpenseRecord::class, SettlementRecord::class, ActivityRecord::class, OutboxRecord::class, KvRecord::class], version = 1, exportSchema = false)
abstract class CacheDatabase : RoomDatabase() {
    abstract fun dao(): CacheDao
}

/** Room-backed cache. One database file per account scope so two accounts on one phone never mix data. */
class RoomLocalStore private constructor(private val db: CacheDatabase) : LocalStore {
    private val dao = db.dao()
    private val mutex = Mutex()
    private val json = JsonCoding.json

    companion object {
        fun open(context: Context, scope: String): RoomLocalStore =
            RoomLocalStore(Room.databaseBuilder(context.applicationContext, CacheDatabase::class.java, "cache-$scope.db").fallbackToDestructiveMigration(true).build())

        fun inMemory(context: Context) = RoomLocalStore(Room.inMemoryDatabaseBuilder(context, CacheDatabase::class.java).build())
    }

    private fun decodeTrip(r: TripRecord) = runCatching {
        CachedTrip(
            json.decodeFromString(Trip.serializer(), r.json),
            r.balancesJson?.let { json.decodeFromString(ListSerializer(ServerBalance.serializer()), it) },
            r.suggestionsJson?.let { json.decodeFromString(ListSerializer(SuggestedTransfer.serializer()), it) },
            r.summaryJson?.let { json.decodeFromString(TripSummary.serializer(), it) },
            r.refreshedAt?.let(Instant::ofEpochMilli),
        )
    }.getOrNull()

    private fun expenseRecord(e: Expense, s: SyncState) = ExpenseRecord(e.id.toString(), e.tripId.toString(), e.spentAt.toEpochMilli(), e.isDeleted, json.encodeToString(Expense.serializer(), e), s.name)
    private fun decodeExpense(r: ExpenseRecord) = runCatching { CachedExpense(json.decodeFromString(Expense.serializer(), r.json), SyncState.valueOf(r.syncState)) }.getOrNull()
    private fun settlementRecord(e: Settlement, s: SyncState) = SettlementRecord(e.id.toString(), e.tripId.toString(), e.settledAt.toEpochMilli(), e.isDeleted, json.encodeToString(Settlement.serializer(), e), s.name)
    private fun decodeSettlement(r: SettlementRecord) = runCatching { CachedSettlement(json.decodeFromString(Settlement.serializer(), r.json), SyncState.valueOf(r.syncState)) }.getOrNull()

    override suspend fun trips() = dao.trips().mapNotNull(::decodeTrip).sortedByDescending { it.trip.updatedAt }

    override suspend fun saveTrips(trips: List<Trip>, replacingAll: Boolean) = mutex.withLock {
        if (replacingAll) {
            val keep = trips.map { it.id.toString() }.toSet()
            dao.trips().filter { it.id !in keep }.forEach { removeTripLocked(UUID.fromString(it.id)) }
        }
        trips.forEach { t ->
            val existing = dao.trip(t.id.toString())
            dao.upsertTrip((existing ?: TripRecord(t.id.toString(), "")).copy(json = json.encodeToString(Trip.serializer(), t)))
        }
    }

    override suspend fun saveTrip(trip: Trip) = saveTrips(listOf(trip), false)

    override suspend fun saveDerived(tripId: TripID, balances: List<ServerBalance>?, suggestions: List<SuggestedTransfer>?, summary: TripSummary?, refreshedAt: Instant) = mutex.withLock {
        val existing = dao.trip(tripId.toString()) ?: return@withLock
        dao.upsertTrip(existing.copy(
            balancesJson = balances?.let { json.encodeToString(ListSerializer(ServerBalance.serializer()), it) },
            suggestionsJson = suggestions?.let { json.encodeToString(ListSerializer(SuggestedTransfer.serializer()), it) },
            summaryJson = summary?.let { json.encodeToString(TripSummary.serializer(), it) },
            refreshedAt = refreshedAt.toEpochMilli(),
        ))
    }

    private suspend fun removeTripLocked(id: TripID) {
        val key = id.toString()
        dao.deleteTrip(key); dao.deleteTripExpenses(key); dao.deleteTripSettlements(key); dao.deleteTripActivity(key)
        dao.deleteValue("cursor.$key")
    }

    override suspend fun removeTrip(id: TripID) = mutex.withLock { removeTripLocked(id) }

    override suspend fun expenseCursor(tripId: TripID): Pair<Instant?, UUID?> {
        val raw = dao.value("cursor.$tripId") ?: return null to null
        val (date, id) = raw.split("|").let { it[0] to it.getOrNull(1) }
        return runCatching { Instant.parse(date) }.getOrNull() to id?.takeIf { it.isNotEmpty() }?.let(UUID::fromString)
    }

    override suspend fun setExpenseCursor(tripId: TripID, date: Instant?, id: UUID?) {
        if (date == null) dao.deleteValue("cursor.$tripId") else dao.upsertValue(KvRecord("cursor.$tripId", "$date|${id ?: ""}"))
    }

    override suspend fun expenses(tripId: TripID, includeDeleted: Boolean) = dao.expenses(tripId.toString(), includeDeleted).mapNotNull(::decodeExpense)
    override suspend fun expense(id: ExpenseID) = dao.expense(id.toString())?.let(::decodeExpense)
    override suspend fun saveExpense(expense: Expense, state: SyncState) = dao.upsertExpense(expenseRecord(expense, state))
    override suspend fun deleteExpenseRecord(id: ExpenseID) = dao.deleteExpense(id.toString())
    override suspend fun setExpenseState(id: ExpenseID, state: SyncState) = dao.setExpenseState(id.toString(), state.name)

    override suspend fun applyCanonicalExpenses(expenses: List<Expense>) = mutex.withLock {
        val pending = dao.operations().map { it.entityId }.toSet()
        expenses.filter { it.id.toString() !in pending }.forEach { dao.upsertExpense(expenseRecord(it, SyncState.SYNCED)) }
    }

    override suspend fun settlements(tripId: TripID, includeDeleted: Boolean) = dao.settlements(tripId.toString(), includeDeleted).mapNotNull(::decodeSettlement)
    override suspend fun saveSettlement(settlement: Settlement, state: SyncState) = dao.upsertSettlement(settlementRecord(settlement, state))
    override suspend fun deleteSettlementRecord(id: UUID) = dao.deleteSettlement(id.toString())
    override suspend fun setSettlementState(id: UUID, state: SyncState) = dao.setSettlementState(id.toString(), state.name)

    override suspend fun applyCanonicalSettlements(settlements: List<Settlement>, tripId: TripID) = mutex.withLock {
        val pending = dao.operations().map { it.entityId }.toSet()
        val ids = settlements.map { it.id.toString() }.toSet()
        dao.settlements(tripId.toString(), true).filter { it.id !in ids && it.id !in pending }.forEach { dao.deleteSettlement(it.id) }
        settlements.filter { it.id.toString() !in pending }.forEach { dao.upsertSettlement(settlementRecord(it, SyncState.SYNCED)) }
    }

    override suspend fun activity(tripId: TripID, limit: Int) =
        dao.activity(tripId.toString(), limit).mapNotNull { runCatching { json.decodeFromString(ActivityEvent.serializer(), it.json) }.getOrNull() }

    override suspend fun saveActivity(events: List<ActivityEvent>) =
        dao.upsertActivity(events.map { ActivityRecord(it.id, it.tripId.toString(), json.encodeToString(ActivityEvent.serializer(), it)) })

    override suspend fun operations() = dao.operations().map { it.toOperation() }
    override suspend fun operation(forEntity: UUID) = dao.latestOperation(forEntity.toString())?.toOperation()

    override suspend fun enqueue(operation: OutboxOperation) = mutex.withLock {
        val existing = dao.latestOperation(operation.entityId.toString())?.toOperation()
        val resolution = OutboxCoalescer.merge(existing, operation)
        when (resolution) {
            is OutboxCoalescer.Resolution.Append -> dao.upsertOperation(OutboxRecord.of(resolution.operation))
            is OutboxCoalescer.Resolution.Replace -> dao.upsertOperation(OutboxRecord.of(resolution.with.copy(id = resolution.existingId, createdAt = existing!!.createdAt)))
            is OutboxCoalescer.Resolution.Cancel -> dao.deleteOperation(resolution.existingId.toString())
        }
        resolution
    }

    override suspend fun updateOperation(operation: OutboxOperation) = dao.upsertOperation(OutboxRecord.of(operation))
    override suspend fun removeOperation(id: UUID) = dao.deleteOperation(id.toString())
    override suspend fun unsyncedOperationCount() = dao.operationCount()
    override suspend fun value(key: String) = dao.value(key)
    override suspend fun setValue(key: String, value: String?) = if (value == null) dao.deleteValue(key) else dao.upsertValue(KvRecord(key, value))

    override suspend fun wipe() = mutex.withLock {
        dao.clearTrips(); dao.clearExpenses(); dao.clearSettlements(); dao.clearActivity(); dao.clearOutbox(); dao.clearKv()
    }

    fun close() = db.close()
}
