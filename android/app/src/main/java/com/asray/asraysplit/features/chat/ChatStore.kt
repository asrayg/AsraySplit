package com.asray.asraysplit.features.chat

import com.asray.asraysplit.core.model.ChatMessage
import com.asray.asraysplit.core.model.ChatReaction
import com.asray.asraysplit.core.model.TripID
import com.asray.asraysplit.core.model.UserID
import com.asray.asraysplit.core.support.AppError
import com.asray.asraysplit.core.support.asAppError
import com.asray.asraysplit.data.ChatService
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.time.Instant
import java.util.UUID

/**
 * Trip chat state (port of iOS `ChatStore`, without the Bluetooth nearby mesh). Messages are inserted optimistically,
 * marked "Sending…" until the server stores them, retried on refresh, and shown "Not Delivered" when the server
 * refuses them for good. Newest version of a message wins.
 */
class ChatStore(private val service: ChatService, var userId: UserID?, var displayName: String, private val now: () -> Instant = { Instant.now() }) {
    data class State(
        val byTrip: Map<TripID, Map<UUID, ChatMessage>> = emptyMap(),
        val unsent: Set<UUID> = emptySet(),
        val failed: Set<UUID> = emptySet(),
        val lastRead: Map<TripID, Instant> = emptyMap(),
    )

    private val _state = MutableStateFlow(State())
    val state: StateFlow<State> = _state.asStateFlow()
    private val pendingChanges = mutableMapOf<UUID, ChatMessage>()
    private val pendingReactions = mutableMapOf<Pair<UUID, String>, Boolean>()
    private val mutex = Mutex()

    fun messages(tripId: TripID, s: State = _state.value): List<ChatMessage> =
        s.byTrip[tripId].orEmpty().values.filter { it.deletedAt == null }.sortedWith(compareBy({ it.sentAt }, { it.id.toString() }))

    fun message(id: UUID, tripId: TripID): ChatMessage? = _state.value.byTrip[tripId]?.get(id)
    fun isMine(m: ChatMessage) = m.senderId != null && m.senderId == userId

    fun unreadCount(tripId: TripID, s: State = _state.value): Int {
        val since = s.lastRead[tripId] ?: Instant.EPOCH
        return s.byTrip[tripId].orEmpty().values.count { !isMine(it) && it.deletedAt == null && it.sentAt > since }
    }

    fun markRead(tripId: TripID) = _state.update { it.copy(lastRead = it.lastRead + (tripId to now())) }

    suspend fun send(text: String, tripId: TripID, announce: Boolean = false, replyTo: UUID? = null): ChatMessage? {
        var last: ChatMessage? = null
        val start = now()
        parts(text).forEachIndexed { index, part ->
            last = sendOne(part, start.plusMillis(index.toLong()), tripId, announce, if (index == 0) replyTo else null)
        }
        return last
    }

    private suspend fun sendOne(body: String, sentAt: Instant, tripId: TripID, announce: Boolean, replyTo: UUID?): ChatMessage? {
        if (body.isEmpty()) return null
        val message = ChatMessage(UUID.randomUUID(), tripId, userId, displayName.ifEmpty { "Me" }, body, sentAt,
            isAnnouncement = if (announce) true else null, replyTo = replyTo, reactions = emptyList())
        insert(message)
        _state.update { it.copy(unsent = it.unsent + message.id) }
        upload(message)
        return message
    }

    private suspend fun upload(message: ChatMessage) {
        try {
            val stored = service.postMessage(message, announce = message.isAnnouncement == true)
            _state.update { it.copy(unsent = it.unsent - message.id) }
            val local = message(message.id, message.tripId)
            if (local != null && (local.body != stored.body || (local.deletedAt == null) != (stored.deletedAt == null))) pendingChanges[message.id] = local
            insert(stored, fromServer = true)
        } catch (t: Throwable) {
            if (isPermanent(t.asAppError)) _state.update { it.copy(unsent = it.unsent - message.id, failed = it.failed + message.id) }
        }
    }

    suspend fun toggleReaction(emoji: String, message: ChatMessage) {
        val uid = userId ?: return
        val mine = message(message.id, message.tripId)?.reactions.orEmpty().any { it.userId == uid && it.emoji == emoji }
        applyReaction(message.tripId, message.id, ChatReaction(emoji, uid, displayName.ifEmpty { "Me" }), !mine)
        pendingReactions[message.id to emoji] = !mine
        flushReactions()
    }

    private fun applyReaction(tripId: TripID, id: UUID, reaction: ChatReaction, on: Boolean) = _state.update { s ->
        val m = s.byTrip[tripId]?.get(id) ?: return@update s
        val list = m.reactions.orEmpty().filterNot { it.userId == reaction.userId && it.emoji == reaction.emoji } + listOfNotNull(reaction.takeIf { on })
        s.copy(byTrip = s.byTrip + (tripId to (s.byTrip[tripId].orEmpty() + (id to m.copy(reactions = list)))))
    }

