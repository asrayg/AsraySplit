package com.asray.asraysplit.data.sync

import com.asray.asraysplit.core.model.TripID
import java.time.Instant
import java.util.UUID
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.random.Random

enum class SyncState { SYNCED, PENDING, FAILED, CONFLICT }

enum class OutboxKind {
    CREATE_EXPENSE, UPDATE_EXPENSE, DELETE_EXPENSE, RESTORE_EXPENSE, RECORD_SETTLEMENT, DELETE_SETTLEMENT;

    val isExpense get() = this in setOf(CREATE_EXPENSE, UPDATE_EXPENSE, DELETE_EXPENSE, RESTORE_EXPENSE)
}

/** A durable, retryable mutation. Created together with the optimistic local write. */
data class OutboxOperation(
    val id: UUID = UUID.randomUUID(),
    val tripId: TripID,
    val entityId: UUID,
    val kind: OutboxKind,
    /** Pre-encoded request body, sent byte-for-byte on every retry. */
    val payload: String?,
    val expectedRevision: Int?,
    val createdAt: Instant,
    val attempts: Int = 0,
    val nextAttemptAt: Instant,
    val state: SyncState = SyncState.PENDING,
    val errorCode: String? = null,
    val errorMessage: String? = null,
    /** For conflicts: the server's current revision, used if the user chooses to overwrite. */
    val serverRevision: Int? = null,
)

/** Pure merge rules so at most one operation per entity waits in the outbox. Port of iOS `OutboxCoalescer`. */
object OutboxCoalescer {
    sealed interface Resolution {
        data class Append(val operation: OutboxOperation) : Resolution
        data class Replace(val existingId: UUID, val with: OutboxOperation) : Resolution
        data class Cancel(val existingId: UUID) : Resolution
    }

    fun merge(existing: OutboxOperation?, new: OutboxOperation): Resolution {
        existing ?: return Resolution.Append(new)
        val merged = existing.copy(state = SyncState.PENDING, attempts = 0, errorCode = null, errorMessage = null, nextAttemptAt = new.nextAttemptAt)

        // Once sent, the server may already have committed it even if the reply never arrived: queue behind it.
        // Saving the same new expense twice (a double tap) is one create.
        if (existing.kind == OutboxKind.CREATE_EXPENSE && new.kind == OutboxKind.CREATE_EXPENSE) {
            if (existing.payload == new.payload) return Resolution.Replace(existing.id, existing)
            if (existing.attempts > 0) return Resolution.Append(new.copy(kind = OutboxKind.UPDATE_EXPENSE, expectedRevision = 1))
            return Resolution.Replace(existing.id, merged.copy(payload = new.payload))
        }
        if (existing.attempts > 0) return Resolution.Append(new)

        return when (existing.kind to new.kind) {
            OutboxKind.CREATE_EXPENSE to OutboxKind.UPDATE_EXPENSE -> Resolution.Replace(existing.id, merged.copy(payload = new.payload))
            OutboxKind.CREATE_EXPENSE to OutboxKind.DELETE_EXPENSE, OutboxKind.RECORD_SETTLEMENT to OutboxKind.DELETE_SETTLEMENT -> Resolution.Cancel(existing.id)
            OutboxKind.UPDATE_EXPENSE to OutboxKind.UPDATE_EXPENSE -> Resolution.Replace(existing.id, merged.copy(payload = new.payload))
            // Keep the edit with the delete so an undo (restore) brings the edit back.
            OutboxKind.UPDATE_EXPENSE to OutboxKind.DELETE_EXPENSE -> Resolution.Replace(existing.id, merged.copy(kind = OutboxKind.DELETE_EXPENSE))
            OutboxKind.DELETE_EXPENSE to OutboxKind.RESTORE_EXPENSE ->
                if (existing.payload != null) Resolution.Replace(existing.id, merged.copy(kind = OutboxKind.UPDATE_EXPENSE)) else Resolution.Cancel(existing.id)
            OutboxKind.RESTORE_EXPENSE to OutboxKind.DELETE_EXPENSE -> Resolution.Cancel(existing.id)
            else -> Resolution.Append(new)
        }
    }

    /** Exponential backoff with jitter: 2s, 4s, 8s … capped at 5 minutes. Returns seconds. */
    fun backoff(attempt: Int, jitter: Double = Random.nextDouble(0.8, 1.2)): Double = min(300.0, 2.0.pow(max(attempt, 1).toDouble())) * jitter
}