    private suspend fun flushReactions() {
        for ((key, on) in pendingReactions.toMap()) {
            if (key.first in _state.value.unsent) continue
            try {
                service.setReaction(key.first, key.second, on)
                if (pendingReactions[key] == on) pendingReactions.remove(key)
            } catch (t: Throwable) {
                val e = t.asAppError
                if (e is AppError.NotFound || isPermanent(e)) pendingReactions.remove(key)
            }
        }
    }

    suspend fun edit(message: ChatMessage, text: String) {
        val body = clamp(text)
        if (!isMine(message) || body.isEmpty() || body == message.body) return
        apply((message(message.id, message.tripId) ?: message).copy(body = body, editedAt = now()))
    }

    suspend fun delete(message: ChatMessage) {
        if (!isMine(message)) return
        apply((message(message.id, message.tripId) ?: message).copy(body = "", deletedAt = now()))
    }

    private suspend fun apply(changed: ChatMessage) {
        _state.update { s -> s.copy(byTrip = s.byTrip + (changed.tripId to (s.byTrip[changed.tripId].orEmpty() + (changed.id to changed)))) }
        val s = _state.value
        when {
            changed.id in s.unsent -> if (changed.deletedAt != null) { _state.update { it.copy(unsent = it.unsent - changed.id) }; pendingChanges[changed.id] = changed }
            changed.id in s.failed -> if (changed.deletedAt != null) _state.update { it.copy(failed = it.failed - changed.id) }
            else -> pendingChanges[changed.id] = changed
        }
        flushChanges()
    }

    private suspend fun flushChanges() {
        for ((id, change) in pendingChanges.toMap()) {
            try {
                val stored = if (change.deletedAt != null) service.deleteMessage(id) else service.editMessage(id, change.body)
                if (pendingChanges[id]?.version == change.version) pendingChanges.remove(id)
                insert(stored, fromServer = true)
            } catch (t: Throwable) {
                val e = t.asAppError
                if (e is AppError.NotFound || isPermanent(e)) pendingChanges.remove(id)
            }
        }
    }

    suspend fun refresh(tripId: TripID) = mutex.withLock {
        flush(tripId)
        runCatching { service.listMessages(tripId) }.getOrNull()?.forEach { insert(it, fromServer = true) }
    }

    suspend fun flush(tripId: TripID) {
        flushChanges()
        flushReactions()
        _state.value.unsent.forEach { id -> message(id, tripId)?.let { upload(it) } }
    }

    suspend fun watch(tripId: TripID) {
        service.messageChanges(tripId).collect { refresh(tripId) }
    }

    private fun insert(message: ChatMessage, fromServer: Boolean = false) = _state.update { s ->
        pendingChanges[message.id]?.let { if (it.version > message.version) return@update s }
        val existing = s.byTrip[message.tripId]?.get(message.id)
        if (existing != null && existing.version > message.version) {
            val same = existing.body == message.body && (existing.deletedAt == null) == (message.deletedAt == null)
            if (!fromServer || !same) return@update s
        }
        var merged = if (message.reactions == null) message.copy(reactions = existing?.reactions ?: emptyList()) else message
        // Keep my not-yet-synced reaction changes on top of the server's list.
        val uid = userId
        if (uid != null) pendingReactions.filterKeys { it.first == message.id }.forEach { (key, on) ->
            val list = merged.reactions.orEmpty().filterNot { it.userId == uid && it.emoji == key.second } +
                listOfNotNull(ChatReaction(key.second, uid, displayName).takeIf { on })
            merged = merged.copy(reactions = list)
        }
        s.copy(byTrip = s.byTrip + (message.tripId to (s.byTrip[message.tripId].orEmpty() + (message.id to merged))))
    }

    companion object {
        fun isPermanent(e: AppError) = e is AppError.NotAuthorized || e is AppError.Validation || e is AppError.Conflict

        /** Splits long text into ≤ limit code-point pieces, preferring whitespace breaks (iOS `ChatStore.parts`). */
        fun parts(text: String, limit: Int = ChatMessage.MAX_LENGTH): List<String> {
            var rest = text.trim()
            val out = mutableListOf<String>()
            while (rest.isNotEmpty()) {
                var end = 0; var count = 0; var lastBreak = -1
                while (end < rest.length) {
                    val cp = rest.codePointAt(end)
                    if (count + 1 > limit) break
                    count++
                    if (Character.isWhitespace(cp)) lastBreak = end
                    end += Character.charCount(cp)
                }
                if (end < rest.length && lastBreak > 0) end = lastBreak
                if (end == 0) end = Character.charCount(rest.codePointAt(0))
                val piece = rest.substring(0, end).trim()
                if (piece.isNotEmpty()) out += piece
                rest = rest.substring(end).trimStart()
            }
            return out
        }

        fun clamp(text: String) = parts(text).firstOrNull() ?: ""
    }
}
